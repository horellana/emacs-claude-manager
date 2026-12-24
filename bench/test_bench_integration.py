"""Tests del banco con procesos reales: programa falso, Emacs y weston.

Necesitan weston, un Emacs PGTK (variable EMACS) y eat y transient en
EMACSLOADPATH.  Miden CPU: no lanzarlos mientras se mide otra cosa.

    python3 -m unittest discover -s bench -p test_bench_integration.py
"""
import contextlib
import fcntl
import os
import pathlib
import pty
import re
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import textwrap
import time
import unittest
import uuid

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from bench_testlib import (BENCH_DIR, ROOT, column, make_repo, numbers,
                           rows_by_scenario, table)

BENCH = BENCH_DIR / "bench.py"
FAKE = BENCH_DIR / "fake-program"
MARK = "CMB_TEST_MARK"
SCENARIOS = ("visible", "4, 1 visible", "oculta 5000", "quieto",
             "eco reposo", "eco seguido")
CPU_SCENARIOS = SCENARIOS[:4]


def wait_for(condition, seconds, what):
    """El primer valor cierto de CONDITION, o falla al cabo de SECONDS."""
    end = time.monotonic() + seconds
    while True:
        value = condition()
        if value:
            return value
        if time.monotonic() > end:
            raise AssertionError(f"no llegó en {seconds} s: {what}")
        time.sleep(0.05)


def proc_file(pid, name):
    try:
        with open(f"/proc/{pid}/{name}", "rb") as file:
            return file.read()
    except OSError:
        return b""


def marked_processes(mark):
    """{pid: argv} de los procesos vivos que heredaron la marca MARK.

    Encuentra también los que abrieron su propia sesión, y nunca toca los de
    otros: no busca por nombre.
    """
    needle = f"{MARK}={mark}".encode()
    found = {}
    for entry in os.listdir("/proc"):
        if entry.isdigit() and needle in proc_file(entry, "environ").split(b"\0"):
            found[int(entry)] = [
                a.decode(errors="replace")
                for a in proc_file(entry, "cmdline").split(b"\0") if a]
    return found


def survivors(mark, seconds=5):
    """Los procesos con la marca que siguen vivos tras SECONDS de gracia."""
    end = time.monotonic() + seconds
    while True:
        found = marked_processes(mark)
        if not found or time.monotonic() > end:
            return found
        time.sleep(0.1)


def kill_marked(mark):
    for pid in marked_processes(mark):
        with contextlib.suppress(ProcessLookupError):
            os.kill(pid, signal.SIGKILL)


def parent_of(pid):
    stat = proc_file(pid, "stat").decode(errors="replace")
    return int(stat.rsplit(")", 1)[1].split()[1]) if stat else 0


def script(path, body):
    """Escribe en PATH un ejecutable de Python con BODY."""
    path.write_text(f"#!{sys.executable}\nimport os, signal, sys, time\n{body}",
                    encoding="utf-8")
    path.chmod(0o755)
    return path


def package_tree(directory, extra="", replace=None):
    """Un repo en DIRECTORY con los fuentes actuales del paquete.

    REPLACE es un par (viejo, nuevo) para claude-manager-host-eat.el, y EXTRA,
    código que se añade a ese archivo.
    """
    files = {p.name: p.read_text(encoding="utf-8")
             for p in ROOT.glob("*.el") if "autoloads" not in p.name}
    name = "claude-manager-host-eat.el"
    if replace:
        old, new = replace
        if files[name].count(old) != 1:
            raise AssertionError(f"no está una sola vez en {name}: {old}")
        files[name] = files[name].replace(old, new)
    files[name] += extra
    return make_repo(directory, files)


