# Copyright (C) 2026 Hector Orellana
# SPDX-License-Identifier: GPL-3.0-or-later
"""Tests of the commit search with real git and the fake benchmark.

    python3 -m unittest discover -s bench -p test_bisect_regression.py

Each test creates a temporary repo and runs bisect_regression.py as a process;
fake_bench.py does the measuring, so neither Emacs nor a screen is needed.
"""
import contextlib
import dataclasses
import json
import os
import pathlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
import uuid

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from bench_testlib import BENCH_DIR, GIT_ENV, commit_fingerprint, git

SCRIPT = BENCH_DIR / "bisect_regression.py"
FAKE = BENCH_DIR / "fake_bench.py"
ALL_SCENARIOS = ["visible", "4, 1 visible", "hidden 5000", "still",
                 "echo idle", "echo typing"]


def subject(name):
    """The subject of commit NAME; none is part of another."""
    return f"step {name}."


def source(name, costs):
    lines = [f";; {name}",
             *(f";; cost {scenario} {cost}"
               for scenario, cost in costs.items())]
    return "\n".join(lines) + "\n"


class History:
    """A temporary repo whose commits have names; it starts on branch `main'."""

    def __init__(self, directory, costs=None):
        self.repo = pathlib.Path(directory)
        self.repo.mkdir()
        self.commits = {}
        self.git("init", "-q")
        self.git("symbolic-ref", "HEAD", "refs/heads/main")
        for key, value in (("user.name", "bench"),
                           ("user.email", "bench@example.invalid"),
                           ("commit.gpgsign", "false"),
                           ("tag.gpgsign", "false")):
            self.git("config", "--local", key, value)
        self.commit("initial", costs=costs)

    def git(self, *args):
        return git(self.repo, *args).strip()

    def write(self, files):
        """Write FILES; a None content deletes the file."""
        for name, text in files.items():
            path = self.repo / name
            if text is None:
                path.unlink()
            else:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text, encoding="utf-8")

    def record(self, name):
        self.git("add", "-A")
        self.git("commit", "-qm", subject(name))
        self.commits[name] = self.git("rev-parse", "HEAD")
        return self.commits[name]

    def commit(self, name, cost=None, scenario="visible", costs=None,
               files=None):
        """A commit that, unless FILES is given, adds a `.el' to the root."""
        if files is None:
            if costs is None:
                costs = {} if cost is None else {scenario: cost}
            files = {f"{name}.el": source(name, costs)}
        self.write(files)
        return self.record(name)

    def branch(self, name):
        self.git("checkout", "-q", "-b", name)

    def switch(self, name):
        self.git("checkout", "-q", name)

    def merge(self, branch, name, files=None):
        """Merge BRANCH with a merge commit, with FILES on top."""
        self.git("merge", "-q", "--no-ff", "--no-commit", branch)
        self.write(files or {})
        return self.record(name)

    def fp(self, name):
        return commit_fingerprint(self.repo, self.commits[name])


@dataclasses.dataclass
class Result:
    code: int
    out: str
    err: str


