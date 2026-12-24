#!/usr/bin/env python3
"""Compara el coste de dos árboles del paquete.

Uso: bench.py BASE NUEVO [--rounds N] [--max-invalid N] [--scenario NOMBRE]...
                         [--seconds S] [--fail-on-regression] [--json ARCHIVO]

BASE y NUEVO son una carpeta de un repo git (su estado actual, con lo que no
está en un commit) o una referencia del repo de la carpeta actual.  Cada ronda
mide los dos, alternando cuál va primero, cada uno en su propio Emacs (variable
EMACS) y su propio compositor `weston' sin pantalla.  La tabla va a la salida
estándar y el resto a la de error.  Un empeoramiento se marca en la tabla y solo
cambia el código de salida con --fail-on-regression; un banco roto lo cambia
siempre.  Sale con 1 si el banco está roto y con 4 si se agota --max-invalid,
todas las rondas inválidas fallaron en el árbol nuevo y la base se vuelve a
medir bien: la versión nueva no se puede medir, posible regresión.
"""
import argparse
import contextlib
import dataclasses
import io
import json
import os
import pathlib
import shutil
import signal
import statistics
import subprocess
import sys
import tarfile
import tempfile
import time
import traceback

HERE = pathlib.Path(__file__).resolve().parent
FAKE_PROGRAM = HERE / "fake-program"
WIDTH, HEIGHT = 3840, 2128
# El código de salida de --fail-on-regression; un banco roto es 1.
REGRESSION = 3
# El de una versión nueva que no se puede medir.
UNMEASURABLE = 4
# Segundos tras la última tecla en los que un eco aún llega, aunque lento.
ECHO_WAIT = 5.0
# El nombre de cada árbol en la tabla y en los mensajes.
TREES = {"base": "base", "new": "nuevo"}


class InvalidRound(Exception):
    """La medición no vale: se repite la ronda."""


class BenchBroken(Exception):
    """El banco no puede medir."""


class Unmeasurable(BenchBroken):
    """Solo ha fallado el árbol nuevo: es posible que tenga una regresión."""


class Interrupted(BaseException):
    """Llegó una señal.  No es un `Exception' para que nada la retenga."""


@dataclasses.dataclass(frozen=True)
class Scenario:
    unit: str  # "%" de un núcleo, o "ms" del eco de una tecla
    margin: float  # desde esta diferencia, la tabla marca un empeoramiento
    terminals: int = 1
    hz: int = 20  # fotogramas por segundo de cada terminal
    visible: bool = True
    history: int = 0  # líneas fuera de la pantalla
    keys: int = 0  # teclas cuyo eco se mide
    gap: float = 0.0  # segundos entre dos teclas


# Cada margen supera la mayor diferencia que dio en CI una ronda suelta entre dos
# versiones iguales (2026-12-23: 0,91 puntos y 0,50 ms).  Una sesión deja de estar
# en reposo durante 1 s tras una tecla.
SCENARIOS = {
    "visible": Scenario("%", 1.0),
    "4, 1 visible": Scenario("%", 1.0, terminals=4),
    "oculta 5000": Scenario("%", 1.0, visible=False, history=5000),
    "quieto": Scenario("%", 0.5, hz=0),
    "eco reposo": Scenario("ms", 1.0, keys=6, gap=1.25),
    "eco seguido": Scenario("ms", 1.0, keys=25, gap=0.09),
}


# Validez de una medición

def check_frames(hz, before, after, seconds):
    """Cada programa falso escribió a HZ, según sus contadores."""
    for first, last in zip(before, after):
        rate = (last - first) / seconds
        if abs(rate - hz) > 0.1 * hz:
            raise InvalidRound(
                f"el programa falso escribió {rate:.1f} fotogramas por "
                f"segundo en lugar de {hz}")


def check_shown(hz, written, shown):
    """Cada terminal muestra un fotograma escrito hace un segundo como mucho."""
    for last, seen in zip(written, shown):
        if seen < 0 or last - seen > hz:
            raise InvalidRound(
                f"la terminal muestra el fotograma {seen} y se han escrito "
                f"{last}")