class Run:
    """Una ejecución de bench.py con su marca y su TMPDIR propios.

    SCRATCH guarda lo del test y SCRATCH/t es el TMPDIR del banco.
    """

    def __init__(self, scratch, args, env=None):
        self.mark = uuid.uuid4().hex
        self.tmp = scratch / "t"
        self.tmp.mkdir()
        self.out_file, self.err_file = scratch / "out", scratch / "err"
        environment = {**os.environ, "TMPDIR": str(self.tmp),
                       "PYTHONDONTWRITEBYTECODE": "1", MARK: self.mark,
                       **(env or {})}
        with open(self.out_file, "w") as out, open(self.err_file, "w") as err:
            self.process = subprocess.Popen(
                [sys.executable, str(BENCH), *map(str, args)], cwd=ROOT,
                env=environment, stdin=subprocess.DEVNULL, stdout=out,
                stderr=err, start_new_session=True,
                # Lanzado en segundo plano, heredaría SIGINT ignorado.
                preexec_fn=lambda: signal.signal(signal.SIGINT,
                                                 signal.SIG_DFL))

    @property
    def out(self):
        return self.out_file.read_text(errors="replace")

    @property
    def err(self):
        return self.err_file.read_text(errors="replace")

    def wait(self, seconds):
        try:
            return self.process.wait(seconds)
        except subprocess.TimeoutExpired:
            raise AssertionError(
                f"bench.py no terminó en {seconds} s:\n{self.err[-3000:]}")

    def wait_until(self, condition, seconds, what):
        def check():
            if self.process.poll() is not None:
                raise AssertionError(
                    f"bench.py terminó antes de {what}:\n{self.err[-3000:]}")
            return condition()
        return wait_for(check, seconds, what)

    def leftovers(self):
        return sorted(p.name for p in self.tmp.iterdir())

    def close(self):
        if self.process.poll() is None:
            self.process.kill()
            self.process.wait()
        kill_marked(self.mark)


def real_emacs():
    return shutil.which(os.environ.get("EMACS", "emacs"))


def require_bench():
    if not BENCH.exists():
        raise AssertionError("no existe bench/bench.py")


def require_weston():
    if not shutil.which("weston"):
        raise AssertionError("falta weston en el PATH")


def require_emacs():
    """Falla, sin saltar el test, si falta Emacs, eat o transient."""
    emacs = real_emacs()
    if not emacs:
        raise AssertionError("falta Emacs: define EMACS con un Emacs PGTK")
    result = subprocess.run(
        [emacs, "-Q", "--batch", "--eval",
         "(progn (require 'eat) (require 'transient))"],
        capture_output=True, text=True, timeout=60)
    if result.returncode:
        raise AssertionError(
            "Emacs no carga eat y transient (¿EMACSLOADPATH?): "
            + result.stderr.strip())


class ScratchCase(unittest.TestCase):
    def scratch(self, name="s"):
        directory = tempfile.TemporaryDirectory(prefix="cmbi-")
        self.addCleanup(directory.cleanup)
        path = pathlib.Path(directory.name) / name
        path.mkdir()
        return path

    def run_bench(self, args, scratch=None, env=None):
        run = Run(scratch or self.scratch(), args, env)
        # Se ejecuta antes de borrar la carpeta: las limpiezas van al revés.
        self.addCleanup(run.close)
        return run

    def assertNothingLeft(self, run):
        self.assertEqual({}, survivors(run.mark), "quedan procesos")
        self.assertEqual([], run.leftovers(), "queda la carpeta temporal")


