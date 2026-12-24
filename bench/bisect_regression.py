#!/usr/bin/env python3
"""Busca el commit que introdujo una regresión, con `git bisect run'.

Uso: bisect_regression.py BUENO MALO [--rounds N] [--result JSON]
                                     [--bench PROGRAMA]

Se lanza desde el repo en el que se busca, que no se modifica: la búsqueda corre
en un clon temporal y sin extraer los archivos.  Solo prueba los commits que
tocan las fuentes del paquete, y el banco es siempre el que está junto a este
script, no el del commit probado.  El veredicto va en Markdown a la salida
estándar y el progreso a la de error.

Sale con 0 si llegó a un veredicto, 1 si no pudo buscar, 2 si los argumentos no
valen y 128 más la señal si se interrumpe.
"""
import argparse
import contextlib
import json
import math
import os
import pathlib
import signal
import subprocess
import sys
import tempfile
import time
import traceback

import bench

SCRIPT = pathlib.Path(__file__).resolve()
# Las fuentes del paquete; `*.el' a secas incluiría también las de `test/'.
SOURCES = ":(glob)*.el"
# Lo que `git bisect run' entiende del programa de cada paso: cualquier otro
# código menor que 128 sería "malo".
GOOD_STEP, BAD_STEP, SKIP_STEP, ABORT_STEP = 0, 1, 125, 128
# Los códigos de `git bisect run' que no son un fallo.
FOUND, ONLY_SKIPPED, NOTHING_TESTABLE = 0, 2, 4
# Segundos para que el banco cierre Emacs y weston antes de matarlo.
CLEANUP_SECONDS = 30


class BadArguments(Exception):
    """Con estos argumentos no se puede buscar."""


def time_limit(rounds):
    """Los segundos que puede tardar una comparación de ROUNDS rondas."""
    return 600 + 300 * rounds


def short(commit):
    return commit[:10]


# Procesos

def stop(process, group):
    """Termina PROCESS, y con GROUP todo su grupo, dándole tiempo de limpiar."""
    def send(signum):
        with contextlib.suppress(ProcessLookupError):
            if group:
                os.killpg(process.pid, signum)
            else:
                process.send_signal(signum)

    def alive():
        if process.poll() is None:
            return True
        if group:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(process.pid, 0)
                return True
        return False

    if alive():
        send(signal.SIGTERM)
        end = time.monotonic() + CLEANUP_SECONDS
        while alive() and time.monotonic() < end:
            time.sleep(0.05)
        send(signal.SIGKILL)
    process.wait()


def run(command, cwd, seconds, group):
    """El código de salida de COMMAND, con toda su salida en la de error.

    GROUP lo pone en un grupo propio, para terminarlo junto con sus hijos.
    """
    process = subprocess.Popen(
        command, cwd=cwd, stdin=subprocess.DEVNULL, stdout=sys.stderr,
        start_new_session=group)
    try:
        return process.wait(seconds)
    finally:
        stop(process, group)


# Comparaciones

def read_rows(path):
    """Las filas del resultado de `bench.py --json' que hay en PATH."""
    rows = json.loads(pathlib.Path(path).read_text(encoding="utf-8"))["rows"]
    if not rows or not all(
            row["scenario"] in bench.SCENARIOS
            and math.isfinite(row["diff"]) and row["margin"] > 0
            and isinstance(row["worse"], bool) for row in rows):
        raise ValueError("no tiene filas válidas")
    return rows


def compare(state, base, new, scenario=None, group=True):
    """Las filas de la comparación de BASE con NEW según STATE.

    Solo de SCENARIO si se da.  Lanza `BenchBroken' si el banco no las da.
    """
    result = pathlib.Path(state["directory"], "medicion.json")
    result.unlink(missing_ok=True)
    command = [sys.executable, "-B", state["bench"], base, new,
               "--rounds", str(state["rounds"]), "--json", str(result)]
    if scenario:
        command += ["--scenario", scenario]
    bench.log(f"comparando {short(base)} con {short(new)}")
    try:
        code = run(command, state["clone"], time_limit(state["rounds"]), group)
        if code == bench.UNMEASURABLE:
            raise bench.Unmeasurable(f"el banco no puede medir {short(new)}")
        if code:
            raise bench.BenchBroken(f"el banco salió con código {code}")
        return read_rows(result)
    except (subprocess.TimeoutExpired, OSError, ValueError, KeyError,
            TypeError) as error:
        raise bench.BenchBroken(f"el banco no dio un resultado: "
                                f"{error}") from error


def loss(state, base, new, group=True):
    """Cuánto pierde NEW frente a BASE en el escenario que se busca."""
    scenario = state["scenario"]
    for row in compare(state, base, new, scenario, group):
        if row["scenario"] == scenario:
            return row["diff"]
    raise bench.BenchBroken(f"el resultado no tiene el escenario {scenario}")


# Cada paso de `git bisect run'

