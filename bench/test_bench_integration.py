# Copyright (C) 2026 Hector Orellana
# SPDX-License-Identifier: GPL-3.0-or-later
"""Benchmark tests with real processes: fake program, Emacs and weston.

They need weston, a PGTK Emacs (variable EMACS) and eat and transient in
EMACSLOADPATH.  They measure CPU: do not run them while measuring something else.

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
SCENARIOS = ("visible", "4, 1 visible", "hidden 5000", "still",
             "echo idle", "echo typing")
CPU_SCENARIOS = SCENARIOS[:4]


def wait_for(condition, seconds, what):
    """The first true value of CONDITION, or fail after SECONDS."""
    end = time.monotonic() + seconds
    while True:
        value = condition()
        if value:
            return value
        if time.monotonic() > end:
            raise AssertionError(f"did not arrive within {seconds} s: {what}")
        time.sleep(0.05)


def proc_file(pid, name):
    try:
        with open(f"/proc/{pid}/{name}", "rb") as file:
            return file.read()
    except OSError:
        return b""


def marked_processes(mark):
    """{pid: argv} of the live processes that inherited the mark MARK.

    It also finds those that opened their own session, and never touches those
    of others: it does not search by name.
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
    """The processes with the mark still alive after SECONDS of grace."""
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
    """Write at PATH a Python executable with BODY."""
    path.write_text(f"#!{sys.executable}\nimport os, signal, sys, time\n{body}",
                    encoding="utf-8")
    path.chmod(0o755)
    return path


def package_tree(directory, extra="", replace=None):
    """A repo in DIRECTORY with the current sources of the package.

    REPLACE is an (old, new) pair for claude-manager-host-eat.el, and EXTRA,
    code appended to that file.
    """
    files = {p.name: p.read_text(encoding="utf-8")
             for p in ROOT.glob("*.el") if "autoloads" not in p.name}
    name = "claude-manager-host-eat.el"
    if replace:
        old, new = replace
        if files[name].count(old) != 1:
            raise AssertionError(f"not found exactly once in {name}: {old}")
        files[name] = files[name].replace(old, new)
    files[name] += extra
    return make_repo(directory, files)