class FakeProgramTest(ScratchCase):
    def setUp(self):
        if not FAKE.exists():
            self.fail("no existe bench/fake-program")

    def start(self, hz):
        """Arranca el programa en un pty que es su terminal de control."""
        self.counter = self.scratch() / "contador"
        self.seen = b""
        pid, master = pty.fork()
        if pid == 0:
            try:
                fcntl.ioctl(0, termios.TIOCSWINSZ,
                            struct.pack("HHHH", 40, 120, 0, 0))
                os.execv(str(FAKE), [str(FAKE), str(hz), "0",
                                     str(self.counter)])
            finally:
                os._exit(127)
        self.pid, self.master, self.status = pid, master, None
        self.addCleanup(self.stop)

    def close_terminal(self):
        if self.master is not None:
            os.close(self.master)
            self.master = None

    def ended(self):
        if self.status is None:
            pid, status = os.waitpid(self.pid, os.WNOHANG)
            if pid:
                self.status = status
        return self.status is not None

    def stop(self):
        self.close_terminal()
        if not self.ended():
            os.kill(self.pid, signal.SIGKILL)
            os.waitpid(self.pid, 0)

    def read(self, seconds):
        """Lee lo que escriba durante SECONDS; sin leer, se bloquearía."""
        data, end = b"", time.monotonic() + seconds
        while (left := end - time.monotonic()) > 0:
            if select.select([self.master], [], [], left)[0]:
                try:
                    chunk = os.read(self.master, 65536)
                except OSError:
                    break
                if not chunk:
                    break
                data += chunk
        self.seen += data
        return data

    def read_until(self, pattern, seconds=15):
        def found():
            self.read(0.1)
            return re.search(pattern.encode(), self.seen)
        return wait_for(found, seconds,
                        f"{pattern} en la salida {self.seen[-300:]!r}")

    def frames(self):
        return int(self.counter.read_text())

    def test_animated_program_counts_and_prints_frames_at_its_rate(self):
        self.start(20)
        self.read_until(r"\(fotograma [1-9]\d*\)")
        first, begin = self.frames(), time.monotonic()
        self.seen = b""
        self.read(3)
        last, elapsed = self.frames(), time.monotonic() - begin
        self.assertAlmostEqual(20, (last - first) / elapsed, delta=2)
        printed = [int(n) for n in
                   re.findall(rb"\(fotograma (\d+)\)", self.seen)]
        self.assertAlmostEqual(last, printed[-1], delta=2)

    def test_still_program_writes_nothing_after_its_first_drawing(self):
        self.start(0)
        self.read_until(r"\(fotograma 0\)")
        self.read(1)
        self.assertEqual(b"", self.read(2))
        self.assertEqual(0, self.frames())

    def test_every_typed_key_shows_up_on_the_prompt(self):
        self.start(0)
        self.read_until(r"\(fotograma 0\)")
        self.read(0.5)
        for keys in (1, 2, 3):
            self.seen = b""
            os.write(self.master, b"z")
            self.read_until("❯ " + "z" * keys, seconds=5)

    def test_program_ends_when_its_terminal_closes(self):
        for hz in (20, 0):
            with self.subTest(hz=hz):
                self.start(hz)
                self.read_until(r"\(fotograma \d+\)")
                self.read(0.5)
                self.close_terminal()
                wait_for(self.ended, 5, "el fin del programa")


class PreparationTest(ScratchCase):
    """Fallos antes de medir: compilación y compositor."""

    def setUp(self):
        require_bench()
        require_emacs()

    def test_tree_that_does_not_compile_is_reported_without_compositor(self):
        scratch = self.scratch()
        good = package_tree(scratch / "arbol-bueno")
        broken = package_tree(scratch / "arbol-roto")
        (broken / "zz-sin-cerrar.el").write_text("(defun zz-rota ()\n  (list 1\n")
        started = scratch / "weston-arrancado"
        (scratch / "bin").mkdir()
        script(scratch / "bin" / "weston",
               f"open({str(started)!r}, 'w').close()\nsys.exit(1)\n")
        run = self.run_bench(
            [good, broken, "--rounds", "1"], scratch,
            env={"PATH": f"{scratch / 'bin'}:{os.environ['PATH']}"})
        self.assertNotEqual(0, run.wait(90), run.err)
        self.assertRegex(run.err, r"arbol-roto|\b(new|nuevo)\b")
        self.assertIn("zz-sin-cerrar.el", run.err)
        self.assertIn("End of file during parsing", run.err)
        self.assertFalse(started.exists(), "arrancó weston")
        self.assertNothingLeft(run)

    def test_compositor_that_fails_is_a_broken_bench_with_its_log(self):
        scratch = self.scratch()
        tree = package_tree(scratch / "arbol")
        starts = scratch / "arranques"
        (scratch / "bin").mkdir()
        script(scratch / "bin" / "weston",
               f"open({str(starts)!r}, 'a').write('x')\n"
               "print('weston-falso: sin GL en esta máquina', flush=True)\n"
               "sys.exit(7)\n")
        run = self.run_bench(
            [tree, tree, "--rounds", "1", "--max-invalid", "3"], scratch,
            env={"PATH": f"{scratch / 'bin'}:{os.environ['PATH']}"})
        self.assertNotEqual(0, run.wait(90), run.err)
        self.assertIn("banco roto", run.err)
        self.assertIn("weston-falso: sin GL en esta máquina", run.err)
        self.assertEqual("x", starts.read_text(), "weston se reintentó")
        self.assertNothingLeft(run)