class SearchCase(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="cmbs-")
        self.addCleanup(directory.cleanup)
        self.tmp = pathlib.Path(directory.name)
        # The TMPDIR of the script, to see what it leaves.
        self.tmpdir = self.tmp / "tmpdir"
        self.tmpdir.mkdir()
        self.log = self.tmp / "calls"
        self.out_file, self.err_file = self.tmp / "stdout", self.tmp / "stderr"
        # Every process of the search inherits it, orphans included.
        self.mark = uuid.uuid4().hex

    def history(self, *names, costs=None, scenario="visible"):
        """Linear history: a commit per name, with its cost in COSTS."""
        history = History(self.tmp / "repo")
        for name in names:
            history.commit(name, (costs or {}).get(name), scenario)
        return history

    # Running

    def environment(self, spec=None):
        env = {k: v for k, v in os.environ.items()
               if not k.startswith(("GIT_", "FAKE_BENCH_"))}
        env.update(GIT_ENV, TMPDIR=str(self.tmpdir), EMACS="/there/is/no/emacs",
                   PYTHONDONTWRITEBYTECODE="1",
                   REAL_BENCH=str(BENCH_DIR / "bench.py"),
                   FAKE_BENCH_LOG=str(self.log),
                   FAKE_BENCH_SPEC=json.dumps(spec or {}),
                   CMB_TEST_MARK=self.mark)
        return env

    def start(self, repo, good, bad, *options, spec=None, script=SCRIPT,
              bench=FAKE, hangup=signal.SIG_DFL):
        if not script.exists():
            self.fail("there is no bench/bisect_regression.py")
        for path in (self.log, pathlib.Path(f"{self.log}.waiting")):
            path.unlink(missing_ok=True)
        command = [sys.executable, str(script), good, bad, "--rounds", "1",
                   *options]
        if bench:
            command += ["--bench", str(bench)]
        with open(self.out_file, "w") as out, open(self.err_file, "w") as err:
            process = subprocess.Popen(
                command, cwd=repo, env=self.environment(spec),
                stdin=subprocess.DEVNULL, stdout=out, stderr=err,
                start_new_session=True,
                preexec_fn=lambda: signal.signal(signal.SIGHUP, hangup))
        self.addCleanup(self.kill, process)
        return process

    def kill(self, process):
        """Kill PROCESS and all it launched, only what belongs to this test."""
        needle = f"CMB_TEST_MARK={self.mark}".encode()
        for entry in os.listdir("/proc"):
            if entry.isdigit():
                with contextlib.suppress(OSError):
                    environ = pathlib.Path(f"/proc/{entry}/environ")
                    if needle in environ.read_bytes().split(b"\0"):
                        os.kill(int(entry), signal.SIGKILL)
        process.wait(timeout=10)

    def errors(self):
        return self.err_file.read_text(errors="replace")

    def finish(self, process):
        try:
            process.wait(timeout=40)
        except subprocess.TimeoutExpired:
            self.kill(process)
            self.fail("the search does not finish")
        return Result(process.returncode,
                      self.out_file.read_text(errors="replace"), self.errors())

    def search(self, history, good="initial", bad=None, *options, **kwargs):
        """Search between commits (or references) GOOD and BAD of HISTORY."""
        bad = bad or list(history.commits)[-1]
        return self.finish(self.start(
            kwargs.pop("cwd", history.repo),
            history.commits.get(good, good), history.commits.get(bad, bad),
            *options, **kwargs))

    def calls(self):
        """The comparisons that the benchmark was asked for."""
        if not self.log.exists():
            return []
        return [json.loads(line)
                for line in self.log.read_text().splitlines()]

    def measured(self, history, name):
        """The comparisons in which NAME was the new tree."""
        fingerprint = history.fp(name)
        return [c for c in self.calls() if c["new"] == fingerprint]

    # Checks of the verdict

    def assertNames(self, result, history, name):
        self.assertIn(history.commits[name][:7], result.out, result.err)
        self.assertIn(subject(name), result.out)

    def assertNamesOnly(self, result, history, names, good="initial", bad=None):
        """Of the commits in the range, the output only names NAMES."""
        bad = bad or list(history.commits)[-1]
        for other in history.commits:
            if other not in (*names, good, bad):
                self.assertNotIn(subject(other), result.out)

    def assertCulprit(self, result, history, name, **limits):
        self.assertEqual(0, result.code, result.err)
        self.assertIn("culprit", result.out.lower(), result.err)
        self.assertNotIn("suspect", result.out.lower())
        self.assertNames(result, history, name)
        self.assertNamesOnly(result, history, [name], **limits)

    def assertSuspect(self, result):
        self.assertEqual(0, result.code, result.err)
        self.assertIn("suspect", result.out.lower(), result.err)
        self.assertNotIn("culprit", result.out.lower())

    def assertNobodyBlamed(self, result, history, **limits):
        self.assertNotIn("culprit", result.out.lower())
        self.assertNotIn("suspect", result.out.lower())
        self.assertNamesOnly(result, history, [], **limits)