def check_window(graphic, size, expected):
    if not graphic:
        raise InvalidRound("Emacs no tiene ventana gráfica")
    if tuple(size) != tuple(expected):
        raise InvalidRound(f"la ventana mide {size} y no {expected}")


def check_echoes(sent, received):
    if received != sent:
        raise InvalidRound(f"llegaron {received} ecos de {sent} teclas")


# Rondas y tabla

def run_rounds(measure, rounds, max_invalid):
    """ROUNDS rondas válidas, como dicts con lo que MEASURE dio de cada árbol.

    Una medición inválida repite su ronda entera.  Más de MAX_INVALID en toda
    la ejecución son un banco roto.  Si todas fueron del árbol nuevo, se mide
    la base una vez más: si sale bien, se lanza `Unmeasurable'.
    """
    result, invalid, in_base = [], 0, False
    while len(result) < rounds:
        order = ("base", "new") if len(result) % 2 == 0 else ("new", "base")
        samples = {}
        try:
            for tree in order:
                samples[tree] = measure(tree)
        except InvalidRound as error:
            invalid += 1
            in_base = in_base or tree == "base"
            message = (f"rondas inválidas: {invalid} (tope: {max_invalid}); "
                       f"la última en el árbol {TREES[tree]}: {error}")
            if invalid > max_invalid:
                if in_base:
                    raise BenchBroken(message) from error
                # El banco puede haberse roto después de medir la base.
                try:
                    measure("base")
                except InvalidRound as again:
                    raise BenchBroken(
                        f"{message}\nLa base también ha fallado al volver a "
                        f"medirla: {again}") from again
                raise Unmeasurable(message) from error
            log(message)
            continue
        result.append(samples)
        log(f"ronda {len(result)}/{rounds} medida")
    return result


@dataclasses.dataclass(frozen=True)
class Row:
    scenario: str
    base: float
    new: float
    diff: float  # mediana de las diferencias de cada ronda
    low: float
    high: float
    reads: float  # por segundo en el árbol nuevo; None en el eco
    draws: float
    worse: bool


def summarize(rounds, margins):
    """Una fila por cada escenario medido que tenga un margen en MARGINS."""
    rows = []
    for name in SCENARIOS:
        if name not in margins or name not in rounds[0]["base"]:
            continue
        base = [r["base"][name]["value"] for r in rounds]
        new = [r["new"][name]["value"] for r in rounds]
        diffs = [n - b for b, n in zip(base, new)]
        diff = statistics.median(diffs)
        reads, draws = (
            statistics.median(r["new"][name][key] for r in rounds)
            if key in rounds[0]["new"][name] else None
            for key in ("reads", "draws"))
        rows.append(Row(
            name, statistics.median(base), statistics.median(new), diff,
            min(diffs), max(diffs), reads, draws, diff >= margins[name]))
    return rows


def render(rows):
    """ROWS como una tabla Markdown."""
    def rate(value):
        return "—" if value is None else f"{value:.1f}"

    header = ["escenario", "base", "nuevo", "diferencia", "mínimo", "máximo",
              "unidad", "lecturas/s", "dibujos/s", "resultado"]
    table = [header, ["---"] * len(header)]
    table += [
        [row.scenario, f"{row.base:.1f}", f"{row.new:.1f}",
         f"{row.diff:+.1f}", f"{row.low:+.1f}", f"{row.high:+.1f}",
         SCENARIOS[row.scenario].unit, rate(row.reads), rate(row.draws),
         "empeora" if row.worse else ""]
        for row in rows]
    return "\n".join(f"| {' | '.join(cells)} |" for cells in table)


def write_result(path, rows):
    """Escribe ROWS en PATH como JSON, con la unidad y el margen de cada una."""
    result = [{**dataclasses.asdict(row),
               "unit": SCENARIOS[row.scenario].unit,
               "margin": SCENARIOS[row.scenario].margin} for row in rows]
    pathlib.Path(path).write_text(json.dumps({"rows": result}) + "\n",
                                  encoding="utf-8")