class StubEmacsTest(ScratchCase):
    """Limpieza con un Emacs sustituto, difícil de provocar con el real."""

    def setUp(self):
        require_bench()

    def stub(self, batch, window):
        """Un run con un Emacs falso que hace BATCH o WINDOW según se le llame.

        `ready' se crea cuando está esperando y `terminated' al recibir
        SIGTERM, si lo atiende.
        """
        scratch = self.scratch()
        tree = make_repo(scratch / "arbol", {"paquete.el": "(provide 'p)\n"})
        self.ready = scratch / "ready"
        self.terminated = scratch / "terminated"
        (scratch / "bin").mkdir()
        ready = f"open({str(self.ready)!r}, 'w').close()\n"
        ignore = ("signal.signal(signal.SIGTERM, lambda *a: "
                  f"open({str(self.terminated)!r}, 'w').close())\n")
        wait = ready + "while True:\n    time.sleep(1)\n"
        bodies = {"exit": "sys.exit(0)\n", "wait": wait,
                  "stubborn": ignore + wait}
        emacs = script(
            scratch / "bin" / "emacs",
            "if '--version' in sys.argv:\n"
            "    print('GNU Emacs 31.1')\n"
            "    sys.exit(0)\n"
            "if '--batch' in sys.argv or '-batch' in sys.argv:\n"
            + textwrap.indent(bodies[batch], "    ")
            + "else:\n"
            + textwrap.indent(bodies[window], "    "))
        script(scratch / "bin" / "emacsclient", "sys.exit(1)\n")
        return self.run_bench(
            [tree, tree, "--rounds", "1", "--max-invalid", "0"], scratch,
            env={"EMACS": str(emacs)})

    def start_stubborn_emacs(self):
        require_weston()
        run = self.stub(batch="exit", window="stubborn")
        run.wait_until(self.ready.exists, 30, "arrancar el Emacs falso")
        run.process.send_signal(signal.SIGTERM)
        return run

    def test_emacs_that_ignores_sigterm_is_killed(self):
        run = self.start_stubborn_emacs()
        self.assertNotEqual(0, run.wait(30), run.err)
        self.assertEqual({}, survivors(run.mark), "quedan procesos")

    def test_interrupting_the_compilation_leaves_nothing_behind(self):
        run = self.stub(batch="wait", window="wait")
        run.wait_until(self.ready.exists, 30, "empezar a compilar")
        run.process.send_signal(signal.SIGTERM)
        self.assertNotEqual(0, run.wait(30), run.err)
        self.assertNothingLeft(run)

    def test_second_signal_during_the_cleanup_leaves_no_processes(self):
        run = self.start_stubborn_emacs()
        # El sustituto avisa al recibir SIGTERM: la limpieza ya empezó.
        run.wait_until(self.terminated.exists, 15, "empezar la limpieza")
        run.process.send_signal(signal.SIGINT)
        self.assertNotEqual(0, run.wait(30), run.err)
        self.assertEqual({}, survivors(run.mark), "quedan procesos")


class RealBenchCase(ScratchCase):
    def setUp(self):
        require_bench()
        require_weston()
        require_emacs()


