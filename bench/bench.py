#!/usr/bin/env python3
# Copyright (C) 2026 Hector Orellana
# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare the cost of two trees of the package.

Usage: bench.py BASE NEW [--rounds N] [--max-invalid N] [--scenario NAME]...
                         [--seconds S] [--fail-on-regression] [--json FILE]

BASE and NEW are a folder of a git repo (its current state, including what is
not in a commit) or a reference of the repo of the current folder.  Each round
measures both, alternating which goes first, each in its own Emacs (variable
EMACS) and its own headless `weston' compositor.  The table goes to standard
output and everything else to standard error.  A case that got worse is marked
in the table and only changes the exit code with --fail-on-regression; a broken
benchmark always changes it.  Exits with 1 if the benchmark is broken and with 4
if --max-invalid is used up, all the invalid rounds failed in the new tree and
the base measures fine again: the new version cannot be measured, possible
regression.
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
# The exit code of --fail-on-regression; a broken benchmark is 1.
REGRESSION = 3
# That of a new version that cannot be measured.
UNMEASURABLE = 4
# Seconds after the last key in which an echo still arrives, even if slow.
ECHO_WAIT = 5.0
# The name of each tree in the table and in the messages.
TREES = {"base": "base", "new": "new"}


class InvalidRound(Exception):
    """The measurement is not valid: the round is repeated."""


class BenchBroken(Exception):
    """The benchmark cannot measure."""


class Unmeasurable(BenchBroken):
    """Only the new tree has failed: it may have a regression."""


class Interrupted(BaseException):
    """A signal arrived.  Not an `Exception', so that nothing holds it back."""


@dataclasses.dataclass(frozen=True)
class Scenario:
    unit: str  # "%" of one core, or "ms" of the echo of a key
    margin: float  # from this difference on, the table marks it as worse
    terminals: int = 1
    hz: int = 20  # frames per second of each terminal
    visible: bool = True
    history: int = 0  # lines off the screen
    keys: int = 0  # keys whose echo is measured
    gap: float = 0.0  # seconds between two keys


# Each margin exceeds the largest difference that a single round gave in CI
# between two equal versions (2026-12-23: 0.91 points and 0.50 ms).  A session
# stops being idle for 1 s after a key.
SCENARIOS = {
    "visible": Scenario("%", 1.0),
    "4, 1 visible": Scenario("%", 1.0, terminals=4),
    "hidden 5000": Scenario("%", 1.0, visible=False, history=5000),
    "still": Scenario("%", 0.5, hz=0),
    "echo idle": Scenario("ms", 1.0, keys=6, gap=1.25),
    "echo typing": Scenario("ms", 1.0, keys=25, gap=0.09),
}


# Validity of a measurement

def check_frames(hz, before, after, seconds):
    """Each fake program wrote at HZ, according to its counters."""
    for first, last in zip(before, after):
        rate = (last - first) / seconds
        if abs(rate - hz) > 0.1 * hz:
            raise InvalidRound(
                f"the fake program wrote {rate:.1f} frames per second "
                f"instead of {hz}")


def check_shown(hz, written, shown):
    """Each terminal shows a frame written at most one second ago."""
    for last, seen in zip(written, shown):
        if seen < 0 or last - seen > hz:
            raise InvalidRound(
                f"the terminal shows frame {seen} and {last} have been "
                f"written")


def check_window(graphic, size, expected):
    if not graphic:
        raise InvalidRound("Emacs has no graphical window")
    if tuple(size) != tuple(expected):
        raise InvalidRound(f"the window is {size}, not {expected}")


def check_echoes(sent, received):
    if received != sent:
        raise InvalidRound(f"{received} echoes arrived for {sent} keys")


# Rounds and table