class CulpritTest(SearchCase):
    def test_culprit_is_found_in_branches_merged_to_dev_and_dev_to_main(self):
        h = History(self.tmp / "repo")
        h.branch("dev")
        h.branch("feat/a")
        h.commit("a1")
        h.switch("dev")
        h.merge("feat/a", "merge-a")
        h.switch("main")
        h.merge("dev", "version-1")

        h.switch("dev")
        h.commit("direct")
        h.branch("feat/b")
        h.commit("b1")
        h.commit("b2", files={"README.md": "b\n"})
        h.switch("dev")
        h.merge("feat/b", "merge-b")
        h.branch("feat/c")
        h.commit("c1")
        h.commit("costly", 10)
        h.commit("c2")
        h.switch("dev")
        h.branch("feat/d")
        h.commit("d1")
        h.commit("d2")
        h.switch("dev")
        h.merge("feat/c", "merge-c")
        h.merge("feat/d", "merge-d")
        h.switch("main")
        h.merge("dev", "version-2")

        result = self.search(h, "version-1", "version-2")

        self.assertCulprit(result, h, "costly",
                           good="version-1", bad="version-2")

    def test_regression_in_the_first_commit_of_the_range_is_found(self):
        h = self.history("costly", "a", "b", "c", "d", costs={"costly": 10})
        self.assertCulprit(self.search(h), h, "costly")

    def test_regression_in_the_last_commit_of_the_range_is_found(self):
        h = self.history("a", "b", "c", "d", "costly", costs={"costly": 10})
        self.assertCulprit(self.search(h), h, "costly")

    def test_regression_in_a_range_of_a_single_commit_is_found(self):
        h = self.history("costly", costs={"costly": 10})
        self.assertCulprit(self.search(h), h, "costly")

    def test_commits_that_do_not_touch_the_sources_are_never_measured(self):
        h = History(self.tmp / "repo")
        others = []

        def unrelated(prefix):
            # `test/x.el' fools `*.el', which includes it too.
            for path in ("README.md", f"test/{prefix}-test.el",
                         f"bench/{prefix}.py", f"openspec/{prefix}.md",
                         f"test/{prefix}-more.el"):
                name = f"{prefix}:{path}"
                h.commit(name, files={path: source(name, {"visible": 100})})
                others.append(name)

        unrelated("before")
        h.commit("s1")
        unrelated("middle")
        h.commit("costly", 10)
        unrelated("after")
        h.commit("s2")

        result = self.search(h)

        self.assertCulprit(result, h, "costly")
        for name in others:
            with self.subTest(name):
                self.assertEqual([], self.measured(h, name))

    def test_merge_that_adds_the_cost_while_resolving_is_the_culprit(self):
        h = History(self.tmp / "repo")
        h.branch("dev")
        h.commit("previous")
        h.switch("main")
        h.merge("dev", "version-1")
        h.switch("dev")
        h.branch("feat/x")
        h.commit("x1")
        h.commit("x2")
        h.switch("dev")
        h.branch("feat/y")
        h.commit("y1")
        h.commit("y2")
        h.switch("dev")
        h.merge("feat/x", "merge-x")
        h.merge("feat/y", "merge-y", files={
            "resolution.el": source("resolution", {"visible": 10})})
        h.switch("main")
        h.merge("dev", "version-2")

        result = self.search(h, "version-1", "version-2")

        self.assertCulprit(result, h, "merge-y",
                           good="version-1", bad="version-2")
        pairs = [(c["base"], c["new"]) for c in self.calls()]
        for parent in ("merge-x", "y2"):
            self.assertIn((h.fp(parent), h.fp("merge-y")), pairs,
                          f"the merge was not checked against {parent}")

    def test_branch_older_than_an_improvement_is_not_blamed_for_lacking_it(
            self):
        h = History(self.tmp / "repo", costs={"visible": 20})
        h.branch("dev")
        h.branch("feat/old")
        h.switch("dev")
        h.commit("improvement", -10)
        h.switch("main")
        h.merge("dev", "version-1")
        h.switch("feat/old")
        old = [f"old{i}" for i in range(1, 9)]
        for name in old:
            h.commit(name)
        h.switch("dev")
        h.merge("feat/old", "merge-old")
        h.commit("costly", 4)
        h.switch("main")
        h.merge("dev", "version-2")

        result = self.search(h, "version-1", "version-2")

        self.assertCulprit(result, h, "costly",
                           good="version-1", bad="version-2")
        # Each step of the old branch is compared with where it left GOOD.
        steps = [c for name in old for c in self.measured(h, name)]
        self.assertTrue(steps, "no commit of the old branch was tried")
        self.assertEqual({h.fp("initial")}, {c["base"] for c in steps})