def judge(state):
    """El código del paso para el commit que git pide probar."""
    clone = state["clone"]
    commit = bench.git(clone, "rev-parse", "BISECT_HEAD").decode().strip()
    base = bench.git(clone, "merge-base", state["good"], commit)
    try:
        diff = loss(state, base.decode().strip(), commit, group=False)
    except bench.BenchBroken as error:
        bench.log(f"no se pudo medir {short(commit)}: {error}")
        # Si esto, que ya se midió, tampoco sale, la culpa no es del commit.
        loss(state, state["good"], state["bad"], group=False)
        bench.log(f"se salta {short(commit)}")
        return SKIP_STEP
    bad = diff >= state["cut"]
    bench.log(f"{short(commit)}: {diff:+.1f}, {'malo' if bad else 'bueno'}")
    return BAD_STEP if bad else GOOD_STEP


def step(path):
    """Un paso de la búsqueda, con el estado guardado en PATH."""
    try:
        return judge(json.loads(pathlib.Path(path).read_text()))
    except BaseException as error:
        broken = isinstance(error, bench.BenchBroken)
        if not broken:
            traceback.print_exc()
        # El motivo queda para el proceso que lanzó la búsqueda.
        name = "banco-roto" if broken else "error"
        pathlib.Path(path).with_name(name).write_text(str(error))
        return ABORT_STEP


# La búsqueda

def describe(clone, commit):
    """COMMIT como un elemento de una lista, con su asunto."""
    subject = bench.git(clone, "log", "-1", "--format=%s", commit)
    return f"- `{short(commit)}` {subject.decode(errors='replace').strip()}"


def candidates(clone, bad, *good):
    """Los commits de BAD que no están en GOOD y tocan las fuentes."""
    return bench.git(clone, "rev-list", bad, "--not", *good, "--",
                     SOURCES).decode().split()


def confirm(state, commit, summary):
    """El veredicto sobre COMMIT, comparado con cada uno de sus padres.

    Frente a un solo padre, una unión carga con todo lo que trae la otra rama:
    solo es culpable si llega al corte frente a todos.
    """
    clone = state["clone"]
    unit = bench.SCENARIOS[state["scenario"]].unit
    parents = bench.git(clone, "rev-list", "--parents", "-n", "1",
                        commit).decode().split()[1:]
    confirmed, checks = bool(parents), []
    for parent in parents:
        try:
            diff = loss(state, parent, commit)
        except bench.BenchBroken as error:
            bench.log(f"no se pudo comprobar {short(commit)}: {error}")
            confirmed = False
            checks.append("No se pudo comprobar frente a su padre "
                          f"`{short(parent)}`.")
        else:
            confirmed = confirmed and diff >= state["cut"]
            checks.append(f"Frente a su padre `{short(parent)}`: "
                          f"{diff:+.1f} {unit}.")
    title = "culpable" if confirmed else "sospechoso"
    return "\n\n".join([
        f"## Commit {title}", describe(clone, commit), summary,
        "\n".join(f"- {check}" for check in checks)
        or "No tiene padres con los que comprobarlo."])


def bisect(state, summary):
    """El veredicto de buscar entre los commits bueno y malo de STATE."""
    clone, good, bad = state["clone"], state["good"], state["bad"]
    inconclusive = (
        f"## Resultado no concluyente\n\n{summary}\n\nNingún commit de los que "
        "cambian las fuentes llega a perder la mitad. Puede ser ruido.")
    commits = candidates(clone, bad, good)
    if not commits:
        return inconclusive
    # Si solo queda el propio MALO, ya medido, git no tiene nada que probar.
    if commits == [bad]:
        return confirm(state, bad, summary)

    path = pathlib.Path(state["directory"], "estado.json")
    path.write_text(json.dumps(state))
    bench.git(clone, "bisect", "start", "--no-checkout", bad, good, "--",
              SOURCES)
    # Con commits saltados puede llegar a probarlos todos, y cada paso mide
    # como mucho dos veces.
    code = run(["git", "bisect", "run", sys.executable, "-B", str(SCRIPT),
                "--step", str(path)], clone,
               2 * len(commits) * time_limit(state["rounds"]), group=True)
    for name, kind in (("banco-roto", bench.BenchBroken),
                       ("error", RuntimeError)):
        if path.with_name(name).exists():
            raise kind(path.with_name(name).read_text())
    if code == FOUND:
        found = bench.git(clone, "rev-parse", "refs/bisect/bad")
        return confirm(state, found.decode().strip(), summary)
    if code == ONLY_SKIPPED:
        left = candidates(clone, "refs/bisect/bad",
                          "--glob=refs/bisect/good-*")
        return "\n".join(
            ["## Sin un único commit: quedan estos candidatos", "",
             *(describe(clone, commit) for commit in left), "", summary, "",
             "Alguno de ellos no se puede medir."])
    if code == NOTHING_TESTABLE:
        return inconclusive
    raise RuntimeError(f"git bisect run salió con código {code}")


