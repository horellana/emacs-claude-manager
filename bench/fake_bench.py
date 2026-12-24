#!/usr/bin/env python3
"""Banco falso para los tests de la búsqueda (test_bisect_regression.py).

Acepta los argumentos de bench.py y usa su `main' con una medición inventada,
así que la tabla, el JSON y los códigos de salida son los reales.  El coste de
un árbol es 100 más la suma de las líneas `;; coste ESCENARIO N' de los `.el' de
su raíz.  Un `.el' de la raíz con la línea `;; no compila' rompe la comparación.

Variables de entorno:
  BANCO_REAL       el bench.py verdadero (por defecto, el de esta carpeta)
  FAKE_BENCH_LOG   archivo donde cada llamada añade una línea JSON
  FAKE_BENCH_SPEC  JSON con los fallos que simular; los árboles se nombran por
                   su huella (bench_testlib.tree_fingerprint):
    "noise": {huella: N}       suma N la primera vez que se mide como NUEVO
    "broken_from": N           desde la llamada N el banco está roto
    "broken_pairs": [[b, n]]   esas comparaciones fallan
    "die": {"from": N, "code": C, "json": TEXTO o null}
                               desde la llamada N sale con C sin medir, con ese
                               TEXTO en el archivo de --json, o sin archivo
    "exit_new": {huella: C}    sale con C, sin medir ni dejar --json, si ese
                               árbol es el NUEVO
    "delay_from": N            desde la llamada N espera, tras escribir su PID
                               en FAKE_BENCH_LOG.esperando
    "delay_seconds": S         cuánto espera (por defecto, 30)
"""
import importlib.util
import json
import os
import pathlib
import re
import sys
import tempfile
import time

REAL = pathlib.Path(os.environ.get("BANCO_REAL")
                    or pathlib.Path(__file__).resolve().parent / "bench.py")
sys.path.append(str(REAL.parent))
from bench_testlib import tree_fingerprint  # noqa: E402


def load_real():
    spec = importlib.util.spec_from_file_location("bench_real", REAL)
    module = importlib.util.module_from_spec(spec)
    sys.modules["bench_real"] = module
    spec.loader.exec_module(module)
    return module


real = load_real()
# Los tests copian este archivo como `bench.py': quien lo importe ve el real.
globals().update({name: value for name, value in vars(real).items()
                  if not name.startswith("__") and name not in globals()
                  and name != "main"})


def read_tree(source):
    """La huella, el coste por escenario y si compila el árbol SOURCE."""
    with tempfile.TemporaryDirectory(prefix="falso-") as directory:
        dest = pathlib.Path(directory)
        if os.path.isdir(source):
            real.copy_worktree(source, dest)
        else:
            real.export_ref(os.getcwd(), source, dest)
        costs = dict.fromkeys(real.SCENARIOS, 100.0)
        compiles = True
        for path in dest.glob("*.el"):
            for line in path.read_text(encoding="utf-8").splitlines():
                if line == ";; no compila":
                    compiles = False
                elif found := re.fullmatch(r";; coste (.+) (-?[\d.]+)", line):
                    costs[found[1]] += float(found[2])
        return tree_fingerprint(dest), costs, compiles


def option(argv, name):
    """El valor de la opción NAME en ARGV, o None."""
    for i, arg in enumerate(argv):
        if arg == name:
            return argv[i + 1]
        if arg.startswith(f"{name}="):
            return arg.partition("=")[2]
    return None


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    spec = json.loads(os.environ.get("FAKE_BENCH_SPEC") or "{}")
    log = pathlib.Path(os.environ["FAKE_BENCH_LOG"])
    args = real.parse_arguments(argv)
    try:
        trees = {"base": read_tree(args.base), "new": read_tree(args.new)}
    except real.BenchBroken as error:
        print(f"banco roto: {error}", file=sys.stderr)
        return 1
    base, new = trees["base"][0], trees["new"][0]
    previous = ([json.loads(line) for line in log.read_text().splitlines()]
                if log.exists() else [])
    number = len(previous) + 1
    with log.open("a") as file:
        file.write(json.dumps({
            "base": base, "new": new, "pid": os.getpid(),
            "scenarios": args.scenario or list(real.SCENARIOS)}) + "\n")

    die = spec.get("die")
    if die and number >= die["from"]:
        if path := option(argv, "--json"):
            pathlib.Path(path).unlink(missing_ok=True)
            if die["json"] is not None:
                pathlib.Path(path).write_text(die["json"])
        return die["code"]
    if new in spec.get("exit_new", {}):
        if path := option(argv, "--json"):
            pathlib.Path(path).unlink(missing_ok=True)
        return spec["exit_new"][new]

    noise = 0.0
    if all(call["new"] != new for call in previous):
        noise = spec.get("noise", {}).get(new, 0.0)

    def measure(tree):
        if number >= spec.get("delay_from", number + 1):
            pathlib.Path(f"{log}.esperando").write_text(str(os.getpid()))
            time.sleep(spec.get("delay_seconds", 30))
        if number >= spec.get("broken_from", number + 1):
            raise real.BenchBroken("el compositor no arranca")
        if [base, new] in spec.get("broken_pairs", []):
            raise real.BenchBroken("Emacs no responde en esta comparación")
        _, costs, compiles = trees[tree]
        if not compiles:
            raise real.BenchBroken(f"el árbol {real.TREES[tree]} no compila")
        samples = {}
        for name, scenario in real.SCENARIOS.items():
            value = costs[name] + (noise if tree == "new" else 0.0)
            samples[name] = ({"value": value} if scenario.unit == "ms" else
                             {"value": value, "reads": 20, "draws": 5})
        return samples

    return real.main(argv, measure=measure)


if __name__ == "__main__":
    sys.exit(main())
