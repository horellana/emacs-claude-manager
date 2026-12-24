#!/usr/bin/env python3
# Copyright (C) 2026 Hector Orellana
# SPDX-License-Identifier: GPL-3.0-or-later
"""Find the commit that introduced a regression, with `git bisect run'.

Usage: bisect_regression.py GOOD BAD [--rounds N] [--result JSON]
                                     [--bench PROGRAM]

Run it from the repo to search, which is not modified: the search runs in a
temporary clone and without checking out the files.  It only tries the commits
that touch the sources of the package, and the benchmark is always the one next
to this script, not that of the commit tried.  The verdict goes in Markdown to
standard output and the progress to standard error.

Exits with 0 if it reached a verdict, 1 if it could not search, 2 if the
arguments are not valid and 128 plus the signal if interrupted.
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
# The sources of the package; a bare `*.el' would also include those of `test/'.
SOURCES = ":(glob)*.el"
# What `git bisect run' understands from the program of each step: any other
# code below 128 would be "bad".
GOOD_STEP, BAD_STEP, SKIP_STEP, ABORT_STEP = 0, 1, 125, 128
# The codes of `git bisect run' that are not a failure.
FOUND, ONLY_SKIPPED, NOTHING_TESTABLE = 0, 2, 4
# Seconds for the benchmark to close Emacs and weston before killing it.
CLEANUP_SECONDS = 30


class BadArguments(Exception):
    """No search is possible with these arguments."""


def time_limit(rounds):
    """The seconds that a comparison of ROUNDS rounds may take."""
    return 600 + 300 * rounds


def short(commit):
    return commit[:10]


# Processes

def stop(process, group):
    """End PROCESS, and with GROUP its whole group, giving it time to clean up."""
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
    """The exit code of COMMAND, with all its output on standard error.

    GROUP puts it in a group of its own, to end it along with its children.
    """
    process = subprocess.Popen(
        command, cwd=cwd, stdin=subprocess.DEVNULL, stdout=sys.stderr,
        start_new_session=group)
    try:
        return process.wait(seconds)
    finally:
        stop(process, group)


# Comparisons

def read_rows(path):
    """The rows of the result of `bench.py --json' in PATH."""
    rows = json.loads(pathlib.Path(path).read_text(encoding="utf-8"))["rows"]
    if not rows or not all(
            row["scenario"] in bench.SCENARIOS
            and math.isfinite(row["diff"]) and row["margin"] > 0
            and isinstance(row["worse"], bool) for row in rows):
        raise ValueError("it has no valid rows")
    return rows


def compare(state, base, new, scenario=None, group=True):
    """The rows of the comparison of BASE with NEW according to STATE.

    Only of SCENARIO if given.  Raise `BenchBroken' if the benchmark gives none.
    """
    result = pathlib.Path(state["directory"], "measurement.json")
    result.unlink(missing_ok=True)
    command = [sys.executable, "-B", state["bench"], base, new,
               "--rounds", str(state["rounds"]), "--json", str(result)]
    if scenario:
        command += ["--scenario", scenario]
    bench.log(f"comparing {short(base)} with {short(new)}")
    try:
        code = run(command, state["clone"], time_limit(state["rounds"]), group)
        if code == bench.UNMEASURABLE:
            raise bench.Unmeasurable(
                f"the benchmark cannot measure {short(new)}")
        if code:
            raise bench.BenchBroken(f"the benchmark exited with code {code}")
        return read_rows(result)
    except (subprocess.TimeoutExpired, OSError, ValueError, KeyError,
            TypeError) as error:
        raise bench.BenchBroken(f"the benchmark gave no result: "
                                f"{error}") from error


def loss(state, base, new, group=True):
    """How much NEW loses against BASE in the scenario searched for."""
    scenario = state["scenario"]
    for row in compare(state, base, new, scenario, group):
        if row["scenario"] == scenario:
            return row["diff"]
    raise bench.BenchBroken(
        f"the result does not have the scenario {scenario}")


# Each step of `git bisect run'

def judge(state):
    """The step code for the commit that git asks to try."""
    clone = state["clone"]
    commit = bench.git(clone, "rev-parse", "BISECT_HEAD").decode().strip()
    base = bench.git(clone, "merge-base", state["good"], commit)
    try:
        diff = loss(state, base.decode().strip(), commit, group=False)
    except bench.BenchBroken as error:
        bench.log(f"could not measure {short(commit)}: {error}")
        # If this, already measured, fails too, the commit is not to blame.
        loss(state, state["good"], state["bad"], group=False)
        bench.log(f"skipping {short(commit)}")
        return SKIP_STEP
    bad = diff >= state["cut"]
    bench.log(f"{short(commit)}: {diff:+.1f}, {'bad' if bad else 'good'}")
    return BAD_STEP if bad else GOOD_STEP


def step(path):
    """One step of the search, with the state saved in PATH."""
    try:
        return judge(json.loads(pathlib.Path(path).read_text()))
    except BaseException as error:
        broken = isinstance(error, bench.BenchBroken)
        if not broken:
            traceback.print_exc()
        # The reason is left for the process that launched the search.
        name = "broken-benchmark" if broken else "error"
        pathlib.Path(path).with_name(name).write_text(str(error))
        return ABORT_STEP


# The search

def describe(clone, commit):
    """COMMIT as a list item, with its subject."""
    subject = bench.git(clone, "log", "-1", "--format=%s", commit)
    return f"- `{short(commit)}` {subject.decode(errors='replace').strip()}"


def candidates(clone, bad, *good):
    """The commits of BAD that are not in GOOD and touch the sources."""
    return bench.git(clone, "rev-list", bad, "--not", *good, "--",
                     SOURCES).decode().split()


def confirm(state, commit, summary):
    """The verdict on COMMIT, compared with each of its parents.

    Against a single parent, a merge carries all that the other branch brings:
    it is only the culprit if it reaches the cut against all of them.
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
            bench.log(f"could not check {short(commit)}: {error}")
            confirmed = False
            checks.append("Could not check against its parent "
                          f"`{short(parent)}`.")
        else:
            confirmed = confirmed and diff >= state["cut"]
            checks.append(f"Against its parent `{short(parent)}`: "
                          f"{diff:+.1f} {unit}.")
    title = "Culprit" if confirmed else "Suspect"
    return "\n\n".join([
        f"## {title} commit", describe(clone, commit), summary,
        "\n".join(f"- {check}" for check in checks)
        or "It has no parents to check against."])