class FullRun:
    """Una sola ronda de todos los escenarios, compartida por dos tests."""

    result = None

    @classmethod
    def get(cls):
        if cls.result is None:
            with tempfile.TemporaryDirectory(prefix="cmbi-") as directory:
                scratch = pathlib.Path(directory)
                tree = package_tree(scratch / "arbol")
                run = Run(scratch, [tree, tree, "--rounds", "1",
                                    "--seconds", "2", "--max-invalid", "1"],
                          # Pantallas que no existen: no usa la del usuario.
                          env={"WAYLAND_DISPLAY": "cmb-no-existe",
                               "DISPLAY": ":987"})
                try:
                    code = run.wait(240)
                    cls.result = {"code": code, "out": run.out,
                                  "err": run.err[-3000:],
                                  "processes": survivors(run.mark),
                                  "leftovers": run.leftovers()}
                except AssertionError as error:
                    cls.result = {"code": None, "out": "", "err": str(error),
                                  "processes": {}, "leftovers": []}
                finally:
                    run.close()
        return cls.result


class ScenariosTest(RealBenchCase):
    def test_every_scenario_is_measured_without_the_users_display(self):
        result = FullRun.get()
        self.assertEqual(0, result["code"], result["err"])
        header = table(result["out"])[0]
        rows = rows_by_scenario(result["out"])
        self.assertEqual(set(SCENARIOS), set(rows), result["out"])

        def value(name, word):
            found = numbers(rows[name][column(header, word)])
            self.assertEqual(1, len(found), f"{name}, {word}: {rows[name]}")
            return found[0]

        for name in CPU_SCENARIOS:
            with self.subTest(name):
                self.assertIn("%", " ".join(rows[name][1:]))
                for word in ("base", "nuevo", "lecturas", "dibujos"):
                    self.assertGreaterEqual(value(name, word), 0)
        for name in SCENARIOS[4:]:
            with self.subTest(name):
                self.assertIn("ms", " ".join(rows[name][1:]))
                self.assertGreater(value(name, "base"), 0)
                self.assertGreater(value(name, "nuevo"), 0)
        self.assertGreater(value("visible", "nuevo"), 0)
        self.assertGreater(value("visible", "lecturas"), 0)
        self.assertGreater(value("visible", "dibujos"), 0)
        self.assertLess(value("quieto", "lecturas"), 1)

    def test_finished_run_leaves_no_processes_or_temporary_files(self):
        result = FullRun.get()
        self.assertEqual(0, result["code"], result["err"])
        self.assertEqual({}, result["processes"], "quedan procesos")
        self.assertEqual([], result["leftovers"], "queda la carpeta temporal")


class TreeLoadingTest(RealBenchCase):
    def test_each_emacs_loads_the_package_of_its_own_tree(self):
        scratch = self.scratch()
        loads = scratch / "cargas"

        def note(tree):
            return ('\n(unless noninteractive\n'
                    f'  (write-region "{tree}\\n" nil "{loads}" t \'silent))\n')

        grouped = package_tree(scratch / "agrupa", extra=note("agrupa"))
        ungrouped = package_tree(
            scratch / "sin-agrupar", extra=note("sin-agrupar"),
            replace=("claude-manager-idle-output-interval 0.2",
                     "claude-manager-idle-output-interval nil"))
        draws = []
        # La tabla da los dibujos del árbol nuevo: se mide en los dos órdenes.
        for base, new in ((grouped, ungrouped), (ungrouped, grouped)):
            loads.write_text("")
            run = self.run_bench(
                [base, new, "--rounds", "1", "--seconds", "2",
                 "--scenario", "visible", "--max-invalid", "1"])
            self.assertEqual(0, run.wait(150), run.err[-3000:])
            self.assertEqual({"agrupa", "sin-agrupar"},
                             set(loads.read_text().split()))
            header = table(run.out)[0]
            rows = rows_by_scenario(run.out)
            self.assertEqual(["visible"], list(rows))
            draws.append(numbers(rows["visible"][column(header, "dibujos")])[0])
        without_grouping, with_grouping = draws
        self.assertGreater(without_grouping, 2 * with_grouping, draws)