class ThresholdTest(SearchCase):
    def test_steps_and_final_check_measure_only_the_worst_scenario(self):
        h = History(self.tmp / "repo")
        for name in ("a", "b"):
            h.commit(name)
        # Above its margin, `still' loses 4 times and `visible' 3.
        h.commit("costly", costs={"still": 2, "visible": 3})
        for name in ("c", "d"):
            h.commit(name)

        result = self.search(h)

        self.assertCulprit(result, h, "costly")
        first, *rest = self.calls()
        self.assertEqual(ALL_SCENARIOS, first["scenarios"])
        self.assertTrue(rest)
        self.assertEqual([["still"]] * len(rest),
                         [c["scenarios"] for c in rest])

    def test_commit_losing_half_is_blamed_over_an_earlier_smaller_loss(self):
        h = self.history("a", "mild", "b", "c", "severe", "d",
                         costs={"mild": 3, "severe": 20})
        self.assertCulprit(self.search(h), h, "severe")

    def test_commit_reaching_exactly_half_without_losing_it_is_a_suspect(self):
        h = self.history("a", "four", "one", "five", "b",
                         costs={"four": 4, "one": 1, "five": 5})

        result = self.search(h)

        self.assertSuspect(result)
        self.assertNames(result, h, "one")


class NoiseTest(SearchCase):
    def history_with_culprit(self):
        return self.history("a", "b", "previous", "costly", "following", "c",
                            costs={"costly": 10})

    def test_innocent_commit_measured_as_bad_is_only_a_suspect(self):
        h = self.history_with_culprit()

        result = self.search(h, spec={"noise": {h.fp("previous"): 10}})

        self.assertTrue(self.measured(h, "previous"))
        self.assertSuspect(result)

    def test_culprit_measured_as_good_leaves_only_a_suspect(self):
        h = self.history_with_culprit()

        result = self.search(h, spec={"noise": {h.fp("costly"): -10}})

        self.assertTrue(self.measured(h, "costly"))
        self.assertSuspect(result)

    def test_only_candidate_measured_as_good_is_inconclusive(self):
        h = self.history("costly", costs={"costly": 10})
        h.commit("notes", files={"README.md": "notes\n"})

        result = self.search(h, spec={"noise": {h.fp("costly"): -10}})

        self.assertTrue(self.measured(h, "costly"))
        self.assertEqual(0, result.code, result.err)
        self.assertIn("inconclusive", result.out.lower(), result.err)
        self.assertNobodyBlamed(result, h)


    def test_innocent_merge_reached_through_noise_is_only_a_suspect(self):
        h = History(self.tmp / "repo")
        h.branch("dev")
        h.switch("main")
        h.commit("hotfix")
        h.switch("dev")
        h.commit("a")
        h.commit("costly", 10)
        h.switch("main")
        h.merge("dev", "merge")

        # The merge adds 10 over the hotfix, but nothing over `costly'.
        result = self.search(h, spec={"noise": {h.fp("costly"): -10}})

        self.assertTrue(self.measured(h, "costly"))
        self.assertSuspect(result)
        self.assertNames(result, h, "merge")