def bisect(state, summary):
    """The verdict of searching between the good and bad commits of STATE."""
    clone, good, bad = state["clone"], state["good"], state["bad"]
    inconclusive = (
        f"## Inconclusive result\n\n{summary}\n\nNone of the commits that "
        "change the sources gets to lose half. It may be noise.")
    commits = candidates(clone, bad, good)
    if not commits:
        return inconclusive
    # If only BAD itself is left, already measured, git has nothing to try.
    if commits == [bad]:
        return confirm(state, bad, summary)

    path = pathlib.Path(state["directory"], "state.json")
    path.write_text(json.dumps(state))
    bench.git(clone, "bisect", "start", "--no-checkout", bad, good, "--",
              SOURCES)
    # With skipped commits it may end up trying them all, and each step
    # measures twice at most.
    code = run(["git", "bisect", "run", sys.executable, "-B", str(SCRIPT),
                "--step", str(path)], clone,
               2 * len(commits) * time_limit(state["rounds"]), group=True)
    for name, kind in (("broken-benchmark", bench.BenchBroken),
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
            ["## No single commit: these candidates are left", "",
             *(describe(clone, commit) for commit in left), "", summary, "",
             "Some of them cannot be measured."])
    if code == NOTHING_TESTABLE:
        return inconclusive
    raise RuntimeError(f"git bisect run exited with code {code}")


def resolve(repo, ref):
    """The SHA of commit REF of REPO."""
    try:
        return bench.git(repo, "rev-parse", "--verify", "--end-of-options",
                         f"{ref}^{{commit}}").decode().strip()
    except bench.BenchBroken as error:
        raise BadArguments(
            f"the reference {ref} does not exist: {error}") from error


