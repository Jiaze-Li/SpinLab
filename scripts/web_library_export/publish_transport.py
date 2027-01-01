"""Shared Git transport for publishing both the whole Web Library and research topics.

Both lines share one private clone and one file lock per `(remote, branch)`, never touch the configured
Web Repository checkout's working tree, index or commits, and never force-push.
"""
from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True

SCRIPT_DIR = Path(__file__).resolve().parents[1]
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

RESEARCH = "public/research"
MAX_PUSH_ATTEMPTS = 3
LOCK_SECONDS_DEFAULT = 600.0
SITE_URL = "https://spinlab-web-library.pages.dev"
GIT_ENV = {
    **os.environ,
    "GIT_TERMINAL_PROMPT": "0",
    "GIT_ASKPASS": "true",
    "GIT_AUTHOR_NAME": "SpinLab",
    "GIT_AUTHOR_EMAIL": "spinlab@localhost",
    "GIT_COMMITTER_NAME": "SpinLab",
    "GIT_COMMITTER_EMAIL": "spinlab@localhost",
}

_MOVED_RE = re.compile(r"rejected|fetch first|non-fast-forward|stale info")


class TransportStop(Exception):
    def __init__(self, state: str, reason: str, problems: list[str] | None = None) -> None:
        super().__init__(reason)
        self.state, self.reason, self.problems = state, reason, problems or []


def redact(text: str) -> str:
    """Never print a credential: drop any `user:secret@` part of a URL."""
    return re.sub(r"(?<=://)[^/@\s]+@", "", text or "")