def run_rounds(measure, rounds, max_invalid):
    """ROUNDS valid rounds, as dicts with what MEASURE gave for each tree.

    An invalid measurement repeats its whole round.  More than MAX_INVALID over
    the whole run are a broken benchmark.  If all of them were of the new tree,
    the base is measured once more: if that goes well, `Unmeasurable' is raised.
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
            message = (f"invalid rounds: {invalid} (limit: {max_invalid}); "
                       f"the last one in the {TREES[tree]} tree: {error}")
            if invalid > max_invalid:
                if in_base:
                    raise BenchBroken(message) from error
                # The benchmark may have broken after measuring the base.
                try:
                    measure("base")
                except InvalidRound as again:
                    raise BenchBroken(
                        f"{message}\nThe base also failed when measured "
                        f"again: {again}") from again
                raise Unmeasurable(message) from error
            log(message)
            continue
        result.append(samples)
        log(f"round {len(result)}/{rounds} measured")
    return result


@dataclasses.dataclass(frozen=True)
class Row:
    scenario: str
    base: float
    new: float
    diff: float  # median of the differences of each round
    low: float
    high: float
    reads: float  # per second in the new tree; None for the echo
    draws: float
    worse: bool


def summarize(rounds, margins):
    """One row for each measured scenario that has a margin in MARGINS."""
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
    """ROWS as a Markdown table."""
    def rate(value):
        return "—" if value is None else f"{value:.1f}"

    header = ["scenario", "base", "new", "difference", "min", "max",
              "unit", "reads/s", "draws/s", "result"]
    table = [header, ["---"] * len(header)]
    table += [
        [row.scenario, f"{row.base:.1f}", f"{row.new:.1f}",
         f"{row.diff:+.1f}", f"{row.low:+.1f}", f"{row.high:+.1f}",
         SCENARIOS[row.scenario].unit, rate(row.reads), rate(row.draws),
         "worse" if row.worse else ""]
        for row in rows]
    return "\n".join(f"| {' | '.join(cells)} |" for cells in table)


def write_result(path, rows):
    """Write ROWS to PATH as JSON, with the unit and the margin of each one."""
    result = [{**dataclasses.asdict(row),
               "unit": SCENARIOS[row.scenario].unit,
               "margin": SCENARIOS[row.scenario].margin} for row in rows]
    pathlib.Path(path).write_text(json.dumps({"rows": result}) + "\n",
                                  encoding="utf-8")


def log(message):
    print(message, file=sys.stderr, flush=True)


# The two trees

def git(repo, *args):
    """The output, in bytes, of `git ARGS' in REPO."""
    result = subprocess.run(["git", "-C", str(repo), *args],
                            capture_output=True, timeout=60)
    if result.returncode:
        raise BenchBroken(f"git {' '.join(args)} in {repo}: "
                          f"{result.stderr.decode(errors='replace').strip()}")
    return result.stdout


def export_ref(repo, ref, dest):
    """Copy into DEST the files of reference REF of REPO."""
    try:
        commit = git(repo, "rev-parse", "--verify", "--end-of-options",
                     f"{ref}^{{commit}}").decode().strip()
    except BenchBroken as error:
        raise BenchBroken(f"the reference {ref} does not exist: "
                          f"{error}") from error
    archive = git(repo, "archive", "--format=tar", commit)
    with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
        tar.extractall(dest, filter="data")


def copy_worktree(repo, dest):
    """Copy into DEST the sources of REPO as they are, without compiled files."""
    names = git(repo, "ls-files", "-z", "--cached", "--others",
                "--exclude-standard")
    dest = pathlib.Path(dest)
    dest.mkdir(parents=True, exist_ok=True)
    for name in map(os.fsdecode, filter(None, names.split(b"\0"))):
        source = pathlib.Path(repo, name)
        # A deleted file is still in the index.
        if source.is_file() and source.suffix != ".elc":
            (dest / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(source, dest / name)


# Processes

def stop(process):
    """End the group of PROCESS: SIGTERM and, if that is not enough, SIGKILL."""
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
    """A process in its own group, with its output in the file OUTPUT."""
    with open(output, "wb") as file:
        process = subprocess.Popen(
            args, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=file,
            stderr=subprocess.STDOUT, start_new_session=True)
    try:
        yield process
    finally:
        stop(process)


def read_log(path, lines=None):
    """The text of PATH, or only its last LINES lines."""
    text = pathlib.Path(path).read_text(errors="replace")
    return "\n".join(text.splitlines()[-lines:]) if lines else text.strip()


def compile_tree(emacs, tree, output):
    """Compile the sources of the package in TREE; warnings do not fail."""
    sources = sorted(p.name for p in tree.glob("*.el")
                     if not p.name.endswith("-autoloads.el"))
    command = [emacs, "-Q", "--batch", "-L", ".", "-f", "batch-byte-compile",
               *sources]
    with running(command, output, os.environ, cwd=tree) as process:
        try:
            code = process.wait(600)
        except subprocess.TimeoutExpired:
            raise BenchBroken("the compilation does not finish") from None
    if code:
        raise BenchBroken(read_log(output))


@contextlib.contextmanager
def compositor(directory):
    """A headless `weston' in DIRECTORY; gives the environment of its clients."""
    runtime = directory / "run"
    runtime.mkdir(mode=0o700)
    # Nothing leads to the screen or the compositor of the user.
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
                raise BenchBroken(f"weston exited with code "
                                  f"{weston.returncode}:\n"
                                  f"{read_log(output, 20)}")
            return next((p.name for p in runtime.glob("wayland-*")
                         if p.suffix != ".lock"), None)

        name = wait_until(socket, 15, "the weston socket", BenchBroken)
        yield {**env, "WAYLAND_DISPLAY": name}