def search(args, directory):
    """The verdict of the search that ARGS ask for, working in DIRECTORY."""
    repo = os.getcwd()
    good, bad = resolve(repo, args.good), resolve(repo, args.bad)
    try:
        bench.git(repo, "merge-base", "--is-ancestor", good, bad)
    except bench.BenchBroken as error:
        raise BadArguments(
            f"{args.good} is not an ancestor of {args.bad}") from error
    rows = None
    if args.result:
        try:
            rows = read_rows(args.result)
        except (OSError, ValueError, KeyError, TypeError) as error:
            raise BadArguments(
                f"cannot use {args.result}: {error}") from error

    between = f"between `{short(good)}` and `{short(bad)}`"
    if not bench.git(repo, "diff", "--name-only", good, bad, "--",
                     ":(top,glob)*.el"):
        return (f"## No changes in the sources\n\nThe sources of the package "
                f"do not change {between}; nothing was measured.")

    common = bench.git(repo, "rev-parse", "--path-format=absolute",
                       "--git-common-dir").decode().strip()
    # With GIT_DIR and friends, the clone's commands would go to the user's repo.
    for name in bench.git(repo, "rev-parse", "--local-env-vars").split():
        os.environ.pop(os.fsdecode(name), None)
    # --shared brings all the objects, also those that only the detached HEAD
    # of a worktree reaches.
    clone = directory / "clone"
    bench.git(directory, "clone", "-q", "--shared", "--no-checkout", common,
              str(clone))
    bench.git(clone, "update-ref", "--no-deref", "HEAD", bad)

    state = {"directory": str(directory), "clone": str(clone), "good": good,
             "bad": bad, "rounds": args.rounds,
             "bench": os.path.abspath(args.bench)}
    rows = rows or compare(state, good, bad)
    worst = max(rows, key=lambda row: row["diff"] / row["margin"])
    if not worst["worse"]:
        return f"## No regression\n\nNo scenario gets worse {between}."
    state["scenario"] = worst["scenario"]
    state["cut"] = worst["diff"] / 2
    unit = bench.SCENARIOS[worst["scenario"]].unit
    summary = (f"Scenario `{worst['scenario']}`: {worst['diff']:+.1f} {unit} "
               f"{between}. A commit counts as bad if it loses at least "
               f"{state['cut']:.1f} {unit}.")
    return bisect(state, summary)


# Program

def parse_arguments(argv):
    parser = argparse.ArgumentParser(
        description="Find the commit that introduced a regression.")
    parser.add_argument("good", help="the last commit without the regression")
    parser.add_argument("bad", help="a later commit that has it")
    parser.add_argument("--rounds", type=bench.positive(int), default=6,
                        help="rounds of each comparison "
                             "(default: %(default)s)")
    parser.add_argument("--result", metavar="JSON",
                        help="the `--json' of comparing GOOD with BAD, to "
                             "avoid repeating it")
    parser.add_argument("--bench", default=str(SCRIPT.parent / "bench.py"),
                        help="the benchmark (default: %(default)s)")
    return parser.parse_args(argv)


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    # Before argparse, which exits with 2: for git that would be "bad".
    if argv[:1] == ["--step"]:
        return step(argv[1])
    args = parse_arguments(argv)
    # The benchmark runs in the clone: a relative path would stop working.
    if os.sep in os.environ.get("EMACS", ""):
        os.environ["EMACS"] = os.path.abspath(os.environ["EMACS"])
    try:
        with bench.interruptible(), \
             tempfile.TemporaryDirectory(prefix="cmbb-") as directory:
            print(search(args, pathlib.Path(directory)), flush=True)
    except bench.Interrupted as interruption:
        bench.log("interrupted")
        return 128 + interruption.args[0]
    except BadArguments as error:
        bench.log(str(error))
        return 2
    except Exception as error:
        title = "Search aborted"
        if isinstance(error, bench.Unmeasurable):
            # The others could not be measured either: no search.
            title += (": the new version cannot be measured, possible "
                      "regression")
            bench.log(str(error))
        elif isinstance(error, bench.BenchBroken):
            title += ": broken benchmark"
            bench.log(f"broken benchmark: {error}")
        else:
            traceback.print_exc()
        print(f"## {title}\n\nNo commit is singled out. The details are in "
              "the log.", flush=True)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