def git(repo: Path, *args: str, timeout: int = 120, check: bool = True) -> subprocess.CompletedProcess[str]:
    command = ["git", "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false", "-C", str(repo), *args]
    try:
        result = subprocess.run(command, capture_output=True, text=True, env=GIT_ENV, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise TransportStop("savedLocally", f"git {args[0]} did not finish in {timeout} s; run the command again")
    if check and result.returncode != 0:
        raise subprocess.CalledProcessError(result.returncode, command, result.stdout, result.stderr)
    return result


def first_line(error: subprocess.CalledProcessError | str) -> str:
    text = error if isinstance(error, str) else (error.stderr or error.stdout or "")
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    return redact(lines[-1] if lines else "no message")[:300]


def target_key(remote: str, branch: str) -> str:
    return hashlib.sha1(f"{remote}\n{branch}".encode()).hexdigest()[:12]


def changed_paths(repo: Path, *spec: str) -> list[tuple[str, str]]:
    out = git(repo, "diff", "--name-status", "-z", "--no-renames", *spec).stdout.split("\0")
    out = [x for x in out if x]
    return list(zip(out[0::2], out[1::2]))


# --- checkout target (read-only git config) ------------------------------------------------------------------------

def read_checkout_target(web_repo: Path) -> tuple[str, str]:
    """Read `(remote_url, branch)` from the configured checkout's git config without modifying it."""
    if not (web_repo / ".git").exists():
        raise TransportStop("localOnly", f"The configured web repository is not a git repository: {web_repo}")
    head = git(web_repo, "symbolic-ref", "--short", "-q", "HEAD", check=False)
    current = head.stdout.strip()
    if not current:
        raise TransportStop("localOnly", "The configured web repository is not on a branch.")
    name = git(web_repo, "config", "--get", f"branch.{current}.remote", check=False).stdout.strip() or "origin"
    url = git(web_repo, "config", "--get", f"remote.{name}.url", check=False).stdout.strip()
    if not url:
        raise TransportStop("localOnly", f"The web repository has no remote {name}.")
    return url, current


def check_checkout_target(web_repo: Path, remote: str, branch: str) -> None:
    if not (web_repo / ".git").exists():
        raise TransportStop("localOnly", f"The configured web repository is not a git repository: {web_repo}")
    head = git(web_repo, "symbolic-ref", "--short", "-q", "HEAD", check=False)
    current = head.stdout.strip()
    if not current:
        raise TransportStop("localOnly", "The configured web repository is not on a branch, so it does not match the authorized branch.")
    if current != branch:
        raise TransportStop("localOnly", f"The web repository is on branch {current}, but publishing is authorized for {branch}.")
    name = git(web_repo, "config", "--get", f"branch.{current}.remote", check=False).stdout.strip() or "origin"
    url = git(web_repo, "config", "--get", f"remote.{name}.url", check=False).stdout.strip()
    if not url:
        raise TransportStop("localOnly", f"The web repository has no remote {name}, so it does not match the authorized remote.")
    if url != remote:
        raise TransportStop("localOnly", f"The web repository's remote ({redact(url)}) is not the authorized remote ({redact(remote)}).")


# --- shared lock and private clone ---------------------------------------------------------------------------------

class Lock:
    def __init__(self, path: Path, seconds: float) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        self.handle = open(path, "a+")
        end = time.monotonic() + seconds
        while True:
            try:
                fcntl.flock(self.handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return
            except OSError:
                if time.monotonic() >= end:
                    self.handle.close()
                    raise TransportStop("savedLocally", "Another publish is running; run the command again in a moment.")
                time.sleep(0.2)

    def release(self) -> None:
        fcntl.flock(self.handle, fcntl.LOCK_UN)
        self.handle.close()


def fresh_clone(repo: Path, remote: str, branch: str) -> None:
    shutil.rmtree(repo, ignore_errors=True)
    scratch = repo.with_name(repo.name + ".tmp")
    shutil.rmtree(scratch, ignore_errors=True)
    try:
        subprocess.run(
            ["git", "clone", "--quiet", "--branch", branch, "--single-branch", "--", remote, str(scratch)],
            check=True, capture_output=True, text=True, env=GIT_ENV, timeout=180,
        )
    except subprocess.TimeoutExpired:
        shutil.rmtree(scratch, ignore_errors=True)
        raise TransportStop("savedLocally", "The remote did not answer in time. Nothing was sent; run the command again.")
    except subprocess.CalledProcessError as error:
        shutil.rmtree(scratch, ignore_errors=True)
        raise TransportStop(
            "savedLocally",
            f"The remote could not be reached ({first_line(error)}). Nothing was sent; run the command again when it is reachable.",
        )
    scratch.rename(repo)


def prepare_clone(repo: Path, remote: str, branch: str) -> bool:
    git(repo, "remote", "set-url", "origin", "--", remote)
    online = git(repo, "fetch", "--quiet", "origin", branch, timeout=90, check=False).returncode == 0
    git(repo, "reset", "--hard", "--quiet", f"refs/remotes/origin/{branch}")
    git(repo, "clean", "-fdxq")
    git(repo, "checkout", "--quiet", "-B", branch, f"refs/remotes/origin/{branch}")
    return online


def sync_clone(repo: Path, remote: str, branch: str) -> bool:
    """Make the private clone equal to the remote branch. Returns False when the remote could not be reached
    (the clone then equals the last state it saw). The clone holds nothing of its own: when preparing it fails for a
    local reason (a leftover lock, a damaged index), it is deleted and cloned once more. Being offline never deletes it."""
    if not (repo / ".git").exists():
        fresh_clone(repo, remote, branch)
    try:
        return prepare_clone(repo, remote, branch)
    except subprocess.CalledProcessError:
        pass
    fresh_clone(repo, remote, branch)
    try:
        return prepare_clone(repo, remote, branch)
    except subprocess.CalledProcessError as error:
        raise TransportStop(
            "savedLocally",
            f"The private working copy could not be prepared ({first_line(error)}). Nothing was sent; run the command again.",
        )


# --- whole-site publish --------------------------------------------------------------------------------------------

def _log_web(message: str) -> None:
    print(f"[publish-web] {message}", flush=True)


def _apply_stage_excluding_research(repo: Path, stage_dir: Path) -> None:
    public_dir = repo / "public"
    public_dir.mkdir(parents=True, exist_ok=True)
    for entry in list(public_dir.iterdir()):
        if entry.name == "research":
            continue
        if entry.is_dir() and not entry.is_symlink():
            shutil.rmtree(entry)
        else:
            entry.unlink()
    for entry in sorted(stage_dir.iterdir()):
        if entry.name == "research":
            continue
        dest = public_dir / entry.name
        if entry.is_dir() and not entry.is_symlink():
            shutil.copytree(entry, dest)
        else:
            shutil.copy2(entry, dest)


def _allowed_site_path(path: str) -> bool:
    return path.startswith("public/") and path != RESEARCH and not path.startswith(f"{RESEARCH}/")


def publish_site(
    web_repo: Path,
    stage_dir: Path,
    work_dir: Path,
    allow_removals: str = "",
    lock_seconds: float = LOCK_SECONDS_DEFAULT,
) -> int:
    import check_web_library_changes as change_check  # noqa: E402

    try:
        remote, branch = read_checkout_target(web_repo)
    except TransportStop as stop:
        _log_web(f"Conflict: {redact(stop.reason)}")
        return 1

    if not stage_dir.is_dir():
        _log_web(f"Missing staged web export directory: {stage_dir}")
        return 1

    key = target_key(remote, branch)
    try:
        lock = Lock(work_dir / f"lock-{key}", lock_seconds)
    except TransportStop as stop:
        _log_web(redact(stop.reason))
        return 1

    try:
        repo = work_dir / f"clone-{key}"
        for attempt in range(MAX_PUSH_ATTEMPTS):
            try:
                online = sync_clone(repo, remote, branch)
            except TransportStop as stop:
                _log_web("Publishing changes from public/ (research topics are published separately and stay out of this commit)...")
                _log_web(f"The remote cannot be reached; nothing was pushed and the next publish will try again. ({redact(stop.reason)})")
                return 1

            _apply_stage_excluding_research(repo, stage_dir)

            if attempt == 0:
                _log_web("Checking web snapshot changes...")

            if not change_check.has_changes(repo):
                print("No web snapshot changes to publish.", flush=True)
                return 0

            held = change_check.held_removals(repo, allow_removals)
            if held is not None:
                print("HELD " + json.dumps(held, ensure_ascii=False), flush=True)
                _log_web("Held: content that is on the web page would disappear; nothing was committed or pushed.")
                return change_check.HELD

            _log_web("Publishing changes from public/ (research topics are published separately and stay out of this commit)...")
            if not online:
                _log_web("The remote cannot be reached; nothing was pushed and the next publish will try again.")
                return 1

            git(repo, "add", "-A", "--", "public", f":(exclude){RESEARCH}")
            staged = [path for _, path in changed_paths(repo, "--cached")]
            disallowed = sorted({path for path in staged if not _allowed_site_path(path)})
            if disallowed:
                _log_web(f"Conflict: staged commit would touch disallowed path(s): {', '.join(disallowed)}")
                return 1
            if not staged:
                print("No web snapshot changes to publish.", flush=True)
                return 0

            git(repo, "commit", "--quiet", "-m", "Update SpinLab web snapshot")
            base = f"refs/remotes/origin/{branch}"
            count = git(repo, "rev-list", "--count", f"{base}..HEAD").stdout.strip()
            parent = git(repo, "rev-parse", "HEAD^").stdout.strip()
            base_sha = git(repo, "rev-parse", base).stdout.strip()
            committed = [path for _, path in changed_paths(repo, base, "HEAD")]
            if parent != base_sha or count != "1" or any(not _allowed_site_path(p) for p in committed):
                _log_web("Conflict: whole-site commit does not only add a single snapshot commit outside public/research/.")
                return 1

            pushed = git(repo, "push", "--quiet", "origin", f"HEAD:refs/heads/{branch}", timeout=120, check=False)
            if pushed.returncode == 0:
                _log_web("Cloudflare Pages will redeploy automatically.")
                _log_web(f"Site: {SITE_URL}")
                return 0

            message = pushed.stderr or pushed.stdout
            if _MOVED_RE.search(message) and attempt + 1 < MAX_PUSH_ATTEMPTS:
                _log_web("The remote has new commits (for example a research topic); retrying on the latest remote state...")
                continue
            if _MOVED_RE.search(message):
                _log_web(f"Push was rejected {attempt + 1} times; nothing was pushed and the next publish will try again.")
                return 1
            _log_web(f"The remote cannot be reached ({first_line(message)}); nothing was pushed and the next publish will try again.")
            return 1

        _log_web("Push was rejected repeatedly; nothing was pushed and the next publish will try again.")
        return 1
    except TransportStop as stop:
        _log_web(f"The remote cannot be reached ({redact(stop.reason)}); nothing was pushed and the next publish will try again.")
        return 1
    finally:
        lock.release()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)
    site = sub.add_parser("publish-site", help="Publish a staged whole-site export via the shared private clone and lock.")
    site.add_argument("--web-repo", required=True)
    site.add_argument("--stage-dir", required=True)
    site.add_argument("--work-dir", required=True)
    site.add_argument("--allow-removals", default="")
    site.add_argument("--lock-seconds", type=float, default=LOCK_SECONDS_DEFAULT)
    args = parser.parse_args(argv)
    if args.command == "publish-site":
        return publish_site(
            web_repo=Path(args.web_repo).expanduser().resolve(),
            stage_dir=Path(args.stage_dir).expanduser().resolve(),
            work_dir=Path(args.work_dir).expanduser().resolve(),
            allow_removals=args.allow_removals,
            lock_seconds=args.lock_seconds,
        )
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
