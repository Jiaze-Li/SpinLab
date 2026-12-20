#!/usr/bin/env python3
"""Publish one research topic to the authorized private Web Library on its own (#666 part F).

SpinLab prepares a stage folder (`<stage>/<topicID>/...` with `topic.json`, `updates/`, `status.json`, and
`<stage>/index-entry.json`) and calls this script. The script never touches the configured web checkout's files, index or
commits: it works in its own private clone of the authorized remote, so uncommitted files, staged files and unpushed
commits in the checkout are neither carried, changed nor lost, and the ordinary whole-Library publish still pushes.

    1. the checkout's remote and branch must equal the authorized ones (read from git config only)
    2. lock the private clone, fetch, reset the clone to the remote branch (the clone holds nothing of its own)
    3. copy the topic in; published update files may not change; index.json gains or replaces this topic only
    4. commit under public/research/ only; check the real commit (paths, one commit on the remote tip); push, never force
    5. ask the site for the update and compare content digests

The answer is one JSON object on stdout: state (localOnly | savedLocally | pushed | pageVerified | refused), reason,
problems, links. Running it again with the same content makes no commit; after an offline, rejected or interrupted run it
finishes the job.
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
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

SAFE_ID = re.compile(r"^[A-Za-z0-9_-]+$")
RESEARCH = "public/research"
MAX_PUSH_ATTEMPTS = 3
GIT_ENV = {
    **os.environ,
    "GIT_TERMINAL_PROMPT": "0",
    "GIT_ASKPASS": "true",
    "GIT_AUTHOR_NAME": "SpinLab",
    "GIT_AUTHOR_EMAIL": "spinlab@localhost",
    "GIT_COMMITTER_NAME": "SpinLab",
    "GIT_COMMITTER_EMAIL": "spinlab@localhost",
}


class Stop(Exception):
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
        raise Stop("savedLocally", f"git {args[0]} did not finish in {timeout} s; run the command again")
    if check and result.returncode != 0:
        raise subprocess.CalledProcessError(result.returncode, command, result.stdout, result.stderr)
    return result


def first_line(error: subprocess.CalledProcessError | str) -> str:
    text = error if isinstance(error, str) else (error.stderr or error.stdout or "")
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    return redact(lines[-1] if lines else "no message")[:300]


def read_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def dump(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")


# --- 1. what the checkout says ------------------------------------------------------------------------------------

def check_checkout(web_repo: Path, remote: str, branch: str) -> None:
    if not (web_repo / ".git").exists():
        raise Stop("localOnly", f"The configured web repository is not a git repository: {web_repo}")
    head = git(web_repo, "symbolic-ref", "--short", "-q", "HEAD", check=False)
    current = head.stdout.strip()
    if not current:
        raise Stop("localOnly", "The configured web repository is not on a branch, so it does not match the authorized branch.")
    if current != branch:
        raise Stop("localOnly", f"The web repository is on branch {current}, but publishing is authorized for {branch}.")
    name = git(web_repo, "config", "--get", f"branch.{current}.remote", check=False).stdout.strip() or "origin"
    url = git(web_repo, "config", "--get", f"remote.{name}.url", check=False).stdout.strip()
    if not url:
        raise Stop("localOnly", f"The web repository has no remote {name}, so it does not match the authorized remote.")
    if url != remote:
        raise Stop("localOnly", f"The web repository's remote ({redact(url)}) is not the authorized remote ({redact(remote)}).")


# --- 2. the private clone ------------------------------------------------------------------------------------------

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
                    raise Stop("savedLocally", "Another publish of research topics is running; run the command again in a moment.")
                time.sleep(0.2)

    def release(self) -> None:
        fcntl.flock(self.handle, fcntl.LOCK_UN)
        self.handle.close()


def fresh_clone(repo: Path, remote: str, branch: str) -> None:
    shutil.rmtree(repo, ignore_errors=True)
    scratch = repo.with_name(repo.name + ".tmp")
    shutil.rmtree(scratch, ignore_errors=True)
    try:
        subprocess.run(["git", "clone", "--quiet", "--branch", branch, "--single-branch", "--", remote, str(scratch)],
                       check=True, capture_output=True, text=True, env=GIT_ENV, timeout=180)
    except subprocess.TimeoutExpired:
        shutil.rmtree(scratch, ignore_errors=True)
        raise Stop("savedLocally", "The remote did not answer in time. Nothing was sent; run the command again.")
    except subprocess.CalledProcessError as error:
        shutil.rmtree(scratch, ignore_errors=True)
        raise Stop("savedLocally", f"The remote could not be reached ({first_line(error)}). Nothing was sent; run the command again when it is reachable.")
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
        raise Stop("savedLocally", f"The private working copy could not be prepared ({first_line(error)}). Nothing was sent; run the command again.")


# --- 3. build the topic into the clone ----------------------------------------------------------------------------------

def stage_files(stage_topic: Path) -> dict[str, bytes]:
    files: dict[str, bytes] = {}
    for path in sorted(stage_topic.rglob("*")):
        if path.is_symlink():
            raise Stop("refused", f"The staged topic contains a link ({path.name}); nothing was sent.")
        if path.is_file():
            files[path.relative_to(stage_topic).as_posix()] = path.read_bytes()
    return files


def build_topic(repo: Path, topic: str, staged: dict[str, bytes], entry: dict[str, Any]) -> None:
    dest = repo / RESEARCH / topic
    problems: list[str] = []
    if dest.exists():
        remote_topic_path = dest / "topic.json"
        if remote_topic_path.exists() and "topic.json" in staged:
            try:
                remote_ids = read_json(remote_topic_path).get("updateIDs", [])
                staged_ids = json.loads(staged["topic.json"]).get("updateIDs", [])
                if not isinstance(remote_ids, list) or not isinstance(staged_ids, list) or staged_ids[: len(remote_ids)] != remote_ids:
                    problems.append("a newer update is already published; an older job will not overwrite it")
            except (ValueError, AttributeError):
                problems.append("the published topic.json could not be read")
        for path in sorted(dest.rglob("*")):
            rel = path.relative_to(dest).as_posix()
            if path.is_file() and rel.startswith("updates/"):
                if rel not in staged:
                    problems.append(f"{rel} is published but missing from the Library copy")
                elif staged[rel] != path.read_bytes():
                    problems.append(f"{rel} is published and would change")
    if problems:
        raise Stop("refused", "A published update may never change or be overwritten by an older job. Nothing was sent.", problems)
    for rel, data in staged.items():
        target = dest / rel
        if rel == "status.json" and target.exists():
            try:
                if read_json(target).get("datasets") == json.loads(data).get("datasets"):
                    continue  # only the check time differs: no new commit for that
            except (ValueError, AttributeError):
                pass
        if target.exists() and target.read_bytes() == data:
            continue
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
    index_path = repo / RESEARCH / "index.json"
    index: dict[str, Any] = {"schema": "spinlab.research-index/v1", "topics": []}
    if index_path.exists():
        try:
            index = read_json(index_path)
            assert isinstance(index.get("topics"), list)
        except (ValueError, AssertionError):
            raise Stop("refused", "The published research/index.json is damaged; nothing was sent. Fix or restore it on the site first.")
    topics = index["topics"]
    for i, existing in enumerate(topics):
        if isinstance(existing, dict) and existing.get("id") == topic:
            if existing != entry:
                topics[i] = entry
            break
    else:
        topics.append(entry)
    if not index_path.exists() or read_json(index_path) != index:
        dump(index_path, index)


def allowed_path(path: str, topic: str) -> bool:
    return path == f"{RESEARCH}/index.json" or path.startswith(f"{RESEARCH}/{topic}/")


def changed_paths(repo: Path, *spec: str) -> list[tuple[str, str]]:
    out = git(repo, "diff", "--name-status", "-z", "--no-renames", *spec).stdout.split("\0")
    out = [x for x in out if x]
    return list(zip(out[0::2], out[1::2]))


def commit_topic(repo: Path, branch: str, topic: str) -> str | None:
    """Commit what was built; None when there is nothing new. Checks the real commit before anyone pushes it."""
    git(repo, "add", "-A", "--", RESEARCH)
    stray = [p for _, p in changed_paths(repo, "--cached") if not allowed_path(p, topic)]
    leftovers = git(repo, "status", "--porcelain", "-z").stdout.split("\0")
    outside = [x[3:] for x in leftovers if x and not allowed_path(x[3:], topic)]
    if stray or outside:
        raise Stop("refused", "The commit would contain files other than this topic; nothing was sent.", sorted(set(stray + outside)))
    if not changed_paths(repo, "--cached"):
        return None
    git(repo, "commit", "--quiet", "-m", f"Publish research topic {topic}", "-m", "Only public/research/ changes.")
    base = f"refs/remotes/origin/{branch}"
    commit = git(repo, "rev-parse", "HEAD").stdout.strip()
    paths = changed_paths(repo, base, "HEAD")
    count = git(repo, "rev-list", "--count", f"{base}..HEAD").stdout.strip()
    parent = git(repo, "rev-parse", "HEAD^").stdout.strip()
    if parent != git(repo, "rev-parse", base).stdout.strip() or count != "1" or any(not allowed_path(p, topic) for _, p in paths):
        raise Stop("refused", "The commit does not only add this topic under public/research/; nothing was sent.", [p for _, p in paths])
    before = json.loads(git(repo, "show", f"{base}:{RESEARCH}/index.json", check=False).stdout or '{"topics": []}')
    after = read_json(repo / RESEARCH / "index.json")
    ids = lambda value: [t.get("id") for t in value.get("topics", [])]  # noqa: E731
    if set(ids(after)) != set(ids(before)) | {topic}:
        raise Stop("refused", "The index would drop or add a topic other than this one; nothing was sent.")
    return commit


# --- 5. the page --------------------------------------------------------------------------------------------------

def verify_page(site: str, topic: str, update: str, expected: bytes, seconds: float, interval: float) -> tuple[bool, str]:
    url = f"{site.rstrip('/')}/research/{topic}/updates/{update}/update.json"
    want = hashlib.sha256(expected).hexdigest()
    end = time.monotonic() + seconds
    reason = "not asked yet"
    n = 0
    while True:
        n += 1
        request = urllib.request.Request(f"{url}?spinlab-check={n}-{int(time.time())}", headers={"Cache-Control": "no-cache", "User-Agent": "spinlab-publish-check"})
        try:
            with urllib.request.urlopen(request, timeout=10) as response:
                body = response.read(64 * 1024 * 1024)
            if hashlib.sha256(body).hexdigest() == want:
                return True, ""
            reason = ("the site answered with a web page (a sign-in or error page), not the update"
                      if body.lstrip()[:1] == b"<" else "the site still serves an older or different copy of the update")
        except urllib.error.HTTPError as error:
            reason = f"the site answered HTTP {error.code} for the update"
        except (urllib.error.URLError, OSError, ValueError) as error:
            reason = f"the site could not be reached ({redact(str(getattr(error, 'reason', error)))})"
        if time.monotonic() + interval > end:
            return False, reason
        time.sleep(interval)


# --- main ---------------------------------------------------------------------------------------------------------

def run(args: argparse.Namespace) -> dict[str, Any]:
    topic = args.topic
    if not SAFE_ID.match(topic):
        raise Stop("refused", "The topic id may use only letters, digits, _ and -.")
    if not re.match(r"^https?://", args.site):
        raise Stop("localOnly", "The authorized site address must start with https:// (or http:// for a local test site).")
    stage = Path(args.stage)
    staged = stage_files(stage / topic)
    entry = read_json(stage / "index-entry.json")
    topic_json = json.loads(staged["topic.json"])
    update = (topic_json.get("updateIDs") or [None])[-1]
    if update is None or f"updates/{update}/update.json" not in staged:
        raise Stop("refused", "The topic has no complete update to publish.")
    result: dict[str, Any] = {"topicID": topic, "updateID": update,
                              "topicLink": f"{args.site.rstrip('/')}/topics.html?topic={topic}",
                              "updateLink": f"{args.site.rstrip('/')}/topics.html?topic={topic}&update={update}"}

    check_checkout(Path(args.web_repo), args.remote, args.branch)
    key = hashlib.sha1(f"{args.remote}\n{args.branch}".encode()).hexdigest()[:12]
    work = Path(args.work_dir)
    lock = Lock(work / f"lock-{key}", args.lock_seconds)
    try:
        repo = work / f"clone-{key}"
        commit: str | None = None
        for attempt in range(MAX_PUSH_ATTEMPTS):
            online = sync_clone(repo, args.remote, args.branch)
            build_topic(repo, topic, staged, entry)
            commit = commit_topic(repo, args.branch, topic)
            if commit is None:
                result["changed"] = False
                break
            result["changed"] = True
            result["commit"] = commit
            pushed = git(repo, "push", "--quiet", "origin", f"HEAD:refs/heads/{args.branch}", timeout=120, check=False)
            if pushed.returncode == 0:
                break
            message = pushed.stderr or pushed.stdout
            moved = re.search(r"rejected|fetch first|non-fast-forward|stale info", message)
            if moved and attempt + 1 < MAX_PUSH_ATTEMPTS:
                continue  # the remote moved: take its new state and build again on top of it
            what = ("The remote moved again and rejected the push" if moved else f"The push failed ({first_line(message)})")
            raise Stop("savedLocally", f"{what}. Nothing is lost; the Library keeps the topic. Run the command again.", [])
        else:
            raise Stop("savedLocally", "The remote kept moving; run the command again.")
        if commit is None and not online:
            result["reason"] = "The remote could not be reached to check; nothing new is needed against what was last seen."
    finally:
        lock.release()

    ok, why = verify_page(args.site, topic, update, staged[f"updates/{update}/update.json"], args.verify_seconds, args.verify_interval)
    result["state"] = "pageVerified" if ok else "pushed"
    if not ok:
        result["reason"] = f"The commit is on the remote, but the page is not confirmed: {why}. Run the command again later to check."
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--web-repo", required=True)
    parser.add_argument("--remote", required=True)
    parser.add_argument("--branch", required=True)
    parser.add_argument("--site", required=True)
    parser.add_argument("--topic", required=True)
    parser.add_argument("--stage", required=True)
    parser.add_argument("--work-dir", required=True)
    parser.add_argument("--verify-seconds", type=float, default=60.0)
    parser.add_argument("--verify-interval", type=float, default=3.0)
    parser.add_argument("--lock-seconds", type=float, default=120.0)
    args = parser.parse_args()
    if re.match(r"(?i)^https?://[^/]*@", args.remote):
        parser.error("the remote may not contain sign-in details")
    if args.remote.startswith("-") or not re.match(r"^[A-Za-z0-9][A-Za-z0-9._/-]*$", args.branch):
        parser.error("the remote or branch is not a plain value")
    try:
        result = run(args)
    except Stop as stop:
        result = {"topicID": args.topic, "state": stop.state, "reason": redact(stop.reason), "problems": [redact(p) for p in stop.problems]}
    except Exception as error:  # a crash is a result too: nothing is hidden, nothing was force-pushed
        result = {"topicID": args.topic, "state": "savedLocally", "reason": f"Unexpected problem: {redact(str(error))[:300]}. Run the command again."}
    result.setdefault("schema", "spinlab.research-publish/v1")
    result.setdefault("problems", [])
    print(json.dumps(result, ensure_ascii=False, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