class Run:
    """A run of bench.py with its own mark and TMPDIR.

    SCRATCH holds the files of the test and SCRATCH/t is the bench's TMPDIR.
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
                # Started in the background, it would inherit SIGINT ignored.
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
                f"bench.py did not finish in {seconds} s:\n{self.err[-3000:]}")

    def wait_until(self, condition, seconds, what):
        def check():
            if self.process.poll() is not None:
                raise AssertionError(
                    f"bench.py ended before {what}:\n{self.err[-3000:]}")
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
        raise AssertionError("there is no bench/bench.py")


def require_weston():
    if not shutil.which("weston"):
        raise AssertionError("weston is missing from PATH")


def require_emacs():
    """Fail, without skipping the test, if Emacs, eat or transient is missing."""
    emacs = real_emacs()
    if not emacs:
        raise AssertionError("Emacs is missing: set EMACS to a PGTK Emacs")
    result = subprocess.run(
        [emacs, "-Q", "--batch", "--eval",
         "(progn (require 'eat) (require 'transient))"],
        capture_output=True, text=True, timeout=60)
    if result.returncode:
        raise AssertionError(
            "Emacs does not load eat and transient (EMACSLOADPATH?): "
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
        # It runs before the folder is removed: cleanups go in reverse.
        self.addCleanup(run.close)
        return run

    def assertNothingLeft(self, run):
        self.assertEqual({}, survivors(run.mark), "processes remain")
        self.assertEqual([], run.leftovers(), "the temporary folder remains")


class FakeProgramTest(ScratchCase):
    def setUp(self):
        if not FAKE.exists():
            self.fail("there is no bench/fake-program")

    def start(self, hz):
        """Start the program on a pty that is its controlling terminal."""
        self.counter = self.scratch() / "counter"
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
        """Read what it writes for SECONDS; unread, it would block."""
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
                        f"{pattern} in the output {self.seen[-300:]!r}")

    def frames(self):
        return int(self.counter.read_text())

    def test_animated_program_counts_and_prints_frames_at_its_rate(self):
        self.start(20)
        self.read_until(r"\(frame [1-9]\d*\)")
        first, begin = self.frames(), time.monotonic()
        self.seen = b""
        self.read(3)
        last, elapsed = self.frames(), time.monotonic() - begin
        self.assertAlmostEqual(20, (last - first) / elapsed, delta=2)
        printed = [int(n) for n in
                   re.findall(rb"\(frame (\d+)\)", self.seen)]
        self.assertAlmostEqual(last, printed[-1], delta=2)

    def test_still_program_writes_nothing_after_its_first_drawing(self):
        self.start(0)
        self.read_until(r"\(frame 0\)")
        self.read(1)
        self.assertEqual(b"", self.read(2))
        self.assertEqual(0, self.frames())

    def test_every_typed_key_shows_up_on_the_prompt(self):
        self.start(0)
        self.read_until(r"\(frame 0\)")
        self.read(0.5)
        for keys in (1, 2, 3):
            self.seen = b""
            os.write(self.master, b"z")
            self.read_until("❯ " + "z" * keys, seconds=5)

    def test_program_ends_when_its_terminal_closes(self):
        for hz in (20, 0):
            with self.subTest(hz=hz):
                self.start(hz)
                self.read_until(r"\(frame \d+\)")
                self.read(0.5)
                self.close_terminal()
                wait_for(self.ended, 5, "the end of the program")


class PreparationTest(ScratchCase):
    """Failures before measuring: compilation and compositor."""

    def setUp(self):
        require_bench()
        require_emacs()

    def test_tree_that_does_not_compile_is_reported_without_compositor(self):
        scratch = self.scratch()
        good = package_tree(scratch / "good-tree")
        broken = package_tree(scratch / "broken-tree")
        (broken / "zz-unclosed.el").write_text("(defun zz-broken ()\n  (list 1\n")
        started = scratch / "weston-started"
        (scratch / "bin").mkdir()
        script(scratch / "bin" / "weston",
               f"open({str(started)!r}, 'w').close()\nsys.exit(1)\n")
        run = self.run_bench(
            [good, broken, "--rounds", "1"], scratch,
            env={"PATH": f"{scratch / 'bin'}:{os.environ['PATH']}"})
        self.assertNotEqual(0, run.wait(90), run.err)
        self.assertRegex(run.err, r"broken-tree|\bnew\b")
        self.assertIn("zz-unclosed.el", run.err)
        self.assertIn("End of file during parsing", run.err)
        self.assertFalse(started.exists(), "weston was started")
        self.assertNothingLeft(run)

    def test_compositor_that_fails_is_a_broken_bench_with_its_log(self):
        scratch = self.scratch()
        tree = package_tree(scratch / "tree")
        starts = scratch / "starts"
        (scratch / "bin").mkdir()
        script(scratch / "bin" / "weston",
               f"open({str(starts)!r}, 'a').write('x')\n"
               "print('fake-weston: no GL on this machine —', flush=True)\n"
               "sys.exit(7)\n")
        run = self.run_bench(
            [tree, tree, "--rounds", "1", "--max-invalid", "3"], scratch,
            env={"PATH": f"{scratch / 'bin'}:{os.environ['PATH']}"})
        self.assertNotEqual(0, run.wait(90), run.err)
        self.assertIn("broken benchmark", run.err)
        self.assertIn("fake-weston: no GL on this machine —", run.err)
        self.assertEqual("x", starts.read_text(), "weston was retried")
        self.assertNothingLeft(run)


class StubEmacsTest(ScratchCase):
    """Cleanup with a stub Emacs, hard to provoke with the real one."""

    def setUp(self):
        require_bench()

    def stub(self, batch, window):
        """A run with a fake Emacs that does BATCH or WINDOW as it is called.

        `ready' is created when it is waiting and `terminated' on receiving
        SIGTERM, if it handles it.
        """
        scratch = self.scratch()
        tree = make_repo(scratch / "tree", {"package.el": "(provide 'p)\n"})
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
        run.wait_until(self.ready.exists, 30, "starting the fake Emacs")
        run.process.send_signal(signal.SIGTERM)
        return run

    def test_emacs_that_ignores_sigterm_is_killed(self):
        run = self.start_stubborn_emacs()
        self.assertNotEqual(0, run.wait(30), run.err)
        self.assertEqual({}, survivors(run.mark), "processes remain")

    def test_interrupting_the_compilation_leaves_nothing_behind(self):
        run = self.stub(batch="wait", window="wait")
        run.wait_until(self.ready.exists, 30, "starting to compile")
        run.process.send_signal(signal.SIGTERM)
        self.assertNotEqual(0, run.wait(30), run.err)
        self.assertNothingLeft(run)

    def test_second_signal_during_the_cleanup_leaves_no_processes(self):
        run = self.start_stubborn_emacs()
        # The stub reports receiving SIGTERM: the cleanup has already begun.
        run.wait_until(self.terminated.exists, 15, "starting the cleanup")
        run.process.send_signal(signal.SIGINT)
        self.assertNotEqual(0, run.wait(30), run.err)
        self.assertEqual({}, survivors(run.mark), "processes remain")


class RealBenchCase(ScratchCase):
    def setUp(self):
        require_bench()
        require_weston()
        require_emacs()


class FullRun:
    """A single round of every scenario, shared by two tests."""

    result = None

    @classmethod
    def get(cls):
        if cls.result is None:
            with tempfile.TemporaryDirectory(prefix="cmbi-") as directory:
                scratch = pathlib.Path(directory)
                tree = package_tree(scratch / "tree")
                run = Run(scratch, [tree, tree, "--rounds", "1",
                                    "--seconds", "2", "--max-invalid", "1"],
                          # Displays that do not exist: not the user's one.
                          env={"WAYLAND_DISPLAY": "cmb-none",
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
                for word in ("base", "new", "reads", "draws"):
                    self.assertGreaterEqual(value(name, word), 0)
        for name in SCENARIOS[4:]:
            with self.subTest(name):
                self.assertIn("ms", " ".join(rows[name][1:]))
                self.assertGreater(value(name, "base"), 0)
                self.assertGreater(value(name, "new"), 0)
        self.assertGreater(value("visible", "new"), 0)
        self.assertGreater(value("visible", "reads"), 0)
        self.assertGreater(value("visible", "draws"), 0)
        self.assertLess(value("still", "reads"), 1)

    def test_finished_run_leaves_no_processes_or_temporary_files(self):
        result = FullRun.get()
        self.assertEqual(0, result["code"], result["err"])
        self.assertEqual({}, result["processes"], "processes remain")
        self.assertEqual([], result["leftovers"], "the temporary folder remains")


class TreeLoadingTest(RealBenchCase):
    def test_each_emacs_loads_the_package_of_its_own_tree(self):
        scratch = self.scratch()
        loads = scratch / "loads"

        def note(tree):
            return ('\n(unless noninteractive\n'
                    f'  (write-region "{tree}\\n" nil "{loads}" t \'silent))\n')

        grouped = package_tree(scratch / "grouping", extra=note("grouping"))
        ungrouped = package_tree(
            scratch / "no-grouping", extra=note("no-grouping"),
            replace=("claude-manager-idle-output-interval 0.2",
                     "claude-manager-idle-output-interval nil"))
        draws = []
        # The table gives the draws of the new tree: measured in both orders.
        for base, new in ((grouped, ungrouped), (ungrouped, grouped)):
            loads.write_text("")
            run = self.run_bench(
                [base, new, "--rounds", "1", "--seconds", "2",
                 "--scenario", "visible", "--max-invalid", "1"])
            self.assertEqual(0, run.wait(150), run.err[-3000:])
            self.assertEqual({"grouping", "no-grouping"},
                             set(loads.read_text().split()))
            header = table(run.out)[0]
            rows = rows_by_scenario(run.out)
            self.assertEqual(["visible"], list(rows))
            draws.append(numbers(rows["visible"][column(header, "draws")])[0])
        without_grouping, with_grouping = draws
        self.assertGreater(without_grouping, 2 * with_grouping, draws)


class HiddenScenarioTest(RealBenchCase):
    def test_hidden_terminal_is_in_no_window_and_keeps_its_history(self):
        scratch = self.scratch()
        samples = scratch / "samples"
        # The probe travels in the tree: it notes the state of each terminal.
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
                               "(frame \\\\([0-9]+\\\\))" nil t)
                              (string-to-number (match-string 1))
                            -1)))
               (goto-char (point-min))
               (write-region
                (format "%d %d %d\\n" frame
                        (if (get-buffer-window buffer t) 1 0)
                        (if (search-forward "line 00000" nil t) 1 0))
                nil "{samples}" t 'silent)))))))))
"""
        tree = package_tree(scratch / "tree", extra=probe)
        run = self.run_bench(
            [tree, tree, "--rounds", "1", "--seconds", "3",
             "--scenario", "hidden 5000", "--max-invalid", "1"])
        self.assertEqual(0, run.wait(180), run.err[-3000:])
        self.assertTrue(samples.exists(), "the probe saw no terminal")
        seen = [tuple(map(int, line.split()))
                for line in samples.read_text().splitlines()]
        # Already animated: the history is written before the first frame.
        animating = [(window, history) for frame, window, history in seen
                     if frame >= 20]
        self.assertGreaterEqual(len(animating), 5, seen[-20:])
        self.assertEqual({(0, 1)}, set(animating), "(in a window, history)")


class InterruptionTest(RealBenchCase):
    def start_measuring(self):
        """A long run whose terminal is already animating."""
        scratch = self.scratch()
        tree = package_tree(scratch / "tree")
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

        fake = run.wait_until(animating, 90, "a frame counter")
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
        # Emacs is the ancestor of the program that bench.py started.
        while parent_of(pid) != run.process.pid:
            pid = parent_of(pid)
            self.assertGreater(pid, 1, "the program does not descend from bench.py")
        self.assertIn(pid, marked_processes(run.mark))
        os.kill(pid, signal.SIGKILL)
        self.assertNotEqual(0, run.wait(90), run.err[-3000:])
        self.assertIn("broken benchmark", run.err)
        self.assertEqual(([], []), table(run.out))
        self.assertNothingLeft(run)


if __name__ == "__main__":
    unittest.main()