class SkipTest(SearchCase):
    def history_with_broken(self, broken, fixed, culprit):
        """Nine commits: they do not compile from BROKEN until before FIXED."""
        h = History(self.tmp / "repo")
        for i in range(1, 10):
            name = f"c{i}"
            files = {f"{name}.el": source(
                name, {"visible": 10} if i == culprit else {})}
            if i == broken:
                files["broken.el"] = ";; does not compile\n"
            if i == fixed:
                files["broken.el"] = None
            h.commit(name, files=files)
        return h

    def test_commits_that_do_not_compile_are_skipped(self):
        h = self.history_with_broken(broken=3, fixed=6, culprit=8)

        result = self.search(h)

        self.assertTrue([c for i in (3, 4, 5)
                         for c in self.measured(h, f"c{i}")],
                        "no broken commit was tried")
        self.assertCulprit(result, h, "c8")

    def test_broken_commit_right_before_the_culprit_leaves_two_candidates(
            self):
        h = self.history_with_broken(broken=5, fixed=6, culprit=6)

        result = self.search(h)

        self.assertEqual(0, result.code, result.err)
        self.assertIn("candidates", result.out.lower(), result.err)
        self.assertNotIn("culprit", result.out.lower())
        for name in ("c5", "c6"):
            self.assertNames(result, h, name)
        self.assertNamesOnly(result, h, ["c5", "c6"])


class BrokenBenchTest(SearchCase):
    def long_history(self):
        names = ["a", "b", "c", "d", "costly", "e", "f", "g", "h"]
        return self.history(*names, costs={"costly": 10})

    def assertAbortedAtSecondCall(self, result, history, failed_call):
        """Exits with 1, blaming nobody, and measures no new commit after it."""
        self.assertEqual(1, result.code, result.err)
        self.assertNobodyBlamed(result, history)
        calls = self.calls()
        self.assertGreaterEqual(len(calls), failed_call)
        known = {history.fp("initial")}
        known.update(c["new"] for c in calls[:failed_call])
        self.assertLessEqual({c["new"] for c in calls[failed_call:]}, known)

    def test_broken_first_comparison_ends_the_search_at_once(self):
        h = self.long_history()

        result = self.search(h, spec={"broken_from": 1})

        self.assertEqual(1, result.code, result.err)
        self.assertIn("broken benchmark", (result.out + result.err).lower())
        self.assertNobodyBlamed(result, h)
        self.assertEqual(1, len(self.calls()))

    def test_bench_breaking_during_the_search_aborts_it_blaming_nobody(self):
        h = self.long_history()

        result = self.search(h, spec={"broken_from": 3})

        self.assertAbortedAtSecondCall(result, h, failed_call=3)
        self.assertIn("broken benchmark", (result.out + result.err).lower())

    def test_step_without_a_readable_result_aborts_instead_of_counting_as_bad(
            self):
        h = self.long_history()
        for code in (0, 3):
            for text in (None, "{this is not JSON"):
                with self.subTest(code=code, json=text):
                    result = self.search(h, spec={"die": {
                        "from": 2, "code": code, "json": text}})

                    self.assertAbortedAtSecondCall(result, h, failed_call=2)

    def test_culprit_that_cannot_be_checked_against_its_parent_is_a_suspect(
            self):
        h = self.history("a", "b", "costly", "c", costs={"costly": 10})
        pair = [h.fp("b"), h.fp("costly")]

        result = self.search(h, spec={"broken_pairs": [pair]})

        self.assertIn(pair, [[c["base"], c["new"]] for c in self.calls()])
        self.assertSuspect(result)
        self.assertNames(result, h, "costly")
        self.assertIn("could not check", result.out.lower())