def resolve(repo, ref):
    """El SHA del commit REF de REPO."""
    try:
        return bench.git(repo, "rev-parse", "--verify", "--end-of-options",
                         f"{ref}^{{commit}}").decode().strip()
    except bench.BenchBroken as error:
        raise BadArguments(f"la referencia {ref} no existe: {error}") from error


def search(args, directory):
    """El veredicto de la búsqueda que piden ARGS, trabajando en DIRECTORY."""
    repo = os.getcwd()
    good, bad = resolve(repo, args.good), resolve(repo, args.bad)
    try:
        bench.git(repo, "merge-base", "--is-ancestor", good, bad)
    except bench.BenchBroken as error:
        raise BadArguments(
            f"{args.good} no es un antepasado de {args.bad}") from error
    rows = None
    if args.result:
        try:
            rows = read_rows(args.result)
        except (OSError, ValueError, KeyError, TypeError) as error:
            raise BadArguments(
                f"no se puede usar {args.result}: {error}") from error

    between = f"entre `{short(good)}` y `{short(bad)}`"
    if not bench.git(repo, "diff", "--name-only", good, bad, "--",
                     ":(top,glob)*.el"):
        return (f"## Sin cambios en las fuentes\n\nLas fuentes del paquete no "
                f"cambian {between}; no se ha medido nada.")

    common = bench.git(repo, "rev-parse", "--path-format=absolute",
                       "--git-common-dir").decode().strip()
    # Con GIT_DIR y compañía, las órdenes del clon irían al repo del usuario.
    for name in bench.git(repo, "rev-parse", "--local-env-vars").split():
        os.environ.pop(os.fsdecode(name), None)
    # --shared trae todos los objetos, también los que solo alcanza el HEAD
    # suelto de un worktree.
    clone = directory / "clon"
    bench.git(directory, "clone", "-q", "--shared", "--no-checkout", common,
              str(clone))
    bench.git(clone, "update-ref", "--no-deref", "HEAD", bad)

    state = {"directory": str(directory), "clone": str(clone), "good": good,
             "bad": bad, "rounds": args.rounds,
             "bench": os.path.abspath(args.bench)}
    rows = rows or compare(state, good, bad)
    worst = max(rows, key=lambda row: row["diff"] / row["margin"])
    if not worst["worse"]:
        return f"## No hay regresión\n\nNingún escenario empeora {between}."
    state["scenario"] = worst["scenario"]
    state["cut"] = worst["diff"] / 2
    unit = bench.SCENARIOS[worst["scenario"]].unit
    summary = (f"Escenario `{worst['scenario']}`: {worst['diff']:+.1f} {unit} "
               f"{between}. Un commit cuenta como malo si pierde al menos "
               f"{state['cut']:.1f} {unit}.")
    return bisect(state, summary)


# Programa

def parse_arguments(argv):
    parser = argparse.ArgumentParser(
        description="Busca el commit que introdujo una regresión.")
    parser.add_argument("good", help="el último commit sin la regresión")
    parser.add_argument("bad", help="un commit posterior que la tiene")
    parser.add_argument("--rounds", type=bench.positive(int), default=6,
                        help="rondas de cada comparación "
                             "(por defecto %(default)s)")
    parser.add_argument("--result", metavar="JSON",
                        help="el `--json' de comparar BUENO con MALO, para no "
                             "repetirlo")
    parser.add_argument("--bench", default=str(SCRIPT.parent / "bench.py"),
                        help="el banco (por defecto %(default)s)")
    return parser.parse_args(argv)


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    # Antes de argparse, que sale con 2: para git eso sería "malo".
    if argv[:1] == ["--step"]:
        return step(argv[1])
    args = parse_arguments(argv)
    # El banco corre en el clon: una ruta relativa dejaría de valer.
    if os.sep in os.environ.get("EMACS", ""):
        os.environ["EMACS"] = os.path.abspath(os.environ["EMACS"])
    try:
        with bench.interruptible(), \
             tempfile.TemporaryDirectory(prefix="cmbb-") as directory:
            print(search(args, pathlib.Path(directory)), flush=True)
    except bench.Interrupted as interruption:
        bench.log("interrumpido")
        return 128 + interruption.args[0]
    except BadArguments as error:
        bench.log(str(error))
        return 2
    except Exception as error:
        title = "Búsqueda abortada"
        if isinstance(error, bench.Unmeasurable):
            # Los demás tampoco se podrían medir: no se busca.
            title += ": la versión nueva no se puede medir, posible regresión"
            bench.log(str(error))
        elif isinstance(error, bench.BenchBroken):
            title += ": banco roto"
            bench.log(f"banco roto: {error}")
        else:
            traceback.print_exc()
        print(f"## {title}\n\nNo se señala ningún commit. El detalle está en "
              "el registro.", flush=True)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
