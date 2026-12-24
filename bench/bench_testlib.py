# Copyright (C) 2026 Hector Orellana
# SPDX-License-Identifier: GPL-3.0-or-later
"""Shared helpers of the benchmark tests."""
import hashlib
import io
import os
import pathlib
import re
import subprocess
import tarfile
import tempfile

BENCH_DIR = pathlib.Path(__file__).resolve().parent
ROOT = BENCH_DIR.parent

# Temporary repos neither read the user's configuration nor sign anything.
GIT_ENV = {
    "GIT_CONFIG_GLOBAL": "/dev/null",
    "GIT_CONFIG_SYSTEM": "/dev/null",
    "GIT_AUTHOR_NAME": "bench",
    "GIT_AUTHOR_EMAIL": "bench@example.invalid",
    "GIT_COMMITTER_NAME": "bench",
    "GIT_COMMITTER_EMAIL": "bench@example.invalid",
}


def git(repo, *args):
    """The output of `git ARGS' in REPO."""
    return subprocess.run(
        ["git", "-C", str(repo), *args], check=True, capture_output=True,
        text=True, timeout=30, env={**os.environ, **GIT_ENV}).stdout


def write_files(directory, files):
    for name, text in files.items():
        (pathlib.Path(directory) / name).write_text(text, encoding="utf-8")


def make_repo(directory, files):
    """Create in DIRECTORY a repo with FILES committed, and return it."""
    directory = pathlib.Path(directory)
    directory.mkdir()
    write_files(directory, files)
    git(directory, "init", "-q")
    git(directory, "add", "-A")
    git(directory, "commit", "-qm", "initial")
    return directory


def tree_fingerprint(directory):
    """A fingerprint of the contents of every file in DIRECTORY."""
    directory = pathlib.Path(directory)
    digest = hashlib.sha256()
    for path in sorted(directory.rglob("*")):
        if path.is_file():
            digest.update(os.fsencode(path.relative_to(directory)) + b"\0")
            digest.update(path.read_bytes() + b"\0")
    return digest.hexdigest()


def commit_fingerprint(repo, commit):
    """The fingerprint of the tree of commit COMMIT of REPO."""
    archive = subprocess.run(
        ["git", "-C", str(repo), "archive", "--format=tar", commit],
        check=True, capture_output=True, timeout=30,
        env={**os.environ, **GIT_ENV}).stdout
    with tempfile.TemporaryDirectory(prefix="cmbh-") as directory:
        with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
            tar.extractall(directory, filter="data")
        return tree_fingerprint(directory)


def table(text):
    """The Markdown table of TEXT as (header, rows), lists of cells."""
    lines = [line.strip() for line in text.splitlines()
             if line.strip().startswith("|")]
    cells = [[c.strip() for c in line.strip("|").split("|")] for line in lines]
    cells = [c for c in cells
             if not all(re.fullmatch(r":?-+:?", x) for x in c)]
    return (cells[0], cells[1:]) if cells else ([], [])


def rows_by_scenario(text):
    """The rows of the table of TEXT, by the name in the first cell."""
    return {row[0].strip("*` "): row for row in table(text)[1]}


def column(header, word):
    """The index of the only column whose header contains WORD."""
    found = [i for i, cell in enumerate(header) if word in cell.lower()]
    if len(found) != 1:
        raise AssertionError(
            f"expected one column with '{word}' in the header: {header}")
    return found[0]


def numbers(text):
    return [float(n.replace(",", "."))
            for n in re.findall(r"[+-]?\d+(?:[.,]\d+)?", text)]