class HiddenScenarioTest(RealBenchCase):
    def test_hidden_terminal_is_in_no_window_and_keeps_its_history(self):
        scratch = self.scratch()
        samples = scratch / "muestras"
        # La sonda viaja en el árbol: anota el estado de cada terminal.
        probe = f"""
(unless noninteractive
  (run-with-timer
   0.3 0.3
   (lambda ()
     (dolist (buffer (buffer-list))
       (with-current-buffer buffer
         (when (derived-mode-p 'eat-mode)
           (save-excursion
             (goto-char (point-max))
             (let ((frame (if (re-search-backward
                               "(fotograma \\\\([0-9]+\\\\))" nil t)
                              (string-to-number (match-string 1))
                            -1)))
               (goto-char (point-min))
               (write-region
                (format "%d %d %d\\n" frame
                        (if (get-buffer-window buffer t) 1 0)
                        (if (search-forward "línea 00000" nil t) 1 0))
                nil "{samples}" t 'silent)))))))))
"""
        tree = package_tree(scratch / "arbol", extra=probe)
        run = self.run_bench(
            [tree, tree, "--rounds", "1", "--seconds", "3",
             "--scenario", "oculta 5000", "--max-invalid", "1"])
        self.assertEqual(0, run.wait(180), run.err[-3000:])
        self.assertTrue(samples.exists(), "la sonda no vio ninguna terminal")
        seen = [tuple(map(int, line.split()))
                for line in samples.read_text().splitlines()]
        # Ya animada: el historial se escribe antes del primer fotograma.
        animating = [(window, history) for frame, window, history in seen
                     if frame >= 20]
        self.assertGreaterEqual(len(animating), 5, seen[-20:])
        self.assertEqual({(0, 1)}, set(animating), "(en ventana, historial)")


class InterruptionTest(RealBenchCase):
    def start_measuring(self):
        """Un run largo que ya tiene la terminal animándose."""
        scratch = self.scratch()
        tree = package_tree(scratch / "arbol")
        run = self.run_bench(
            [tree, tree, "--rounds", "1", "--seconds", "15",
             "--scenario", "visible", "--max-invalid", "0"], scratch)

        def animating():
            for pid, argv in marked_processes(run.mark).items():
                if any(a.endswith("fake-program") for a in argv):
                    with contextlib.suppress(OSError, ValueError):
                        if int(pathlib.Path(argv[-1]).read_text()) > 20:
                            return pid
            return None

        fake = run.wait_until(animating, 90, "un contador de fotogramas")
        return run, fake

    def interrupt(self, signum):
        run, _ = self.start_measuring()
        run.process.send_signal(signum)
        self.assertNotEqual(0, run.wait(30), run.err[-3000:])
        self.assertEqual(([], []), table(run.out))
        self.assertNothingLeft(run)

    def test_sigint_while_measuring_leaves_nothing_behind(self):
        self.interrupt(signal.SIGINT)

    def test_sigterm_while_measuring_leaves_nothing_behind(self):
        self.interrupt(signal.SIGTERM)

    def test_emacs_dying_while_measuring_is_reported_and_cleaned_up(self):
        run, pid = self.start_measuring()
        # El Emacs es el antepasado del programa que bench.py lanzó.
        while parent_of(pid) != run.process.pid:
            pid = parent_of(pid)
            self.assertGreater(pid, 1, "el programa no desciende de bench.py")
        self.assertIn(pid, marked_processes(run.mark))
        os.kill(pid, signal.SIGKILL)
        self.assertNotEqual(0, run.wait(90), run.err[-3000:])
        self.assertIn("banco roto", run.err)
        self.assertEqual(([], []), table(run.out))
        self.assertNothingLeft(run)


if __name__ == "__main__":
    unittest.main()