def wait_until(condition, seconds, what, error=InvalidRound):
    """The first true value of CONDITION; raise ERROR once SECONDS pass."""
    end = time.monotonic() + seconds
    while not (value := condition()):
        if time.monotonic() > end:
            raise error(f"did not arrive within {seconds} s: {what}")
        time.sleep(0.1)
    return value


# Measurement

def lisp(value):
    """VALUE written in Emacs Lisp."""
    if isinstance(value, bool):
        return "t" if value else "nil"
    if isinstance(value, list):
        return f"'({' '.join(map(lisp, value))})"
    if isinstance(value, (str, pathlib.Path)):
        return json.dumps(str(value))
    return str(value)


class Emacs:
    """The graphical Emacs of a measurement, with `bench.el' loaded."""

    def __init__(self, emacs, process, socket, directory):
        self.client = str(pathlib.Path(emacs).parent / "emacsclient")
        self.process, self.socket, self.directory = process, socket, directory

    def call(self, function, *args):
        """Call FUNCTION in Emacs and return its result."""
        form = f"({' '.join([function, *map(lisp, args)])})"
        try:
            result = subprocess.run(
                [self.client, "-s", str(self.socket), "-e", form],
                capture_output=True, text=True, timeout=30)
        except subprocess.TimeoutExpired:
            raise InvalidRound(f"Emacs does not respond to "
                               f"{function}") from None
        if result.returncode:
            raise InvalidRound(f"{function} failed: {result.stderr.strip()}")
        # Emacs prints the JSON string as a Lisp string.
        return json.loads(json.loads(result.stdout))

    def wait_for_window(self):
        def started():
            if self.process.poll() is not None:
                raise InvalidRound("Emacs exited on startup")
            return self.socket.exists()

        wait_until(started, 60, "the Emacs server")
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
        """The CPU time that the threads of Emacs have spent."""
        try:
            tasks = pathlib.Path(f"/proc/{self.process.pid}/task")
            return sum(int((task / "schedstat").read_text().split()[0])
                       for task in tasks.iterdir()) / 1e9
        except OSError as error:
            raise InvalidRound(f"Emacs exited: {error}") from error

    def open_terminals(self, scenario):
        """Open the terminals of SCENARIO; return their counters."""
        self.call("bench-reset")
        directory = pathlib.Path(tempfile.mkdtemp(dir=self.directory))
        counters = [directory / f"t{i}" for i in range(scenario.terminals)]
        self.call("bench-start", FAKE_PROGRAM, directory, scenario.hz,
                  scenario.history, [str(c) for c in counters],
                  scenario.visible)
        first = 1 if scenario.hz else 0
        wait_until(lambda: min(self.call("bench-status")["shown"]) >= first,
                   60, "the painted terminals")
        time.sleep(1)
        return counters

    def echo_times(self, scenario):
        """Type as SCENARIO asks; return the ms of each echo that arrives."""
        self.call("bench-echo-start", scenario.keys, scenario.gap)
        end = time.monotonic() + scenario.keys * scenario.gap + ECHO_WAIT
        # With a breather for the echo of the last key.
        time.sleep(scenario.keys * scenario.gap + 0.8)
        while True:
            times = self.call("bench-echo-results")
            if len(times) >= scenario.keys or time.monotonic() >= end:
                return times
            time.sleep(0.1)

    def sample(self, scenario, seconds):
        """Measure SCENARIO, for SECONDS if it is a CPU one."""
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
            time.sleep(0.3)  # so that the cost of the call does not count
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
    """The scenarios NAMES of the package compiled in TREE."""
    with compositor(directory) as env:
        socket, output = directory / "socket", directory / "emacs.log"
        command = [emacs, "-Q", f"--init-directory={directory / 'emacs.d'}",
                   "-l", str(HERE / "bench.el")]
        env = {**env, "BENCH_TREE": str(tree), "BENCH_SOCKET": str(socket)}
        with running(command, output, env) as process:
            client = Emacs(emacs, process, socket, directory)
            samples = {}
            step = "startup"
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


