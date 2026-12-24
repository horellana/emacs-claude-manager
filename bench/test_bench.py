"""Tests del banco sin pantalla ni Emacs: cálculo, rondas, tabla y árboles.

    python3 -m unittest discover -s bench -p test_bench.py
"""
import contextlib
import importlib.util
import io
import json
import os
import pathlib
import re
import signal
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
import uuid
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from bench_testlib import (BENCH_DIR, GIT_ENV, ROOT, column, git, make_repo,
                           numbers, rows_by_scenario, table, write_files)

CPU_SCENARIOS = ("visible", "4, 1 visible", "oculta 5000", "quieto")
ECHO_SCENARIOS = ("eco reposo", "eco seguido")


def load_bench():
    """Carga bench/bench.py por su ruta: `bench' es también esta carpeta."""
    spec = importlib.util.spec_from_file_location("bench_cli",
                                                  BENCH_DIR / "bench.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules["bench_cli"] = module
    spec.loader.exec_module(module)
    return module


def field(row, name):
    return row[name] if isinstance(row, dict) else getattr(row, name)


class BenchCase(unittest.TestCase):
    def setUp(self):
        try:
            self.bench = load_bench()
        except FileNotFoundError:
            self.fail("no existe bench/bench.py")

    # Mediciones simuladas

    def sample(self, value, scenario="visible", reads=20, draws=5):
        """La medición de un escenario; el eco solo tiene valor."""
        if scenario in ECHO_SCENARIOS:
            return {"value": value}
        return {"value": value, "reads": reads, "draws": draws}

    def rounds(self, scenario, pairs):
        """Rondas de SCENARIO a partir de PAIRS de (base, nuevo)."""
        return [{"base": {scenario: self.sample(b, scenario)},
                 "new": {scenario: self.sample(n, scenario)}}
                for b, n in pairs]

    def summary(self, pairs, margin=1000.0, scenario="visible"):
        rows = self.bench.summarize(self.rounds(scenario, pairs),
                                    {scenario: margin})
        self.assertEqual(1, len(rows))
        self.assertEqual(scenario, field(rows[0], "scenario"))
        return rows[0]


class MedianTest(BenchCase):
    def test_difference_is_the_median_of_the_per_round_differences(self):
        row = self.summary([(10, 12), (20, 21), (30, 45)])
        self.assertEqual((2, 1, 15), (field(row, "diff"), field(row, "low"),
                                      field(row, "high")))

    def test_even_number_of_rounds_averages_the_two_central_differences(self):
        row = self.summary([(10, 11), (10, 20), (10, 14), (10, 12)])
        self.assertEqual(3, field(row, "diff"))

    def test_single_round_has_no_spread(self):
        row = self.summary([(10, 14)])
        self.assertEqual((4, 4, 4), (field(row, "diff"), field(row, "low"),
                                     field(row, "high")))

    def test_spread_keeps_the_sign_of_each_extreme(self):
        row = self.summary([(10, 8), (10, 11), (10, 13)])
        self.assertEqual((-2, 3), (field(row, "low"), field(row, "high")))


class WorseMarkTest(BenchCase):
    def test_median_above_the_margin_is_marked_worse(self):
        self.assertTrue(field(self.summary([(10, 15)], margin=2.0), "worse"))

    def test_median_equal_to_the_margin_is_marked_worse(self):
        self.assertTrue(field(self.summary([(10.0, 12.0)], margin=2.0),
                              "worse"))

    def test_median_just_below_the_margin_is_not_marked(self):
        self.assertFalse(field(self.summary([(10.0, 11.5)], margin=2.0),
                               "worse"))

    def test_improvement_beyond_the_margin_is_not_marked_and_is_negative(self):
        row = self.summary([(20, 10), (21, 10), (22, 10)], margin=2.0)
        self.assertFalse(field(row, "worse"))
        self.assertEqual(-11, field(row, "diff"))

    def test_one_extreme_round_does_not_mark_the_scenario(self):
        row = self.summary([(10, 10.5), (10, 10.5), (10, 60)], margin=2.0)
        self.assertFalse(field(row, "worse"))

    def test_each_scenario_is_judged_against_its_own_margin(self):
        for strict, lax in (("visible", "quieto"),
                            ("eco reposo", "eco seguido")):
            with self.subTest(strict=strict, lax=lax):
                rounds = [{
                    "base": {s: self.sample(10, s) for s in (strict, lax)},
                    "new": {s: self.sample(13, s) for s in (strict, lax)}}]
                rows = self.bench.summarize(rounds, {strict: 1.0, lax: 8.0})
                self.assertEqual(
                    {strict: True, lax: False},
                    {field(r, "scenario"): bool(field(r, "worse"))
                     for r in rows})


class ScenariosTest(BenchCase):
    def test_every_scenario_of_the_design_is_measured_in_its_unit(self):
        units = {name: s.unit for name, s in self.bench.SCENARIOS.items()}
        for name in CPU_SCENARIOS:
            self.assertEqual("%", units.get(name), name)
        for name in ECHO_SCENARIOS:
            self.assertEqual("ms", units.get(name), name)

    def test_every_scenario_has_a_positive_margin_and_a_unit(self):
        self.assertTrue(self.bench.SCENARIOS)
        for name, scenario in self.bench.SCENARIOS.items():
            with self.subTest(name):
                self.assertIsInstance(scenario.margin, (int, float))
                self.assertGreater(scenario.margin, 0)
                self.assertIn(scenario.unit, ("%", "ms"))

    def test_cpu_scenarios_open_the_terminals_of_the_design(self):
        # nombre: (terminales, visible, líneas de historial, fotogramas/s)
        expected = {"visible": (1, True, 0, 20),
                    "4, 1 visible": (4, True, 0, 20),
                    "oculta 5000": (1, False, 5000, 20)}
        for name, shape in expected.items():
            with self.subTest(name):
                s = self.bench.SCENARIOS[name]
                self.assertEqual(shape, (s.terminals, s.visible, s.history,
                                         s.hz))
                self.assertEqual(0, s.keys)
        quiet = self.bench.SCENARIOS["quieto"]
        self.assertEqual((0, 0), (quiet.hz, quiet.keys))

    def test_echo_scenarios_type_in_a_visible_terminal_resting_or_not(self):
        for name in ECHO_SCENARIOS:
            with self.subTest(name):
                s = self.bench.SCENARIOS[name]
                self.assertEqual((1, True), (s.terminals, s.visible))
                self.assertGreater(s.keys, 0)
        # Una sesión vuelve al reposo 1 s después de una tecla.
        self.assertGreater(self.bench.SCENARIOS["eco reposo"].gap, 1.0)
        self.assertLess(self.bench.SCENARIOS["eco seguido"].gap, 1.0)


class Measure:
    """Medición simulada.

    Cada llamada da el siguiente paso de SCRIPT, una excepción que lanzar o
    None; agotado el guion, todas miden bien.  El valor de cada medición es el
    número de la llamada, para saber cuál se usó.
    """

    def __init__(self, script=()):
        self.script = list(script)
        self.calls = []

    def __call__(self, tree):
        self.calls.append(tree)
        step = self.script.pop(0) if self.script else None
        if step is not None:
            raise step
        return {"visible": {"value": len(self.calls), "reads": 20, "draws": 5}}


class RoundsTest(BenchCase):
    def invalid(self, reason="visible: ritmo lento"):
        return self.bench.InvalidRound(reason)

    def test_rounds_alternate_which_tree_goes_first(self):
        measure = Measure()
        result = self.bench.run_rounds(measure, 4, 0)
        self.assertEqual(["base", "new", "new", "base",
                          "base", "new", "new", "base"], measure.calls)
        self.assertEqual(4, len(result))
        # Cada medición queda bajo su árbol, sea cual sea el orden.
        self.assertEqual(
            [(1, 2), (4, 3), (5, 6), (8, 7)],
            [(r["base"]["visible"]["value"], r["new"]["visible"]["value"])
             for r in result])

    def test_invalid_second_measurement_repeats_the_whole_pair(self):
        # La segunda ronda va new, base: falla base, su segundo árbol.
        measure = Measure([None, None, None, self.invalid()])
        result = self.bench.run_rounds(measure, 2, 3)
        self.assertEqual(["base", "new", "new", "base", "new", "base"],
                         measure.calls)
        self.assertEqual(5, result[1]["new"]["visible"]["value"])
        self.assertEqual(6, result[1]["base"]["visible"]["value"])

    def test_invalid_first_measurement_skips_the_second_tree(self):
        measure = Measure([self.invalid()])
        self.bench.run_rounds(measure, 1, 3)
        self.assertEqual(["base", "base", "new"], measure.calls)

    def test_repeated_round_still_gives_the_requested_rounds_alternating(self):
        measure = Measure([None, None, self.invalid()])
        result = self.bench.run_rounds(measure, 4, 3)
        self.assertEqual(4, len(result))
        self.assertEqual(["base", "new", "new", "new", "base",
                          "base", "new", "new", "base"], measure.calls)

    def test_as_many_invalid_rounds_as_the_limit_are_tolerated(self):
        measure = Measure([self.invalid() for _ in range(3)])
        self.assertEqual(1, len(self.bench.run_rounds(measure, 1, 3)))
        self.assertEqual(["base", "base", "base", "base", "new"],
                         measure.calls)

    def test_one_invalid_round_over_the_limit_breaks_the_bench_at_once(self):
        measure = Measure([self.invalid() for _ in range(4)])
        with self.assertRaises(self.bench.BenchBroken):
            self.bench.run_rounds(measure, 1, 3)
        self.assertEqual(4, len(measure.calls))

    def test_limit_counts_the_invalid_rounds_of_the_whole_run(self):
        # Una o dos inválidas por ronda, nunca cuatro seguidas.
        measure = Measure([self.invalid(), None, None,
                           self.invalid(), None, None,
                           self.invalid(), self.invalid()])
        with self.assertRaises(self.bench.BenchBroken):
            self.bench.run_rounds(measure, 3, 3)
        self.assertEqual(8, len(measure.calls))

    def test_limit_message_says_how_many_where_and_why(self):
        # Base falla una vez y después new siempre: con un fallo en la base,
        # el tope agotado sigue siendo un banco roto.
        script = [self.invalid()]
        for _ in range(6):
            failure = self.invalid("quieto: el programa fue demasiado lento")
            # La ronda 0 va base, new en todos los intentos.
            script += [None, failure]
        measure = Measure(script)
        with self.assertRaises(self.bench.BenchBroken) as broken:
            self.bench.run_rounds(measure, 1, 6)
        message = str(broken.exception)
        self.assertRegex(message, r"\b7\b")
        self.assertRegex(message, r"\b(new|nuevo)\b")
        self.assertIn("quieto", message)
        self.assertIn("el programa fue demasiado lento", message)

    def test_broken_bench_stops_at_the_first_attempt(self):
        measure = Measure([self.bench.BenchBroken("el compositor no arranca")])
        with self.assertRaises(self.bench.BenchBroken):
            self.bench.run_rounds(measure, 3, 5)
        self.assertEqual(["base"], measure.calls)


class ValidityTest(BenchCase):
    def assertValid(self, check, *args):
        try:
            check(*args)
        except self.bench.InvalidRound as error:
            self.fail(f"{args} debía ser válido: {error}")

    def assertInvalid(self, check, *args):
        with self.assertRaises(self.bench.InvalidRound, msg=str(args)):
            check(*args)

    def test_fake_program_writing_at_its_rate_is_valid(self):
        self.assertValid(self.bench.check_frames, 20, [100], [160], 3.0)

    def test_fake_program_writing_at_half_its_rate_is_invalid(self):
        self.assertInvalid(self.bench.check_frames, 20, [100], [130], 3.0)

    def test_one_slow_terminal_out_of_four_is_invalid(self):
        self.assertInvalid(self.bench.check_frames, 20,
                           [100, 100, 100, 100], [160, 160, 130, 160], 3.0)

    def test_still_program_that_writes_nothing_is_valid(self):
        self.assertValid(self.bench.check_frames, 0, [0], [0], 3.0)

    def test_still_program_that_writes_is_invalid(self):
        self.assertInvalid(self.bench.check_frames, 0, [0], [5], 3.0)

    def test_terminal_showing_a_recent_frame_is_valid(self):
        # 0,2 s de agrupación a 20 Hz son cuatro fotogramas.
        self.assertValid(self.bench.check_shown, 20,
                         [200, 200], [200, 196])

    def test_terminal_showing_a_very_old_frame_is_invalid(self):
        self.assertInvalid(self.bench.check_shown, 20, [200, 200], [200, 20])

    def test_terminal_that_never_drew_a_frame_is_invalid(self):
        for hz, written in ((20, 10), (0, 0)):
            with self.subTest(hz=hz):
                self.assertInvalid(self.bench.check_shown, hz, [written], [-1])

    def test_still_terminal_showing_its_only_frame_is_valid(self):
        self.assertValid(self.bench.check_shown, 0, [0], [0])

    def test_graphic_window_of_the_requested_size_is_valid(self):
        self.assertValid(self.bench.check_window,
                         True, (3840, 2128), (3840, 2128))

    def test_window_off_by_one_pixel_is_invalid(self):
        for size in ((3839, 2128), (3840, 2129)):
            with self.subTest(size=size):
                self.assertInvalid(self.bench.check_window,
                                   True, size, (3840, 2128))

    def test_emacs_without_graphics_is_invalid(self):
        self.assertInvalid(self.bench.check_window,
                           False, (3840, 2128), (3840, 2128))

    def test_every_key_echoed_is_valid(self):
        self.assertValid(self.bench.check_echoes, 25, 25)

    def test_missing_echoes_are_invalid(self):
        for received in (24, 0):
            with self.subTest(received=received):
                self.assertInvalid(self.bench.check_echoes, 25, received)


class TempDirCase(BenchCase):
    """Directorio temporal y git aislado de la configuración del usuario."""

    def setUp(self):
        super().setUp()
        directory = tempfile.TemporaryDirectory(prefix="cmbu-")
        self.addCleanup(directory.cleanup)
        self.tmp = pathlib.Path(directory.name)
        # Sin Emacs: con una medición inyectada no hace falta ninguno.
        env = mock.patch.dict(os.environ, {**GIT_ENV,
                                           "EMACS": "/no/hay/emacs"})
        env.start()
        self.addCleanup(env.stop)


class MainCase(TempDirCase):
    def setUp(self):
        super().setUp()
        repo = make_repo(self.tmp / "repo", {"paquete.el": ";; v1\n"})
        previous = os.getcwd()
        os.chdir(repo)
        self.addCleanup(os.chdir, previous)

    def main(self, *argv, measure, refs=("HEAD", ".")):
        """Ejecuta `main' y devuelve (código, stdout, stderr)."""
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            try:
                code = self.bench.main([*refs, *argv], measure=measure)
            except SystemExit as stop:  # así salen los errores de argparse
                code = stop.code
        return code, out.getvalue(), err.getvalue()

    def fake(self, base, new):
        """Medición de todos los escenarios que anota sus llamadas.

        BASE y NEW son el valor de cada árbol, o un dict por escenario.
        """
        calls = []

        def measure(tree):
            calls.append(tree)
            value = base if tree == "base" else new
            return {name: self.sample(
                        value[name] if isinstance(value, dict) else value,
                        name)
                    for name in (*CPU_SCENARIOS, *ECHO_SCENARIOS)}

        measure.calls = calls
        return measure


class ExitCodeTest(MainCase):
    def test_regression_is_marked_in_its_row_and_exits_successfully(self):
        new = dict.fromkeys((*CPU_SCENARIOS, *ECHO_SCENARIOS), 1)
        new["visible"] = 1000000
        code, out, err = self.main("--rounds", "3",
                                   measure=self.fake(1, new))
        self.assertEqual(0, code, err)
        marked = [name for name, row in rows_by_scenario(out).items()
                  if "empeora" in " ".join(row)]
        self.assertEqual(["visible"], marked)
        self.assertNotIn("banco roto", out + err)

    def test_run_without_regressions_marks_nothing(self):
        code, out, err = self.main("--rounds", "2", measure=self.fake(7, 7))
        self.assertEqual(0, code, err)
        self.assertTrue(rows_by_scenario(out))
        self.assertNotIn("empeora", out + err)

    def test_too_many_invalid_rounds_exit_as_a_broken_bench_without_table(self):
        def measure(tree):
            raise self.bench.InvalidRound("visible: ritmo lento")

        code, out, err = self.main("--max-invalid", "2", measure=measure)
        self.assertNotIn(code, (0, None))
        self.assertIn("banco roto", err)
        self.assertEqual(([], []), table(out))
        self.assertNotIn("empeora", out + err)

    def test_broken_bench_is_reported_after_a_single_attempt(self):
        measure = Measure([self.bench.BenchBroken("el compositor no arranca")])
        code, out, err = self.main(measure=measure)
        self.assertNotIn(code, (0, None))
        self.assertIn("banco roto", err)
        self.assertIn("el compositor no arranca", err)
        self.assertEqual(1, len(measure.calls))

    def test_unexpected_error_is_reported_as_a_broken_bench(self):
        code, out, err = self.main(
            measure=Measure([RuntimeError("se llenó el disco")]))
        self.assertNotIn(code, (0, None))
        self.assertIn("banco roto", err)
        self.assertIn("se llenó el disco", err)


class FailOnRegressionTest(MainCase):
    def test_exit_code_three_only_for_a_regression_with_the_same_table(self):
        for name, base, new, expected in (("empeora", 10, 1000, 3),
                                          ("igual", 10, 10, 0),
                                          ("mejora mucho", 1000, 10, 0)):
            with self.subTest(name):
                code, plain, err = self.main("--rounds", "2",
                                             measure=self.fake(base, new))
                self.assertEqual(0, code, err)
                code, out, err = self.main("--rounds", "2",
                                           "--fail-on-regression",
                                           measure=self.fake(base, new))
                self.assertEqual(expected, code, err)
                self.assertEqual(plain, out)

    def test_broken_bench_still_exits_with_one_when_failing_on_regressions(
            self):
        code, out, err = self.main(
            "--fail-on-regression",
            measure=Measure([self.bench.BenchBroken("el compositor murió")]))
        self.assertEqual(1, code, err)
        self.assertIn("banco roto", err)


class JsonResultTest(MainCase):
    def measure(self):
        """Tres rondas en las que solo `visible' sube: 2, 3 y 7."""
        news = iter((12, 13, 17))

        def measure(tree):
            new = next(news) if tree == "new" else None
            samples = {}
            for name in self.bench.SCENARIOS:
                value = new if tree == "new" and name == "visible" else 10
                reads, draws = (41, 27) if tree == "new" else (88, 77)
                samples[name] = self.sample(value, name, reads, draws)
            return samples

        return measure

    def test_json_file_has_one_row_per_scenario_with_the_measured_values(self):
        path = self.tmp / "resultado.json"
        code, plain, err = self.main("--rounds", "3", measure=self.measure())
        self.assertEqual(0, code, err)
        code, out, err = self.main("--rounds", "3", "--json", str(path),
                                   measure=self.measure())
        self.assertEqual(0, code, err)
        self.assertEqual(plain, out)

        rows = json.loads(path.read_text(encoding="utf-8"))["rows"]
        self.assertEqual(list(self.bench.SCENARIOS),
                         [row["scenario"] for row in rows])
        by_name = {row["scenario"]: row for row in rows}
        for name, row in by_name.items():
            with self.subTest(name):
                scenario = self.bench.SCENARIOS[name]
                self.assertEqual((scenario.unit, scenario.margin),
                                 (row["unit"], row["margin"]))
        expected = {
            "visible": (10, 13, 3, 2, 7, 41, 27, True),
            "quieto": (10, 10, 0, 0, 0, 41, 27, False),
            "eco reposo": (10, 10, 0, 0, 0, None, None, False),
        }
        for name, values in expected.items():
            with self.subTest(name):
                self.assertEqual(values, tuple(
                    by_name[name][key]
                    for key in ("base", "new", "diff", "low", "high", "reads",
                                "draws", "worse")))

    def test_broken_bench_leaves_no_json_file_not_even_an_older_one(self):
        for name, old in (("sin archivo previo", None),
                          ("con un resultado anterior", '{"rows": []}')):
            with self.subTest(name):
                path = self.tmp / f"{name}.json"
                if old:
                    path.write_text(old, encoding="utf-8")
                # La primera ronda mide bien; el banco se rompe después.
                measure = Measure([None, None,
                                   self.bench.BenchBroken("weston murió")])
                code, out, err = self.main("--rounds", "3", "--json",
                                           str(path), measure=measure)
                self.assertEqual(1, code, err)
                self.assertFalse(path.exists())


class UnmeasurableTreeTest(MainCase):
    def failing(self, trees):
        """Mide bien salvo que sus primeras llamadas sigan TREES.

        TREES dice, por orden, qué árbol falla en cada intento; el último se
        repite siempre.  Las llamadas quedan en `calls'.
        """
        pending = list(trees)
        self.calls = []

        def measure(tree):
            self.calls.append(tree)
            if tree == pending[0]:
                if len(pending) > 1:
                    pending.pop(0)
                raise self.bench.InvalidRound("visible: ritmo lento")
            return {"visible": self.sample(10)}

        return measure

    def run_to_the_limit(self, trees, *options):
        path = self.tmp / "resultado.json"
        path.write_text('{"rows": []}', encoding="utf-8")
        code, out, err = self.main(
            "--rounds", "3", "--max-invalid", "2", "--json", str(path),
            *options, measure=self.failing(trees))
        self.assertEqual(([], []), table(out))
        self.assertFalse(path.exists(), "quedó un resultado")
        return code, (out + err).lower(), err.lower()

    def test_only_the_new_tree_failing_is_a_possible_regression(self):
        for options in ((), ("--fail-on-regression",)):
            with self.subTest(options=options):
                code, output, err = self.run_to_the_limit(["new"], *options)
                self.assertEqual(4, code, err)
                self.assertIn("posible regresión", err)
                self.assertNotIn("banco roto", output)

    def test_any_invalid_round_in_the_base_is_still_a_broken_bench(self):
        for name, trees in (
                ("todas en la base", ["base"]),
                ("la primera en la base", ["base", "new"]),
                ("la última en la base", ["new", "new", "base"])):
            for options in ((), ("--fail-on-regression",)):
                with self.subTest(name, options=options):
                    code, output, err = self.run_to_the_limit(trees, *options)
                    self.assertEqual(1, code, err)
                    self.assertIn("banco roto", err)
                    self.assertNotIn("posible regresión", output)

    def test_both_trees_failing_from_an_odd_round_is_a_broken_bench(self):
        # La segunda ronda empieza por el nuevo: los reintentos no llegan a
        # la base aunque también falle.
        measure = Measure([None, None,
                           *(self.bench.InvalidRound("visible: ritmo lento")
                             for _ in range(10))])
        code, out, err = self.main("--rounds", "3", "--max-invalid", "2",
                                   measure=measure)
        self.assertEqual(1, code, err)
        self.assertEqual(([], []), table(out))
        self.assertIn("banco roto", err)
        self.assertNotIn("posible regresión", (out + err).lower())

    def test_base_is_measured_once_more_before_blaming_the_new_tree(self):
        code, output, err = self.run_to_the_limit(["new"])
        self.assertEqual(4, code, err)
        self.assertEqual(["base", "new"] * 3 + ["base"], self.calls)

    def test_base_is_checked_again_when_the_new_tree_starts_the_round(self):
        news = iter([False])

        def measure(tree):
            calls.append(tree)
            # El árbol nuevo solo mide bien la primera vez.
            if tree == "new" and next(news, True):
                raise self.bench.InvalidRound("visible: ritmo lento")
            return {"visible": self.sample(10)}

        calls = []
        code, out, err = self.main("--rounds", "3", "--max-invalid", "2",
                                   measure=measure)
        self.assertEqual(4, code, err)
        self.assertEqual(["base", "new", "new", "new", "new", "base"], calls)

    def test_broken_bench_after_a_base_failure_is_not_checked_again(self):
        code, output, err = self.run_to_the_limit(["base", "new"])
        self.assertEqual(1, code, err)
        self.assertEqual(["base", "base", "new", "base", "new"], self.calls)


# Sustitutos de weston, Emacs y emacsclient para ejecutar bench.py entero.

MARK = "CMB_TEST_MARK"

STUB_WESTON = """
import os, pathlib, time
pathlib.Path(os.environ["XDG_RUNTIME_DIR"], "wayland-1").touch()
while True:
    time.sleep(1)
"""

# Lo común de emacs y emacsclient: el estado vive junto al socket del servidor.
STUB_COMMON = """
import json, os, pathlib, re, sys, time

def frame(run):
    return int((time.time() - run["start"]) * run["hz"]) + bool(run["hz"])

def write_counters(run):
    for name in run["counters"]:
        temporary = pathlib.Path(f"{name}.{os.getpid()}")
        temporary.write_text("%012d" % frame(run))
        temporary.replace(name)

def load(path):
    return json.loads(path.read_text()) if path.exists() else None

def save(path, value):
    temporary = path.with_suffix(".nuevo")
    temporary.write_text(json.dumps(value))
    temporary.replace(path)
"""

STUB_EMACS = """
if "--batch" in sys.argv:
    sys.exit(0)
socket = pathlib.Path(os.environ["BENCH_SOCKET"])
socket.touch()
while True:
    if run := load(socket.parent / "terminales.json"):
        write_counters(run)
    time.sleep(0.02)
"""

# Cada eco llega ECHO_DELAY segundos después de su tecla.
STUB_CLIENT = r"""
directory = pathlib.Path(sys.argv[sys.argv.index("-s") + 1]).parent
terminals, echo = directory / "terminales.json", directory / "eco.json"
form = sys.argv[-1]
function = form[1:-1].split()[0]
result = True
if function == "bench-reset":
    terminals.unlink(missing_ok=True)
elif function == "bench-start":
    string = r'"(?:[^"\\]|\\.)*"'
    head = re.match(rf"\(bench-start {string} {string} (\d+) ", form)
    listed = re.search(r"'\((.*)\) (?:t|nil)\)$", form)[1]
    run = {"hz": int(head[1]), "start": time.time(),
           "counters": [json.loads(n) for n in re.findall(string, listed)]}
    write_counters(run)
    save(terminals, run)
    pathlib.Path(STARTED).touch()
elif function == "bench-status":
    run = load(terminals)
    shown = [frame(run)] * len(run["counters"]) if run else []
    ticks = int(time.time() * 20)
    result = {"time": time.time(), "reads": ticks, "draws": ticks,
              "graphic": True, "width": 3840, "height": 2128, "shown": shown}
elif function == "bench-echo-start":
    keys, gap = form[1:-1].split()[1:]
    save(echo, {"start": time.time(), "keys": int(keys), "gap": float(gap)})
elif function == "bench-echo-results":
    typed = load(echo)
    result = [ECHO_DELAY * 1000 for i in range(typed["keys"])
              if time.time() >= typed["start"] + typed["gap"] * (i + 1)
              + ECHO_DELAY]
else:
    sys.exit(f"el sustituto no conoce {function}")
print(json.dumps(json.dumps(result)))
"""


def marked_processes(mark):
    """Los PID vivos que heredaron la marca MARK; nunca los de otros."""
    needle = f"{MARK}={mark}".encode()
    found = []
    for entry in os.listdir("/proc"):
        if entry.isdigit():
            with contextlib.suppress(OSError):
                environ = pathlib.Path(f"/proc/{entry}/environ").read_bytes()
                if needle in environ.split(b"\0"):
                    found.append(int(entry))
    return found


class StubbedRunTest(unittest.TestCase):
    """bench.py como proceso, sin Emacs ni pantalla reales."""

    def start(self, *args, echo_delay=0.0, hangup=signal.SIG_DFL):
        directory = tempfile.TemporaryDirectory(prefix="cmbu-")
        self.addCleanup(directory.cleanup)
        scratch = pathlib.Path(directory.name)
        self.started = scratch / "midiendo"
        self.tmpdir = scratch / "t"
        self.tmpdir.mkdir()
        (scratch / "bin").mkdir()

        def script(name, body):
            path = scratch / "bin" / name
            path.write_text(f"#!{sys.executable}\n{textwrap.dedent(body)}",
                            encoding="utf-8")
            path.chmod(0o755)
            return path

        constants = (f"STARTED = {str(self.started)!r}\n"
                     f"ECHO_DELAY = {echo_delay!r}\n")
        script("weston", STUB_WESTON)
        script("emacsclient", STUB_COMMON + constants + STUB_CLIENT)
        emacs = script("emacs", STUB_COMMON + STUB_EMACS)
        tree = make_repo(scratch / "arbol", {"paquete.el": "(provide 'p)\n"})
        self.mark = uuid.uuid4().hex
        env = {**os.environ, **GIT_ENV, MARK: self.mark, "EMACS": str(emacs),
               "PATH": f"{scratch / 'bin'}:{os.environ['PATH']}",
               "TMPDIR": str(self.tmpdir), "PYTHONDONTWRITEBYTECODE": "1"}
        process = subprocess.Popen(
            [sys.executable, str(BENCH_DIR / "bench.py"), str(tree),
             str(tree), "--rounds", "1", "--max-invalid", "0", *args],
            cwd=tree, env=env, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            start_new_session=True,
            preexec_fn=lambda: signal.signal(signal.SIGHUP, hangup))
        self.addCleanup(self.close, process, self.mark)
        return process

    def close(self, process, mark):
        for pid in marked_processes(mark):
            with contextlib.suppress(ProcessLookupError):
                os.kill(pid, signal.SIGKILL)
        process.communicate(timeout=10)

    def finish(self, process):
        try:
            out, err = process.communicate(timeout=30)
        except subprocess.TimeoutExpired:
            self.fail("bench.py no termina")
        return process.returncode, out, err

    def wait_until_measuring(self, process):
        end = time.monotonic() + 20
        while not self.started.exists():
            if process.poll() is not None:
                self.fail("terminó antes de medir:\n"
                          + process.communicate()[1][-3000:])
            self.assertLess(time.monotonic(), end, "no llegó a medir")
            time.sleep(0.02)

    def test_echo_arriving_after_several_seconds_is_measured_as_slow(self):
        process = self.start("--scenario", "eco seguido", echo_delay=4.0)

        code, out, err = self.finish(process)

        self.assertEqual(0, code, err[-3000:])
        header = table(out)[0]
        row = rows_by_scenario(out)["eco seguido"]
        for tree in ("base", "nuevo"):
            self.assertEqual([4000], numbers(row[column(header, tree)]))

    def test_hangup_stops_the_measurement_and_cleans_up(self):
        process = self.start("--scenario", "quieto", "--seconds", "20")
        self.wait_until_measuring(process)

        process.send_signal(signal.SIGHUP)
        code, out, err = self.finish(process)

        self.assertEqual(129, code, err[-3000:])
        end = time.monotonic() + 5
        while marked_processes(self.mark) and time.monotonic() < end:
            time.sleep(0.05)
        self.assertEqual([], marked_processes(self.mark), "quedan procesos")
        self.assertEqual([], sorted(p.name for p in self.tmpdir.iterdir()))

    def test_hangup_already_ignored_does_not_stop_the_run(self):
        process = self.start("--scenario", "quieto", "--seconds", "1",
                             hangup=signal.SIG_IGN)
        self.wait_until_measuring(process)

        process.send_signal(signal.SIGHUP)
        code, out, err = self.finish(process)

        self.assertEqual(0, code, err[-3000:])
        self.assertEqual(["quieto"], list(rows_by_scenario(out)))


class TableTest(MainCase):
    def rows(self):
        """La tabla de tres rondas: visible sube, quieto baja."""
        rounds = []
        for new in (13, 15, 19):
            base, after = {}, {}
            for name in self.bench.SCENARIOS:
                base[name] = self.sample(10, name, reads=88, draws=77)
                after[name] = self.sample(new, name, reads=41, draws=27)
            after["quieto"] = self.sample(20 - new, "quieto",
                                          reads=41, draws=27)
            rounds.append({"base": base, "new": after})
        margins = dict.fromkeys(self.bench.SCENARIOS, 1000.0)
        return self.bench.render(self.bench.summarize(rounds, margins))

    def test_table_has_one_row_per_scenario_in_their_order(self):
        text = self.rows()
        self.assertEqual(list(self.bench.SCENARIOS),
                         list(rows_by_scenario(text)))
        self.assertEqual(len(self.bench.SCENARIOS), len(table(text)[1]))

    def test_every_row_has_the_columns_of_the_header(self):
        header, rows = table(self.rows())
        self.assertTrue(rows)
        for row in rows:
            self.assertEqual(len(header), len(row), row)

    def test_row_shows_both_values_signed_difference_spread_and_unit(self):
        text = self.rows()
        header, row = table(text)[0], rows_by_scenario(text)["visible"]
        self.assertEqual([10], numbers(row[column(header, "base")]))
        self.assertEqual([15], numbers(row[column(header, "nuevo")]))
        joined = " ".join(row[1:])
        self.assertRegex(joined, r"\+5(?![\d])")
        self.assertIn(3, numbers(joined))
        self.assertIn(9, numbers(joined))
        self.assertIn("%", joined)

    def test_improvement_is_shown_with_a_minus_sign(self):
        row = rows_by_scenario(self.rows())["quieto"]
        self.assertRegex(" ".join(row[1:]), r"-5(?![\d])")

    def test_cpu_row_shows_the_reads_and_draws_of_the_new_tree(self):
        text = self.rows()
        header, row = table(text)[0], rows_by_scenario(text)["visible"]
        self.assertEqual([41], numbers(row[column(header, "lecturas")]))
        self.assertEqual([27], numbers(row[column(header, "dibujos")]))

    def test_echo_row_has_milliseconds_and_no_reads_or_draws(self):
        text = self.rows()
        header, row = table(text)[0], rows_by_scenario(text)["eco reposo"]
        self.assertIn("ms", " ".join(row[1:]))
        self.assertEqual([], numbers(row[column(header, "lecturas")]))
        self.assertEqual([], numbers(row[column(header, "dibujos")]))


class ArgumentsTest(MainCase):
    def test_unknown_scenario_is_rejected_listing_the_valid_ones(self):
        measure = self.fake(1, 1)
        code, out, err = self.main("--scenario", "inventado", measure=measure)
        self.assertNotIn(code, (0, None))
        self.assertIn("inventado", err)
        for name in self.bench.SCENARIOS:
            self.assertIn(name, err)
        self.assertEqual([], measure.calls)

    def test_round_count_that_is_not_a_positive_integer_is_rejected(self):
        for rounds in ("0", "-2", "muchas"):
            with self.subTest(rounds=rounds):
                measure = self.fake(1, 1)
                code, out, err = self.main(f"--rounds={rounds}",
                                           measure=measure)
                self.assertNotIn(code, (0, None))
                self.assertIn("rounds", err)
                self.assertEqual([], measure.calls)

    def test_only_the_chosen_scenarios_are_shown(self):
        code, out, err = self.main(
            "--rounds", "1", "--scenario", "visible",
            "--scenario", "eco reposo", measure=self.fake(1, 1))
        self.assertEqual(0, code, err)
        self.assertEqual({"visible", "eco reposo"}, set(rows_by_scenario(out)))


class TreesTest(TempDirCase):
    def setUp(self):
        super().setUp()
        self.repo = make_repo(self.tmp / "repo", {
            "a.el": ";; a v1\n", "b.el": ";; b v1\n", "c.el": ";; c v1\n"})
        self.dest = self.tmp / "copia"

    def text(self, name):
        return (self.dest / name).read_text(encoding="utf-8")

    def state(self):
        return (git(self.repo, "status", "--porcelain"),
                git(self.repo, "rev-parse", "HEAD"),
                git(self.repo, "symbolic-ref", "HEAD"),
                git(self.repo, "worktree", "list"))

    def test_git_reference_gives_its_content_and_leaves_the_repo_alone(self):
        write_files(self.repo, {"a.el": ";; a sucio\n", "nuevo.el": ";; n\n"})
        (self.repo / "b.el").unlink()
        write_files(self.repo, {"c.el": ";; c preparado\n"})
        git(self.repo, "add", "c.el")
        before = self.state()
        self.bench.export_ref(self.repo, "HEAD", self.dest)
        self.assertEqual(";; a v1\n", self.text("a.el"))
        self.assertEqual(";; b v1\n", self.text("b.el"))
        self.assertEqual(";; c v1\n", self.text("c.el"))
        self.assertFalse((self.dest / "nuevo.el").exists())
        self.assertEqual(before, self.state())

    def test_current_tree_includes_uncommitted_and_untracked_sources(self):
        write_files(self.repo, {"a.el": ";; a sin preparar\n",
                                "b.el": ";; b preparado\n",
                                "nuevo.el": ";; sin seguimiento\n",
                                "otro.el": ";; nuevo preparado\n"})
        git(self.repo, "add", "b.el", "otro.el")
        self.bench.copy_worktree(self.repo, self.dest)
        self.assertEqual(";; a sin preparar\n", self.text("a.el"))
        self.assertEqual(";; b preparado\n", self.text("b.el"))
        self.assertEqual(";; sin seguimiento\n", self.text("nuevo.el"))
        self.assertEqual(";; nuevo preparado\n", self.text("otro.el"))

    def test_current_tree_leaves_out_deleted_sources(self):
        (self.repo / "a.el").unlink()
        git(self.repo, "rm", "-q", "b.el")
        self.bench.copy_worktree(self.repo, self.dest)
        self.assertTrue((self.dest / "c.el").exists())
        self.assertFalse((self.dest / "a.el").exists())
        self.assertFalse((self.dest / "b.el").exists())

    def test_current_tree_leaves_out_compiled_files(self):
        for name, ignore in (("sin-gitignore", None), ("ignorados", "*.elc\n")):
            with self.subTest(name):
                if ignore:
                    write_files(self.repo, {".gitignore": ignore})
                write_files(self.repo, {"a.elc": "compilado viejo"})
                dest = self.tmp / name
                self.bench.copy_worktree(self.repo, dest)
                self.assertTrue((dest / "a.el").exists())
                self.assertEqual([], list(dest.rglob("*.elc")))


class MissingRefTest(MainCase):
    def test_unknown_git_reference_is_named_and_nothing_is_measured(self):
        measure = self.fake(1, 1)
        code, out, err = self.main(measure=measure,
                                   refs=("no-existe-esta-ref", "."))
        self.assertNotIn(code, (0, None))
        self.assertIn("no-existe-esta-ref", err)
        self.assertEqual([], measure.calls)


class RepositoryTest(unittest.TestCase):
    """El Makefile y el .gitignore del repo; no necesitan bench.py."""

    def dry_run(self, *args):
        env = {k: v for k, v in os.environ.items()
               if k not in ("MAKEFLAGS", "MFLAGS", "MAKEOVERRIDES", "REF",
                            "EMACS")}
        result = subprocess.run(
            ["make", "-C", str(ROOT), "-n", *args], capture_output=True,
            text=True, timeout=30, env=env)
        self.assertEqual(0, result.returncode, result.stderr)
        return result.stdout

    def test_bench_target_compares_against_the_reference_with_that_emacs(self):
        out = self.dry_run("bench", "REF=ref-de-prueba",
                           "EMACS=/opt/emacs-de-prueba")
        self.assertIn("bench.py", out)
        self.assertIn("ref-de-prueba", out)
        self.assertIn("/opt/emacs-de-prueba", out)

    def test_bisect_target_passes_both_commits_the_emacs_and_the_options(self):
        out = self.dry_run("bench-bisect", "GOOD=ref-buena",
                           "EMACS=/opt/emacs-de-prueba",
                           "BENCH_ARGS=--rounds 2")
        self.assertRegex(
            out, r"bisect_regression\.py['\"]? +['\"]?ref-buena['\"]? "
                 r"+['\"]?HEAD\b")
        self.assertIn("/opt/emacs-de-prueba", out)
        self.assertIn("--rounds 2", out)
        out = self.dry_run("bench-bisect", "GOOD=ref-buena", "BAD=ref-mala")
        self.assertRegex(out, r"ref-buena['\"]? +['\"]?ref-mala")

    def test_bisect_target_without_the_good_commit_fails_showing_its_usage(
            self):
        env = {k: v for k, v in os.environ.items()
               if k not in ("MAKEFLAGS", "MFLAGS", "MAKEOVERRIDES", "GOOD",
                            "BAD", "BENCH_ARGS")}
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        result = subprocess.run(
            ["make", "-C", str(ROOT), "bench-bisect", "EMACS=/no/hay/emacs"],
            capture_output=True, text=True, timeout=30, env=env)
        output = result.stdout + result.stderr
        self.assertNotEqual(0, result.returncode, output)
        self.assertIn("GOOD=", output)
        self.assertRegex(output, r"(?i)\buso\b")

    def test_bench_test_target_runs_the_search_tests_and_not_the_integration(
            self):
        out = self.dry_run("bench-test")
        self.assertIn("test_bench.py", out)
        self.assertIn("test_bisect_regression", out)
        self.assertNotIn("test_bench_integration", out)

    def test_test_target_does_not_run_the_benchmarks(self):
        out = self.dry_run("test")
        self.assertNotIn("bench.py", out)
        self.assertNotRegex(out, re.compile(r"test_bench|unittest"))

    def test_python_bytecode_of_the_bench_is_ignored_by_git(self):
        result = subprocess.run(
            ["git", "-C", str(ROOT), "-c", "core.excludesFile=/dev/null",
             "check-ignore", "-q", "bench/__pycache__/x.pyc"], timeout=30)
        self.assertEqual(0, result.returncode,
                         "git no ignora bench/__pycache__")


if __name__ == "__main__":
    unittest.main()