class UnmeasurableVersionTest(SearchCase):
    """The benchmark exits with 4: the new version cannot be measured."""

    def test_step_that_cannot_be_measured_is_skipped_after_a_control(self):
        names = [f"c{i}" for i in range(1, 10)]
        h = self.history(*names, costs={"c8": 10})
        slow = {h.fp(name): name for name in ("c3", "c4", "c5")}

        result = self.search(h, spec={"exit_new": dict.fromkeys(slow, 4)})

        self.assertCulprit(result, h, "c8")
        calls = self.calls()
        failed = [i for i, c in enumerate(calls) if c["new"] in slow]
        self.assertTrue(failed, "no commit without a measurement was tried")
        # After each one the measurement that had already worked is repeated.
        for i in failed:
            self.assertEqual((calls[0]["base"], calls[0]["new"]),
                             (calls[i + 1]["base"], calls[i + 1]["new"]))

    def test_first_comparison_that_cannot_be_measured_reports_a_possible_regression(
            self):
        h = self.history("a", "b", "costly", "c", costs={"costly": 10})

        result = self.search(
            h, spec={"die": {"from": 1, "code": 4, "json": None}})

        self.assertEqual(1, result.code, result.err)
        self.assertIn("possible regression", result.out.lower(), result.err)
        self.assertNotIn("broken benchmark", result.out.lower())
        self.assertNobodyBlamed(result, h)
        self.assertEqual(1, len(self.calls()))


class NothingToSearchTest(SearchCase):
    def test_no_regression_is_reported_without_searching(self):
        h = History(self.tmp / "repo", costs={"visible": 20})
        h.commit("a")
        h.commit("b")
        h.git("tag", "same")
        h.commit("improvement", -10)
        for bad in ("same", "improvement"):
            with self.subTest(bad=bad):
                result = self.search(h, "initial", bad)

                self.assertEqual(0, result.code, result.err)
                self.assertIn("no regression", result.out.lower(),
                              result.err)
                self.assertNobodyBlamed(result, h, bad="improvement")
                self.assertEqual(1, len(self.calls()))

    def test_range_without_source_changes_is_reported_without_measuring(self):
        h = History(self.tmp / "repo")
        h.commit("notes", files={"README.md": "notes\n"})
        h.commit("probe", files={"test/x-test.el": ";; x\n"})
        for name, good, bad in (("only other files", "initial", "probe"),
                                ("the same commit", "probe", "probe")):
            with self.subTest(name):
                result = self.search(h, good, bad)

                self.assertEqual(0, result.code, result.err)
                self.assertRegex(result.out.lower(),
                                 "no regression|sources")
                self.assertNobodyBlamed(result, h, good=good, bad=bad)
                self.assertEqual([], self.calls())


class ArgumentsTest(SearchCase):
    def assertRejected(self, h, good, bad, named):
        result = self.search(h, good, bad)
        self.assertEqual(2, result.code, result.err)
        self.assertIn(named, result.err)
        self.assertEqual([], self.calls())

    def test_good_commit_that_is_not_an_ancestor_of_the_bad_one_is_rejected(
            self):
        h = History(self.tmp / "repo")
        h.branch("left-branch")
        h.commit("left")
        h.switch("main")
        h.branch("right-branch")
        h.commit("right", 10)
        h.git("branch", "old-branch", "main")
        for name, good, bad in (
                ("diverged branches", "left-branch", "right-branch"),
                ("reversed order", "right-branch", "old-branch")):
            with self.subTest(name):
                self.assertRejected(h, good, bad, named=good)

    def test_reference_that_does_not_exist_is_rejected_naming_it(self):
        h = self.history("costly", costs={"costly": 10})
        for good, bad in (("no-such-ref", "costly"),
                          ("initial", "no-such-ref")):
            with self.subTest(good=good, bad=bad):
                self.assertRejected(h, good, bad, named="no-such-ref")


def result_row(scenario, unit, margin, diff, worse):
    """A row like the ones `bench.py --json' writes."""
    return {"scenario": scenario, "unit": unit, "margin": margin,
            "base": 100.0, "new": 100.0 + diff, "diff": diff, "low": diff,
            "high": diff, "reads": None, "draws": None, "worse": worse}