# Program

@contextlib.contextmanager
def interruptible():
    """Turn SIGINT, SIGTERM and SIGHUP into `Interrupted', only once.

    SIGHUP stays ignored if it already was, as with `nohup'.  The signals that
    arrive later are ignored, so as not to cut the cleanup short.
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
    """An argparse type: a KIND greater than zero, or not negative."""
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
        description="Compare the cost of two trees of the package.")
    parser.add_argument("base", help="folder or git reference")
    parser.add_argument("new", help="folder or git reference")
    parser.add_argument("--rounds", type=positive(int), default=6,
                        help="valid rounds (default: %(default)s)")
    parser.add_argument("--max-invalid", type=positive(int, False), default=3,
                        help="invalid rounds repeated over the whole run "
                             "(default: %(default)s)")
    parser.add_argument("--seconds", type=positive(float), default=3.0,
                        help="duration of each CPU measurement "
                             "(default: %(default)s)")
    parser.add_argument("--scenario", action="append", choices=SCENARIOS,
                        help="only this scenario; can be repeated")
    parser.add_argument("--fail-on-regression", action="store_true",
                        help=f"exit with {REGRESSION} if any scenario gets "
                             "worse")
    parser.add_argument("--json", metavar="FILE",
                        help="also write the result as JSON")
    return parser.parse_args(argv)


def compare(args, measure, directory):
    """The rows of the comparison that ARGS ask for, working in DIRECTORY."""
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
            raise BenchBroken("Emacs not found (variable EMACS)")
        emacs = os.path.abspath(emacs)
        for tree, dest in trees.items():
            try:
                compile_tree(emacs, dest, directory / f"{tree}.log")
            except BenchBroken as error:
                raise BenchBroken(
                    f"the {TREES[tree]} tree ({getattr(args, tree)}) does not "
                    f"compile:\n{error}") from error

        def measure(tree):
            log(f" {TREES[tree]} tree")
            with tempfile.TemporaryDirectory(dir=directory) as work:
                return measure_tree(emacs, trees[tree], names, args.seconds,
                                    pathlib.Path(work))

    rounds = run_rounds(measure, args.rounds, args.max_invalid)
    margins = {name: SCENARIOS[name].margin for name in names}
    return summarize(rounds, margins)


def main(argv=None, measure=None):
    """Compare the trees of ARGV and return the exit code.

    MEASURE replaces the measurement: it receives "base" or "new" and returns
    {scenario: {"value", "reads", "draws"}}.
    """
    args = parse_arguments(argv)
    try:
        with interruptible(), \
             tempfile.TemporaryDirectory(prefix="cmb-") as directory:
            # An earlier result must not pass for that of this run.
            if args.json:
                pathlib.Path(args.json).unlink(missing_ok=True)
            rows = compare(args, measure, pathlib.Path(directory))
            print(render(rows), flush=True)
            if args.json:
                write_result(args.json, rows)
    except Interrupted as interruption:
        log("interrupted")
        return 128 + interruption.args[0]
    except Unmeasurable as error:
        log(f"the new version cannot be measured, possible regression: {error}")
        return UNMEASURABLE
    except BenchBroken as error:
        log(f"broken benchmark: {error}")
        return 1
    except Exception as error:
        log(f"{traceback.format_exc()}broken benchmark: {error}")
        return 1
    if args.fail_on_regression and any(row.worse for row in rows):
        return REGRESSION
    return 0


if __name__ == "__main__":
    sys.exit(main())
