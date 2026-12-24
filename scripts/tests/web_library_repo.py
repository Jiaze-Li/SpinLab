"""Finds the private SpinLab-Web-Library checkout for the phone tests, which only read it.

It is expected next to the main checkout. A Git worktree lives elsewhere, so its main checkout decides.
"""
import subprocess
from pathlib import Path


def web_library_repo(root: Path) -> Path:
    beside = root.parent / "SpinLab-Web-Library"
    if beside.exists():
        return beside
    git = subprocess.run(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
                         cwd=root, capture_output=True, text=True)
    main = Path(git.stdout.strip()).parent if git.returncode == 0 else root
    return main.parent / "SpinLab-Web-Library"