def log(message):
    print(message, file=sys.stderr, flush=True)


# Los dos árboles

def git(repo, *args):
    """La salida, en bytes, de `git ARGS' en REPO."""
    result = subprocess.run(["git", "-C", str(repo), *args],
                            capture_output=True, timeout=60)
    if result.returncode:
        raise BenchBroken(f"git {' '.join(args)} en {repo}: "
                          f"{result.stderr.decode(errors='replace').strip()}")
    return result.stdout


def export_ref(repo, ref, dest):
    """Copia en DEST los archivos de la referencia REF de REPO."""
    try:
        commit = git(repo, "rev-parse", "--verify", "--end-of-options",
                     f"{ref}^{{commit}}").decode().strip()
    except BenchBroken as error:
        raise BenchBroken(f"la referencia {ref} no existe: {error}") from error
    archive = git(repo, "archive", "--format=tar", commit)
    with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
        tar.extractall(dest, filter="data")


def copy_worktree(repo, dest):
    """Copia en DEST los fuentes de REPO tal como están, sin compilados."""
    names = git(repo, "ls-files", "-z", "--cached", "--others",
                "--exclude-standard")
    dest = pathlib.Path(dest)
    dest.mkdir(parents=True, exist_ok=True)
    for name in map(os.fsdecode, filter(None, names.split(b"\0"))):
        source = pathlib.Path(repo, name)
        # Un archivo borrado sigue en el índice.
        if source.is_file() and source.suffix != ".elc":
            (dest / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(source, dest / name)


# Procesos

def stop(process):
    """Termina el grupo de PROCESS: SIGTERM y, si no basta, SIGKILL."""
    def send(signum):
        with contextlib.suppress(ProcessLookupError):
            os.killpg(process.pid, signum)

    try:
        send(signal.SIGTERM)
        with contextlib.suppress(subprocess.TimeoutExpired):
            process.wait(5)
    finally:
        send(signal.SIGKILL)
        process.wait()


@contextlib.contextmanager
def running(args, output, env, cwd=None):
    """Un proceso en su propio grupo, con su salida en el archivo OUTPUT."""
    with open(output, "wb") as file:
        process = subprocess.Popen(
            args, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=file,
            stderr=subprocess.STDOUT, start_new_session=True)
    try:
        yield process
    finally:
        stop(process)


def read_log(path, lines=None):
    """El texto de PATH, o solo sus últimas LINES líneas."""
    text = pathlib.Path(path).read_text(errors="replace")
    return "\n".join(text.splitlines()[-lines:]) if lines else text.strip()


def compile_tree(emacs, tree, output):
    """Compila los fuentes del paquete que hay en TREE; los avisos no fallan."""
    sources = sorted(p.name for p in tree.glob("*.el")
                     if not p.name.endswith("-autoloads.el"))
    command = [emacs, "-Q", "--batch", "-L", ".", "-f", "batch-byte-compile",
               *sources]
    with running(command, output, os.environ, cwd=tree) as process:
        try:
            code = process.wait(600)
        except subprocess.TimeoutExpired:
            raise BenchBroken("la compilación no termina") from None
    if code:
        raise BenchBroken(read_log(output))


@contextlib.contextmanager
def compositor(directory):
    """Un `weston' sin pantalla en DIRECTORY; da el entorno de sus clientes."""
    runtime = directory / "run"
    runtime.mkdir(mode=0o700)
    # Nada lleva a la pantalla ni al compositor del usuario.
    env = {k: v for k, v in os.environ.items()
           if k not in ("DISPLAY", "WAYLAND_DISPLAY", "SWAYSOCK")}
    env.update(XDG_RUNTIME_DIR=str(runtime), TMPDIR=str(directory),
               LIBGL_ALWAYS_SOFTWARE="1", GDK_BACKEND="wayland",
               NO_AT_BRIDGE="1", GSETTINGS_BACKEND="memory")
    output = directory / "weston.log"
    command = ["weston", "--backend=headless", "--renderer=gl",
               "--shell=kiosk", f"--width={WIDTH}", f"--height={HEIGHT}",
               "--no-config", "--idle-time=0"]
    with running(command, output, env) as weston:
        def socket():
            if weston.poll() is not None:
                raise BenchBroken(f"weston terminó con código "
                                  f"{weston.returncode}:\n"
                                  f"{read_log(output, 20)}")
            return next((p.name for p in runtime.glob("wayland-*")
                         if p.suffix != ".lock"), None)

        name = wait_until(socket, 15, "el socket de weston", BenchBroken)
        yield {**env, "WAYLAND_DISPLAY": name}


def wait_until(condition, seconds, what, error=InvalidRound):
    """El primer valor cierto de CONDITION; lanza ERROR al pasar SECONDS."""
    end = time.monotonic() + seconds
    while not (value := condition()):
        if time.monotonic() > end:
            raise error(f"no llegó en {seconds} s: {what}")
        time.sleep(0.1)
    return value


# Medición

def lisp(value):
    """VALUE escrito en Emacs Lisp."""
    if isinstance(value, bool):
        return "t" if value else "nil"
    if isinstance(value, list):
        return f"'({' '.join(map(lisp, value))})"
    if isinstance(value, (str, pathlib.Path)):
        return json.dumps(str(value))
    return str(value)


class Emacs:
    """El Emacs gráfico de una medición, con `bench.el' cargado."""

    def __init__(self, emacs, process, socket, directory):
        self.client = str(pathlib.Path(emacs).parent / "emacsclient")
        self.process, self.socket, self.directory = process, socket, directory

    def call(self, function, *args):
        """Llama a FUNCTION en Emacs y devuelve su resultado."""
        form = f"({' '.join([function, *map(lisp, args)])})"
        try:
            result = subprocess.run(
                [self.client, "-s", str(self.socket), "-e", form],
                capture_output=True, text=True, timeout=30)
        except subprocess.TimeoutExpired:
            raise InvalidRound(f"Emacs no responde a {function}") from None
        if result.returncode:
            raise InvalidRound(f"{function} falló: {result.stderr.strip()}")
        # Emacs imprime la cadena JSON como una cadena de Lisp.
        return json.loads(json.loads(result.stdout))

    def wait_for_window(self):
        def started():
            if self.process.poll() is not None:
                raise InvalidRound("Emacs terminó al arrancar")
            return self.socket.exists()

        wait_until(started, 60, "el servidor de Emacs")
        end = time.monotonic() + 10
        while True:
            status = self.call("bench-status")
            try:
                check_window(status["graphic"],
                             (status["width"], status["height"]),
                             (WIDTH, HEIGHT))
                return
            except InvalidRound:
                if time.monotonic() > end:
                    raise
                time.sleep(0.1)

    def cpu_seconds(self):
        """El tiempo de CPU que han gastado los hilos de Emacs."""
        try:
            tasks = pathlib.Path(f"/proc/{self.process.pid}/task")
            return sum(int((task / "schedstat").read_text().split()[0])
                       for task in tasks.iterdir()) / 1e9
        except OSError as error:
            raise InvalidRound(f"Emacs terminó: {error}") from error

    def open_terminals(self, scenario):
        """Abre las terminales de SCENARIO; devuelve sus contadores."""
        self.call("bench-reset")
        directory = pathlib.Path(tempfile.mkdtemp(dir=self.directory))
        counters = [directory / f"t{i}" for i in range(scenario.terminals)]
        self.call("bench-start", FAKE_PROGRAM, directory, scenario.hz,
                  scenario.history, [str(c) for c in counters],
                  scenario.visible)
        first = 1 if scenario.hz else 0
        wait_until(lambda: min(self.call("bench-status")["shown"]) >= first,
                   60, "las terminales pintadas")
        time.sleep(1)
        return counters

    def echo_times(self, scenario):
        """Teclea como pide SCENARIO; devuelve los ms de cada eco que llega."""
        self.call("bench-echo-start", scenario.keys, scenario.gap)
        end = time.monotonic() + scenario.keys * scenario.gap + ECHO_WAIT
        # Con un respiro para el eco de la última tecla.
        time.sleep(scenario.keys * scenario.gap + 0.8)
        while True:
            times = self.call("bench-echo-results")
            if len(times) >= scenario.keys or time.monotonic() >= end:
                return times
            time.sleep(0.1)

    def sample(self, scenario, seconds):
        """Mide SCENARIO, durante SECONDS si es de CPU."""
        counters = self.open_terminals(scenario)

        def frames():
            return [int(counter.read_text()) for counter in counters]

        if scenario.keys:
            first, begin = frames(), time.monotonic()
            times = self.echo_times(scenario)
            last, elapsed = frames(), time.monotonic() - begin
            status = self.call("bench-status")
            check_echoes(scenario.keys, len(times))
            sample = {"value": statistics.median(times)}
        else:
            before = self.call("bench-status")
            time.sleep(0.3)  # que no cuente lo que costó la llamada
            first, cpu, begin = frames(), self.cpu_seconds(), time.monotonic()
            time.sleep(seconds)
            used = self.cpu_seconds() - cpu
            last, elapsed = frames(), time.monotonic() - begin
            status = self.call("bench-status")
            between = status["time"] - before["time"]
            sample = {"value": 100 * used / elapsed,
                      "reads": (status["reads"] - before["reads"]) / between,
                      "draws": (status["draws"] - before["draws"]) / between}
        check_window(status["graphic"], (status["width"], status["height"]),
                     (WIDTH, HEIGHT))
        check_frames(scenario.hz, first, last, elapsed)
        check_shown(scenario.hz, last, status["shown"])
        return sample


def measure_tree(emacs, tree, names, seconds, directory):
    """Los escenarios NAMES del paquete compilado en TREE."""
    with compositor(directory) as env:
        socket, output = directory / "socket", directory / "emacs.log"
        command = [emacs, "-Q", f"--init-directory={directory / 'emacs.d'}",
                   "-l", str(HERE / "bench.el")]
        env = {**env, "BENCH_TREE": str(tree), "BENCH_SOCKET": str(socket)}
        with running(command, output, env) as process:
            client = Emacs(emacs, process, socket, directory)
            samples = {}
            step = "arranque"
            try:
                client.wait_for_window()
                for step in names:
                    samples[step] = client.sample(SCENARIOS[step], seconds)
                    log(f"  {step}: {samples[step]['value']:.1f} "
                        f"{SCENARIOS[step].unit}")
            except InvalidRound as error:
                raise InvalidRound(f"{step}: {error}\n"
                                   f"{read_log(output, 20)}") from error
            return samples


# Programa

@contextlib.contextmanager
def interruptible():
    """Convierte SIGINT, SIGTERM y SIGHUP en `Interrupted', una sola vez.

    SIGHUP sigue ignorada si ya lo estaba, como con `nohup'.  Las señales que
    lleguen después se ignoran, para no cortar la limpieza.
    """
    signals = [signal.SIGINT, signal.SIGTERM]
    if signal.getsignal(signal.SIGHUP) != signal.SIG_IGN:
        signals.append(signal.SIGHUP)

    def interrupt(signum, _frame):
        for other in signals:
            signal.signal(other, signal.SIG_IGN)
        raise Interrupted(signum)

    previous = [signal.signal(signum, interrupt) for signum in signals]
    try:
        yield
    finally:
        for signum, handler in zip(signals, previous):
            signal.signal(signum, handler)


def positive(kind, minimum_excluded=True):
    """Un tipo de argparse: un KIND mayor que cero, o no negativo."""
    def parse(text):
        value = kind(text)
        if value < 0 or (minimum_excluded and value == 0):
            raise ValueError(text)
        return value

    parse.__name__ = ("positive " if minimum_excluded
                      else "non-negative ") + kind.__name__
    return parse


def parse_arguments(argv):
    parser = argparse.ArgumentParser(
        description="Compara el coste de dos árboles del paquete.")
    parser.add_argument("base", help="carpeta o referencia de git")
    parser.add_argument("new", help="carpeta o referencia de git")
    parser.add_argument("--rounds", type=positive(int), default=6,
                        help="rondas válidas (por defecto %(default)s)")
    parser.add_argument("--max-invalid", type=positive(int, False), default=3,
                        help="rondas inválidas que se repiten en toda la "
                             "ejecución (por defecto %(default)s)")
    parser.add_argument("--seconds", type=positive(float), default=3.0,
                        help="duración de cada medición de CPU "
                             "(por defecto %(default)s)")
    parser.add_argument("--scenario", action="append", choices=SCENARIOS,
                        help="solo este escenario; se puede repetir")
    parser.add_argument("--fail-on-regression", action="store_true",
                        help=f"sale con {REGRESSION} si algún escenario "
                             "empeora")
    parser.add_argument("--json", metavar="ARCHIVO",
                        help="escribe también el resultado como JSON")
    return parser.parse_args(argv)


def compare(args, measure, directory):
    """Las filas de la comparación que piden ARGS, trabajando en DIRECTORY."""
    names = [n for n in SCENARIOS if n in (args.scenario or SCENARIOS)]
    trees = {tree: directory / tree for tree in TREES}
    for tree, dest in trees.items():
        source = getattr(args, tree)
        if os.path.isdir(source):
            copy_worktree(source, dest)
        else:
            export_ref(os.getcwd(), source, dest)

    if measure is None:
        emacs = shutil.which(os.environ.get("EMACS") or "emacs")
        if not emacs:
            raise BenchBroken("no se encuentra Emacs (variable EMACS)")
        emacs = os.path.abspath(emacs)
        for tree, dest in trees.items():
            try:
                compile_tree(emacs, dest, directory / f"{tree}.log")
            except BenchBroken as error:
                raise BenchBroken(
                    f"el árbol {TREES[tree]} ({getattr(args, tree)}) no "
                    f"compila:\n{error}") from error

        def measure(tree):
            log(f" árbol {TREES[tree]}")
            with tempfile.TemporaryDirectory(dir=directory) as work:
                return measure_tree(emacs, trees[tree], names, args.seconds,
                                    pathlib.Path(work))

    rounds = run_rounds(measure, args.rounds, args.max_invalid)
    margins = {name: SCENARIOS[name].margin for name in names}
    return summarize(rounds, margins)


def main(argv=None, measure=None):
    """Compara los árboles de ARGV y devuelve el código de salida.

    MEASURE sustituye a la medición: recibe "base" o "new" y devuelve
    {escenario: {"value", "reads", "draws"}}.
    """
    args = parse_arguments(argv)
    try:
        with interruptible(), \
             tempfile.TemporaryDirectory(prefix="cmb-") as directory:
            # Un resultado anterior no debe pasar por el de esta ejecución.
            if args.json:
                pathlib.Path(args.json).unlink(missing_ok=True)
            rows = compare(args, measure, pathlib.Path(directory))
            print(render(rows), flush=True)
            if args.json:
                write_result(args.json, rows)
    except Interrupted as interruption:
        log("interrumpido")
        return 128 + interruption.args[0]
    except Unmeasurable as error:
        log(f"no se puede medir la versión nueva, posible regresión: {error}")
        return UNMEASURABLE
    except BenchBroken as error:
        log(f"banco roto: {error}")
        return 1
    except Exception as error:
        log(f"{traceback.format_exc()}banco roto: {error}")
        return 1
    if args.fail_on_regression and any(row.worse for row in rows):
        return REGRESSION
    return 0


if __name__ == "__main__":
    sys.exit(main())