class PreviousResultTest(SearchCase):
    def test_given_result_replaces_the_first_comparison(self):
        h = self.history("a", "mild", "b", "severe", "c",
                         costs={"mild": 2, "severe": 10}, scenario="still")
        path = self.tmp / "result.json"
        # With the loss in the file (2) half is 1 and `mild' reaches it;
        # measuring again (12) only `severe' would reach it.
        path.write_text(json.dumps({"rows": [
            result_row("visible", "%", 1.0, 3.0, True),
            result_row("still", "%", 0.5, 2.0, True),
            result_row("echo idle", "ms", 1.0, 0.0, False)]}))

        result = self.search(h, "initial", "c", "--result", str(path))

        self.assertCulprit(result, h, "mild")
        calls = self.calls()
        self.assertNotIn((h.fp("initial"), h.fp("c")),
                         [(c["base"], c["new"]) for c in calls])
        self.assertEqual([["still"]] * len(calls),
                         [c["scenarios"] for c in calls])

    def test_unreadable_or_empty_result_is_rejected_without_measuring(self):
        h = self.history("costly", "a", costs={"costly": 10})
        for name, text in (("does not exist", None), ("not JSON", "{broken"),
                           ("no rows key", "{}"),
                           ("no rows", '{"rows": []}')):
            with self.subTest(name):
                path = self.tmp / f"{name}.json"
                if text is not None:
                    path.write_text(text)

                result = self.search(h, "initial", "a", "--result", str(path))

                self.assertEqual(2, result.code, result.err)
                self.assertIn(path.name, result.err)
                self.assertEqual([], self.calls())


class UserRepositoryTest(SearchCase):
    def state(self, h):
        return {
            "HEAD": h.git("rev-parse", "HEAD"),
            "branch": git(h.repo, "rev-parse", "--abbrev-ref", "HEAD"),
            "status": git(h.repo, "status", "--porcelain=v1",
                          "--untracked-files=all"),
            "references": h.git("for-each-ref"),
            "staged": h.git("diff", "--cached"),
            "unstaged": h.git("diff"),
            "untracked": (h.repo / "new.el").read_text(),
            "own bisect": h.git("bisect", "log"),
            "worktrees": h.git("worktree", "list"),
        }

    def test_search_leaves_the_users_changes_and_bisect_untouched(self):
        h = self.history("a", "b", "costly", "c", "d", costs={"costly": 10})
        h.git("bisect", "start")
        h.git("bisect", "bad", h.commits["d"])
        h.git("bisect", "good", h.commits["initial"])
        h.write({"initial.el": source("dirty", {"visible": 500}),
                 "new.el": source("new", {"visible": 500}),
                 "README.md": "staged\n"})
        h.git("add", "README.md")
        before = self.state(h)

        result = self.search(h, "initial", "d")

        self.assertCulprit(result, h, "costly")
        self.assertEqual(before, self.state(h))

    def test_search_from_a_linked_worktree_with_a_detached_head(self):
        h = History(self.tmp / "repo")
        h.commit("a")
        h.git("update-ref", "refs/remotes/origin/main", h.commits["a"])
        linked = self.tmp / "linked"
        h.git("worktree", "add", "-q", "--detach", str(linked), "main")

        def detached(name, cost=None):
            path = linked / f"{name}.el"
            path.write_text(source(name, {"visible": cost} if cost else {}))
            git(linked, "add", "-A")
            git(linked, "commit", "-qm", subject(name))
            h.commits[name] = git(linked, "rev-parse", "HEAD").strip()

        for name, cost in (("b", None), ("costly", 10), ("c", None)):
            detached(name, cost)
        # The local branch `main' is not `origin/main': it has the regression.
        # A clone that resolved the reference afterwards would get this one.
        h.git("reset", "-q", "--hard", h.commits["costly"])

        result = self.finish(self.start(linked, "origin/main", "HEAD"))

        self.assertCulprit(result, h, "costly", good="a", bad="c")


class BenchInUseTest(SearchCase):
    def test_bench_of_the_tested_commits_is_never_run(self):
        if not SCRIPT.exists():
            self.fail("there is no bench/bisect_regression.py")
        # The scripts in another folder, with the fake benchmark as `bench.py'.
        tools = self.tmp / "tools"
        tools.mkdir()
        for path in BENCH_DIR.glob("*.py"):
            if not path.name.startswith(("test_", "fake_", "bench")):
                shutil.copy(path, tools / path.name)
        shutil.copy(FAKE, tools / "bench.py")
        ran = self.tmp / "ran"
        trap = (f"import pathlib, sys\n"
                f"pathlib.Path({str(ran)!r}).touch()\n"
                f"sys.exit('this benchmark must not be used')\n")
        h = History(self.tmp / "repo")
        h.commit("bench", files={"bench/bench.py": trap})
        for name, cost in (("a", None), ("costly", 10), ("b", None)):
            h.commit(name, cost)

        result = self.search(h, script=tools / SCRIPT.name, bench=None)

        self.assertFalse(ran.exists(), "the benchmark of the commit was run")
        self.assertCulprit(result, h, "costly")


