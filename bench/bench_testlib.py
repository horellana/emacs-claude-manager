"""Utilidades comunes de los tests del banco."""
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

# Los repos temporales no leen la configuración del usuario ni firman nada.
GIT_ENV = {
    "GIT_CONFIG_GLOBAL": "/dev/null",
    "GIT_CONFIG_SYSTEM": "/dev/null",
    "GIT_AUTHOR_NAME": "banco",
    "GIT_AUTHOR_EMAIL": "banco@example.invalid",
    "GIT_COMMITTER_NAME": "banco",
    "GIT_COMMITTER_EMAIL": "banco@example.invalid",
}


def git(repo, *args):
    """La salida de `git ARGS' en REPO."""
    return subprocess.run(
        ["git", "-C", str(repo), *args], check=True, capture_output=True,
        text=True, timeout=30, env={**os.environ, **GIT_ENV}).stdout


def write_files(directory, files):
    for name, text in files.items():
        (pathlib.Path(directory) / name).write_text(text, encoding="utf-8")


def make_repo(directory, files):
    """Crea en DIRECTORY un repo con FILES ya en un commit y lo devuelve."""
    directory = pathlib.Path(directory)
    directory.mkdir()
    write_files(directory, files)
    git(directory, "init", "-q")
    git(directory, "add", "-A")
    git(directory, "commit", "-qm", "inicial")
    return directory


def tree_fingerprint(directory):
    """Una huella del contenido de todos los archivos de DIRECTORY."""
    directory = pathlib.Path(directory)
    digest = hashlib.sha256()
    for path in sorted(directory.rglob("*")):
        if path.is_file():
            digest.update(os.fsencode(path.relative_to(directory)) + b"\0")
            digest.update(path.read_bytes() + b"\0")
    return digest.hexdigest()


def commit_fingerprint(repo, commit):
    """La huella del árbol del commit COMMIT de REPO."""
    archive = subprocess.run(
        ["git", "-C", str(repo), "archive", "--format=tar", commit],
        check=True, capture_output=True, timeout=30,
        env={**os.environ, **GIT_ENV}).stdout
    with tempfile.TemporaryDirectory(prefix="cmbh-") as directory:
        with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
            tar.extractall(directory, filter="data")
        return tree_fingerprint(directory)


def table(text):
    """La tabla Markdown de TEXT como (cabecera, filas), listas de celdas."""
    lines = [line.strip() for line in text.splitlines()
             if line.strip().startswith("|")]
    cells = [[c.strip() for c in line.strip("|").split("|")] for line in lines]
    cells = [c for c in cells
             if not all(re.fullmatch(r":?-+:?", x) for x in c)]
    return (cells[0], cells[1:]) if cells else ([], [])


def rows_by_scenario(text):
    """Las filas de la tabla de TEXT, por el nombre de la primera celda."""
    return {row[0].strip("*` "): row for row in table(text)[1]}


def column(header, word):
    """El índice de la única columna cuya cabecera contiene WORD."""
    found = [i for i, cell in enumerate(header) if word in cell.lower()]
    if len(found) != 1:
        raise AssertionError(
            f"se esperaba una columna con «{word}» en la cabecera: {header}")
    return found[0]


def numbers(text):
    return [float(n.replace(",", "."))
            for n in re.findall(r"[+-]?\d+(?:[.,]\d+)?", text)]
