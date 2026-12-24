#!/usr/bin/env python3
# Copyright (C) 2026 Hector Orellana
# SPDX-License-Identifier: GPL-3.0-or-later
"""Fake benchmark for the search tests (test_bisect_regression.py).

It takes the arguments of bench.py and uses its `main' with a made-up
measurement, so the table, the JSON and the exit codes are the real ones.  The
cost of a tree is 100 plus the sum of the `;; cost SCENARIO N' lines of the
`.el' files at its root.  A root `.el' with the line `;; does not compile'
breaks the comparison.

Environment variables:
  REAL_BENCH       the true bench.py (default: the one in this folder)
  FAKE_BENCH_LOG   file where each call appends a JSON line
  FAKE_BENCH_SPEC  JSON with the failures to simulate; trees are named by their
                   fingerprint (bench_testlib.tree_fingerprint):
    "noise": {fingerprint: N}  add N the first time it is measured as NEW
    "broken_from": N           from call N on the benchmark is broken
    "broken_pairs": [[b, n]]   those comparisons fail
    "die": {"from": N, "code": C, "json": TEXT or null}
                               from call N on exit with C without measuring,
                               with that TEXT in the --json file, or no file
    "exit_new": {fingerprint: C}
                               exit with C, without measuring or leaving
                               --json, if that tree is the NEW one
    "delay_from": N            from call N on wait, after writing its PID in
                               FAKE_BENCH_LOG.waiting
    "delay_seconds": S         how long to wait (default: 30)
"""
import importlib.util
import json
import os
import pathlib
import re
import sys
import tempfile
import time

REAL = pathlib.Path(os.environ.get("REAL_BENCH")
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
# The tests copy this file as `bench.py': whoever imports it sees the real one.
globals().update({name: value for name, value in vars(real).items()
                  if not name.startswith("__") and name not in globals()
                  and name != "main"})


def read_tree(source):
    """The fingerprint, cost per scenario and whether tree SOURCE compiles."""
    with tempfile.TemporaryDirectory(prefix="fake-") as directory:
        dest = pathlib.Path(directory)
        if os.path.isdir(source):
            real.copy_worktree(source, dest)
        else:
            real.export_ref(os.getcwd(), source, dest)
        costs = dict.fromkeys(real.SCENARIOS, 100.0)
        compiles = True
        for path in dest.glob("*.el"):
            for line in path.read_text(encoding="utf-8").splitlines():
                if line == ";; does not compile":
                    compiles = False
                elif found := re.fullmatch(r";; cost (.+) (-?[\d.]+)", line):
                    costs[found[1]] += float(found[2])
        return tree_fingerprint(dest), costs, compiles


def option(argv, name):
    """The value of option NAME in ARGV, or None."""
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
        print(f"broken benchmark: {error}", file=sys.stderr)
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
            pathlib.Path(f"{log}.waiting").write_text(str(os.getpid()))
            time.sleep(spec.get("delay_seconds", 30))
        if number >= spec.get("broken_from", number + 1):
            raise real.BenchBroken("the compositor does not start")
        if [base, new] in spec.get("broken_pairs", []):
            raise real.BenchBroken("Emacs does not respond in this comparison")
        _, costs, compiles = trees[tree]
        if not compiles:
            raise real.BenchBroken(f"the {real.TREES[tree]} tree does not compile")
        samples = {}
        for name, scenario in real.SCENARIOS.items():
            value = costs[name] + (noise if tree == "new" else 0.0)
            samples[name] = ({"value": value} if scenario.unit == "ms" else
                             {"value": value, "reads": 20, "draws": 5})
        return samples

    return real.main(argv, measure=measure)


if __name__ == "__main__":
    sys.exit(main())