class CleanupTest(SearchCase):
    def long_history(self):
        return self.history("a", "b", "costly", "c", "d", costs={"costly": 10})

    def assertNothingLeft(self):
        self.assertEqual([], sorted(p.name for p in self.tmpdir.iterdir()))

    def test_finished_search_leaves_no_temporary_files(self):
        h = self.long_history()
        result = self.search(h)
        self.assertEqual(0, result.code, result.err)
        self.assertNothingLeft()

    def test_aborted_search_leaves_no_temporary_files(self):
        h = self.long_history()
        result = self.search(h, spec={"broken_from": 2})
        self.assertEqual(1, result.code, result.err)
        self.assertNothingLeft()

    def alive(self, pid):
        try:
            status = pathlib.Path(f"/proc/{pid}/stat").read_text()
        except (FileNotFoundError, ProcessLookupError):
            return False
        return status.rpartition(")")[2].split()[0] != "Z"

    def test_signal_during_a_step_stops_the_bench_and_cleans_up(self):
        h = self.long_history()
        waiting = pathlib.Path(f"{self.log}.waiting")
        for signum, expected in ((signal.SIGINT, 130), (signal.SIGTERM, 143),
                                 (signal.SIGHUP, 129)):
            with self.subTest(signal=signum.name):
                process = self.start(
                    h.repo, h.commits["initial"], h.commits["d"],
                    spec={"delay_from": 2})
                end = time.monotonic() + 20
                while not (waiting.exists() and waiting.read_text()):
                    if process.poll() is not None:
                        self.fail("ended before measuring a step:\n"
                                  + self.errors())
                    self.assertLess(time.monotonic(), end,
                                    "never got to measure a step")
                    time.sleep(0.02)
                bench = int(waiting.read_text())
                self.addCleanup(self.stop_bench, bench)

                # Only to the process the user launched, not to its group.
                process.send_signal(signum)
                result = self.finish(process)

                self.assertEqual(expected, result.code, result.err)
                end = time.monotonic() + 5
                while self.alive(bench) and time.monotonic() < end:
                    time.sleep(0.02)
                self.assertFalse(self.alive(bench), "the benchmark still runs")
                self.assertNothingLeft()
                self.assertNobodyBlamed(result, h)

    def test_hangup_already_ignored_does_not_stop_the_search(self):
        h = self.long_history()
        waiting = pathlib.Path(f"{self.log}.waiting")
        process = self.start(
            h.repo, h.commits["initial"], h.commits["d"],
            spec={"delay_from": 2, "delay_seconds": 1},
            hangup=signal.SIG_IGN)
        end = time.monotonic() + 20
        while not (waiting.exists() and waiting.read_text()):
            self.assertIsNone(process.poll(), "ended before measuring a step")
            self.assertLess(time.monotonic(), end, "never got to measure a step")
            time.sleep(0.02)

        # As when closing the terminal: it reaches the search and its bench.
        process.send_signal(signal.SIGHUP)
        with contextlib.suppress(ProcessLookupError):
            os.kill(int(waiting.read_text()), signal.SIGHUP)
        result = self.finish(process)

        self.assertCulprit(result, h, "costly")

    def stop_bench(self, pid):
        """Kill the fake benchmark PID if the search left it running."""
        with contextlib.suppress(OSError):
            command = pathlib.Path(f"/proc/{pid}/cmdline").read_bytes()
            if os.fsencode(FAKE.name) in command:
                os.kill(pid, signal.SIGKILL)


if __name__ == "__main__":
    unittest.main()
