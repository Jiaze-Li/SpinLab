"""Scoped, recoverable publish of research topics (#666 part F), end to end on local stand-ins only.

The "remote" is a local bare repository, the "site" is a local web server that serves what the remote's branch holds (as a
Pages host would), and the pages are opened in real headless Chrome. No real site, remote or credential is contacted.
"""
from __future__ import annotations

import hashlib
import http.server
import json
import os
import shutil
import subprocess
import sys
import threading
from functools import partial
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "scripts"
sys.path.insert(0, str(SCRIPTS))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import check_web_library_page as page_check  # noqa: E402
import research_topics_fixture as fixture  # noqa: E402
from test_new_sample_form import _rules_book  # noqa: E402
from test_web_library_publish_guards import _export, _make_library, _write_json  # noqa: E402

A, B = fixture.TOPIC_A, fixture.TOPIC_B
GIT_ENV = {**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "t",
           "GIT_COMMITTER_EMAIL": "t@example.com", "GIT_TERMINAL_PROMPT": "0"}


def git(*args: str, cwd: Path | str, check: bool = True) -> str:
    result = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True, env=GIT_ENV)
    if check and result.returncode != 0:
        raise AssertionError(f"git {args}: {result.stderr}")
    return result.stdout


class Site:
    """A local web server over a folder that the remote's post-receive hook keeps equal to its branch."""

    def __init__(self, folder: Path) -> None:
        self.folder = folder
        self.override: dict[str, bytes] = {}
        outer = self

        class Handler(http.server.SimpleHTTPRequestHandler):
            def do_GET(self) -> None:  # noqa: N802
                path = self.path.split("?")[0]
                if path in outer.override:
                    self.send_response(200)
                    self.send_header("Content-Type", "text/html")
                    self.end_headers()
                    self.wfile.write(outer.override[path])
                    return
                super().do_GET()

            def end_headers(self) -> None:
                self.send_header("Cache-Control", "no-store")
                super().end_headers()

            def log_message(self, *args: object) -> None:
                pass

        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, directory=str(folder)))
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}/"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def close(self) -> None:
        self.server.shutdown()
        self.server.server_close()


class World:
    def __init__(self, root: Path, exported: Path) -> None:
        self.root = root
        self.remote = root / "remote.git"
        git("init", "--bare", "-b", "main", str(self.remote), cwd=root)
        self.deploy = root / "deploy"
        self.deploy.mkdir()
        hook = self.remote / "hooks" / "post-receive"
        hook.write_text(f"#!/bin/sh\ngit --work-tree='{self.deploy}' checkout -f main\n", encoding="utf-8")
        hook.chmod(0o755)
        self.web = root / "web"
        git("clone", "-q", str(self.remote), str(self.web), cwd=root)
        git("checkout", "-q", "-B", "main", cwd=self.web)
        shutil.copytree(exported, self.web / "public", ignore=shutil.ignore_patterns("research"))
        git("add", "-A", cwd=self.web)
        git("commit", "-q", "-m", "Seed web snapshot", cwd=self.web)
        git("push", "-q", "-u", "origin", "main", cwd=self.web)
        self.work = root / "work"
        self.site = Site(self.deploy / "public")
        self.src = root / "src"
        fixture.build(self.src, images=False)

    def remote_head(self) -> str:
        return git("rev-parse", "main", cwd=self.remote).strip()

    def remote_files(self) -> set[str]:
        return set(git("ls-tree", "-r", "--name-only", "main", cwd=self.remote).split())

    def remote_text(self, path: str) -> str:
        return git("show", f"main:{path}", cwd=self.remote)

    def stage(self, topic: str, upto: int | None = None, mutate: object = None) -> Path:
        """The folder SpinLab hands over: the topic (with the first `upto` updates), status.json and its index entry."""
        stage = self.root / f"stage-{topic}-{upto}-{len(list(self.root.glob('stage-*')))}"
        src = self.src / "research" / topic
        topic_json = json.loads((src / "topic.json").read_text(encoding="utf-8"))
        ids = topic_json["updateIDs"][:upto]
        dest = stage / topic
        (dest / "updates").mkdir(parents=True)
        topic_json["updateIDs"] = ids
        (dest / "topic.json").write_text(json.dumps(topic_json, indent=2), encoding="utf-8")
        (dest / "status.json").write_text((src / "status.json").read_text(encoding="utf-8"), encoding="utf-8")
        for uid in ids:
            shutil.copytree(src / "updates" / uid, dest / "updates" / uid)
        entry = next(t for t in json.loads((self.src / "research" / "index.json").read_text(encoding="utf-8"))["topics"] if t["id"] == topic)
        entry = {**entry, "updates": [u for u in entry["updates"] if u["id"] in ids], "latestUpdateID": ids[-1]}
        (stage / "index-entry.json").write_text(json.dumps(entry), encoding="utf-8")
        if callable(mutate):
            mutate(dest)
        return stage

    def publish(self, topic: str, stage: Path, *, remote: str | None = None, branch: str = "main", site: str | None = None,
                verify: float = 8.0, web: Path | None = None) -> dict:
        result = subprocess.run(
            [sys.executable, str(SCRIPTS / "publish_research_topics.py"), "--web-repo", str(web or self.web),
             "--remote", remote or str(self.remote), "--branch", branch, "--site", site or self.site.url, "--topic", topic,
             "--stage", str(stage), "--work-dir", str(self.work), "--verify-seconds", str(verify), "--verify-interval", "0.3"],
            capture_output=True, text=True, timeout=240, env=GIT_ENV)
        assert result.returncode == 0, result.stderr
        return json.loads(result.stdout.strip().splitlines()[-1])

    def close(self) -> None:
        self.site.close()


@pytest.fixture(scope="module")
def exported(tmp_path_factory: pytest.TempPathFactory) -> Path:
    path = _rules_book(tmp_path_factory.mktemp("rules_book"), [{"displayName": "o"}])
    os.environ["SPINLAB_RULES_BOOK_DIR"] = str(path)
    work = tmp_path_factory.mktemp("export")
    library = work / "lib"
    _make_library(library)
    out = work / "public"
    _export(library, out)
    yield out
    os.environ.pop("SPINLAB_RULES_BOOK_DIR", None)


@pytest.fixture()
def world(tmp_path: Path, exported: Path):
    w = World(tmp_path, exported)
    yield w
    w.close()


def research_only(world: World, before: str, after: str, topics: set[str]) -> list[str]:
    changed = git("diff", "--name-only", before, after, cwd=world.remote).split()
    assert changed, "the commit changed nothing"
    for path in changed:
        assert path == "public/research/index.json" or any(path.startswith(f"public/research/{t}/") for t in topics), path
    return changed


# --- what is published, and nothing else -------------------------------------------------------------------------

def test_publish_adds_the_topic_under_research_only_and_the_site_serves_it(world: World) -> None:
    before = world.remote_head()
    result = world.publish(B, world.stage(B))
    assert result["state"] == "pageVerified", result
    assert result["topicLink"] == f"{world.site.url}topics.html?topic={B}"
    assert result["updateLink"].endswith(f"topics.html?topic={B}&update={result['updateID']}")
    changed = research_only(world, before, world.remote_head(), {B})
    assert f"public/research/{B}/status.json" in changed and "public/research/index.json" in changed
    index = json.loads(world.remote_text("public/research/index.json"))
    assert [t["id"] for t in index["topics"]] == [B]
    assert git("rev-list", "--count", f"{before}..main", cwd=world.remote).strip() == "1"


def test_nothing_else_goes_along_and_the_checkout_is_untouched(world: World) -> None:
    web = world.web
    (web / "public" / "notes.txt").write_text("uncommitted work", encoding="utf-8")        # uncommitted, tracked later
    (web / "public" / "styles.css").write_text("/* edited */\n", encoding="utf-8")           # modified tracked file
    (web / "staged.txt").write_text("staged", encoding="utf-8")
    git("add", "staged.txt", cwd=web)                                                       # staged
    (web / "unpushed.txt").write_text("not pushed", encoding="utf-8")
    git("add", "unpushed.txt", cwd=web)
    git("commit", "-q", "-m", "Unpushed local commit", "--", "unpushed.txt", cwd=web)       # unpushed commit
    (web / "public" / "research").mkdir(exist_ok=True)
    (web / "public" / "research" / "dirty.json").write_text("{}", encoding="utf-8")         # even a stray file in research/
    snapshot = lambda: (git("status", "--porcelain=v2", "--branch", cwd=web), git("rev-parse", "HEAD", cwd=web),
                        git("diff", cwd=web), git("diff", "--cached", cwd=web), (web / "public" / "notes.txt").read_text())  # noqa: E731
    before_checkout = snapshot()
    before = world.remote_head()
    result = world.publish(B, world.stage(B))
    assert result["state"] == "pageVerified", result
    assert snapshot() == before_checkout, "the web checkout (files, index, commits) was changed"
    research_only(world, before, world.remote_head(), {B})
    assert "unpushed.txt" not in world.remote_files() and "staged.txt" not in world.remote_files()
    assert "public/notes.txt" not in world.remote_files() and "public/research/dirty.json" not in world.remote_files()
    assert "edited" not in world.remote_text("public/styles.css")
    # the unpushed commit is still there to be pushed by whoever owns it
    assert "Unpushed local commit" in git("log", "--oneline", "origin/main..HEAD", cwd=web)


def test_a_second_topic_keeps_the_first_and_never_adds_an_uncovered_one(world: World) -> None:
    assert world.publish(B, world.stage(B))["state"] == "pageVerified"
    assert world.publish(A, world.stage(A, upto=1))["state"] == "pageVerified"
    index = json.loads(world.remote_text("public/research/index.json"))
    assert sorted(t["id"] for t in index["topics"]) == sorted([A, B])
    assert not any(path.startswith("public/research/") and f"/{A}/" not in path and f"/{B}/" not in path and path != "public/research/index.json"
                   for path in world.remote_files())


def test_publishing_the_same_content_again_makes_no_commit_and_no_second_entry(world: World) -> None:
    stage = world.stage(B)
    first = world.publish(B, stage)
    head = world.remote_head()
    again = world.publish(B, stage)
    assert again["state"] == "pageVerified" and again["changed"] is False and first["changed"] is True
    assert world.remote_head() == head
    # a new check time alone is not news either
    status = json.loads((stage / B / "status.json").read_text(encoding="utf-8"))
    status["checkedAt"] = "2030-01-01T00:00:00Z"
    (stage / B / "status.json").write_text(json.dumps(status), encoding="utf-8")
    assert world.publish(B, stage)["changed"] is False
    assert len(json.loads(world.remote_text("public/research/index.json"))["topics"]) == 1


def test_a_new_update_is_added_and_old_update_files_stay_byte_identical(world: World) -> None:
    world.publish(A, world.stage(A, upto=1))
    first_update = fixture.UPD_A1
    path = f"public/research/{A}/updates/{first_update}/update.json"
    old = world.remote_text(path)
    result = world.publish(A, world.stage(A, upto=3))
    assert result["state"] == "pageVerified" and result["updateID"] == json.loads((world.src / "research" / A / "topic.json").read_text())["updateIDs"][2]
    assert world.remote_text(path) == old
    assert len(json.loads(world.remote_text(f"public/research/{A}/topic.json"))["updateIDs"]) == 3
    # an update that is already published may never be rewritten
    def tamper(dest: Path) -> None:
        file = dest / "updates" / first_update / "update.json"
        file.write_text(file.read_text(encoding="utf-8").replace("\"title\"", "\"title \"", 1), encoding="utf-8")
    head = world.remote_head()
    refused = world.publish(A, world.stage(A, upto=3, mutate=tamper))
    assert refused["state"] == "refused" and any("would change" in p for p in refused["problems"])
    assert world.remote_head() == head


def test_a_revised_dataset_is_marked_in_status_at_the_next_publish_and_the_update_is_untouched(world: World) -> None:
    world.publish(B, world.stage(B))
    update_path = f"public/research/{B}/updates/{fixture.UPD_B1}/update.json"
    update_before = world.remote_text(update_path)
    status = json.loads(world.remote_text(f"public/research/{B}/status.json"))
    dataset = next(iter(status["datasets"])) if status["datasets"] else "dst_x"
    status["datasets"][dataset] = {"usedRevisions": [1], "currentRevision": 2, "state": "revised"}
    before = world.remote_head()
    result = world.publish(B, world.stage(B, mutate=lambda dest: (dest / "status.json").write_text(json.dumps(status), encoding="utf-8")))
    assert result["changed"] is True
    assert git("diff", "--name-only", before, world.remote_head(), cwd=world.remote).split() == [f"public/research/{B}/status.json"]
    assert json.loads(world.remote_text(f"public/research/{B}/status.json"))["datasets"][dataset]["state"] == "revised"
    assert world.remote_text(update_path) == update_before


# --- scope ------------------------------------------------------------------------------------------------------

def test_a_remote_or_branch_that_does_not_match_leaves_nothing_the_machine(world: World, tmp_path: Path) -> None:
    head = world.remote_head()
    other = tmp_path / "other.git"
    git("init", "--bare", "-b", "main", str(other), cwd=tmp_path)
    wrong_remote = world.publish(B, world.stage(B), remote=str(other))
    assert wrong_remote["state"] == "localOnly" and "authorized remote" in wrong_remote["reason"]
    wrong_branch = world.publish(B, world.stage(B), branch="release")
    assert wrong_branch["state"] == "localOnly" and "branch" in wrong_branch["reason"]
    assert world.remote_head() == head
    assert not world.work.exists() or not list(world.work.glob("clone-*")), "a mismatch must not even clone"


def test_credentials_in_a_remote_are_never_printed(world: World) -> None:
    git("remote", "set-url", "origin", "https://user:s3cr3t-token@example.invalid/x.git", cwd=world.web)
    result = world.publish(B, world.stage(B))
    assert result["state"] == "localOnly"
    assert "s3cr3t" not in json.dumps(result) and "user:" not in json.dumps(result)


# --- states and recovery ---------------------------------------------------------------------------------------

def test_a_sign_in_page_or_an_old_copy_is_pushed_never_verified(world: World) -> None:
    topic_path = f"/research/{B}/updates/{fixture.UPD_B1}/update.json"
    world.site.override[topic_path] = b"<html><title>Sign in</title></html>"
    signed_in = world.publish(B, world.stage(B), verify=1.0)
    assert signed_in["state"] == "pushed" and "sign-in" in signed_in["reason"]
    world.site.override[topic_path] = b'{"schema": "an old copy"}'
    old = world.publish(B, world.stage(B), verify=1.0)
    assert old["state"] == "pushed" and "older or different" in old["reason"]
    world.site.override.clear()
    assert world.publish(B, world.stage(B))["state"] == "pageVerified"


def test_offline_leaves_a_local_copy_and_the_same_command_finishes_it(world: World, tmp_path: Path) -> None:
    assert world.publish(A, world.stage(A, upto=1))["state"] == "pageVerified"
    head = world.remote_head()
    moved = tmp_path / "remote-away.git"
    world.remote.rename(moved)
    try:
        offline = world.publish(A, world.stage(A, upto=2), verify=1.0)
        assert offline["state"] == "savedLocally" and "Run the command again" in offline["reason"]
    finally:
        moved.rename(world.remote)
    assert world.remote_head() == head
    done = world.publish(A, world.stage(A, upto=2))
    assert done["state"] == "pageVerified"
    assert git("rev-list", "--count", f"{head}..main", cwd=world.remote).strip() == "1"
    assert len(json.loads(world.remote_text(f"public/research/{A}/topic.json"))["updateIDs"]) == 2


def test_a_rejected_push_is_retried_on_the_remote_that_moved_and_a_persistent_rejection_is_savedLocally(world: World) -> None:
    marker = world.root / "rejected-once"
    hook = world.remote / "hooks" / "pre-receive"
    hook.write_text(f"#!/bin/sh\nif [ ! -f '{marker}' ]; then touch '{marker}'; echo 'rejected: fetch first' >&2; exit 1; fi\n", encoding="utf-8")
    hook.chmod(0o755)
    assert world.publish(B, world.stage(B))["state"] == "pageVerified"
    assert marker.exists()
    hook.write_text("#!/bin/sh\necho 'rejected: non-fast-forward' >&2\nexit 1\n", encoding="utf-8")
    head = world.remote_head()
    result = world.publish(A, world.stage(A, upto=1), verify=1.0)
    assert result["state"] == "savedLocally" and "Run the command again" in result["reason"]
    assert world.remote_head() == head
    hook.unlink()
    assert world.publish(A, world.stage(A, upto=1))["state"] == "pageVerified"


def test_an_interrupted_run_is_finished_by_running_it_again(world: World) -> None:
    world.publish(B, world.stage(B))
    clone = next(world.work.glob("clone-*"))
    (clone / "public" / "research" / "index.json").write_text("{half written", encoding="utf-8")
    (clone / "public" / "research" / "stray.txt").write_text("left by a killed run", encoding="utf-8")
    (clone / "public" / "stray2.txt").write_text("left by a killed run", encoding="utf-8")
    scratch = clone.with_name(clone.name + ".tmp")
    scratch.mkdir()
    before = world.remote_head()
    result = world.publish(A, world.stage(A, upto=1))
    assert result["state"] == "pageVerified"
    changed = git("diff", "--name-only", before, world.remote_head(), cwd=world.remote).split()
    assert all("stray" not in p for p in changed)
    assert sorted(t["id"] for t in json.loads(world.remote_text("public/research/index.json"))["topics"]) == sorted([A, B])


def _break_clone_then_publish(world: World, damage: object) -> None:
    world.publish(B, world.stage(B))
    clone = next(world.work.glob("clone-*"))
    damage(clone)
    before = world.remote_head()
    result = world.publish(A, world.stage(A, upto=1))
    assert result["state"] == "pageVerified", result
    assert git("rev-list", "--count", f"{before}..main", cwd=world.remote).strip() == "1"
    assert "git" not in result.get("reason", "").split("(")[0]


def test_a_leftover_index_lock_in_the_private_clone_is_finished_by_one_rerun(world: World) -> None:
    _break_clone_then_publish(world, lambda clone: (clone / ".git" / "index.lock").write_text("", encoding="utf-8"))


def test_a_damaged_index_in_the_private_clone_is_finished_by_one_rerun(world: World) -> None:
    _break_clone_then_publish(world, lambda clone: (clone / ".git" / "index").write_bytes(b"not an index"))


def test_a_clone_that_cannot_be_repaired_gives_a_plain_reason_not_a_git_command(world: World, tmp_path: Path) -> None:
    world.publish(B, world.stage(B))
    clone = next(world.work.glob("clone-*"))
    (clone / ".git" / "index.lock").write_text("", encoding="utf-8")
    moved = tmp_path / "remote-away.git"
    world.remote.rename(moved)
    try:
        offline = world.publish(A, world.stage(A, upto=1), verify=1.0)
    finally:
        moved.rename(world.remote)
    assert offline["state"] == "savedLocally" and "run the command again" in offline["reason"].lower()
    assert "reset" not in offline["reason"] and "returned non-zero" not in offline["reason"]
    assert world.publish(A, world.stage(A, upto=1))["state"] == "pageVerified"


def test_being_offline_does_not_delete_a_good_clone(world: World, tmp_path: Path) -> None:
    world.publish(B, world.stage(B))
    clone = next(world.work.glob("clone-*"))
    (clone / "keep.marker").write_text("x", encoding="utf-8")  # untracked files are cleaned, but the .git must survive
    inode = (clone / ".git").stat().st_ino
    moved = tmp_path / "remote-away.git"
    world.remote.rename(moved)
    try:
        world.publish(A, world.stage(A, upto=1), verify=1.0)
    finally:
        moved.rename(world.remote)
    assert (clone / ".git").stat().st_ino == inode


# --- the whole-Library publish and the topic publish together ------------------------------------------------

def _whole_publish(world: World, library: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["bash", str(SCRIPTS / "publish_web_library.sh"), "--library-root", str(library), "--web-repo", str(world.web),
         "--rules-book-dir", os.environ["SPINLAB_RULES_BOOK_DIR"]],
        capture_output=True, text=True, timeout=600, env={**GIT_ENV, "SPINLAB_PUBLISH_ROOT": str(ROOT)})


def _library_with(world: World, extra: int) -> Path:
    library = world.root / "lib"
    _make_library(library)
    index = json.loads((library / "index" / "library_index.json").read_text(encoding="utf-8"))
    for n in range(extra):
        sid = f"ZZ{n}-a"
        index["batches"].append({"id": f"ZZ{n}", "displayName": f"ZZ{n}", "sampleKeys": [sid]})
        index["samples"].append({"id": sid, "batchId": f"ZZ{n}"})
    _write_json(library / "index" / "library_index.json", index)
    return library


def test_the_whole_publish_works_before_after_and_alongside_a_topic_publish(world: World) -> None:
    library = _library_with(world, 0)
    # before: nothing changed, the whole publish has nothing to send and keeps working
    assert _whole_publish(world, library).returncode == 0
    assert world.publish(B, world.stage(B))["state"] == "pageVerified"
    # after: the checkout is behind the remote (the topic commit), yet the whole publish pushes (merging, never forcing)
    library = _library_with(world, 1)
    whole = _whole_publish(world, library)
    assert whole.returncode == 0, whole.stdout + whole.stderr
    files = world.remote_files()
    assert f"public/research/{B}/topic.json" in files, "the whole publish dropped the topic"
    assert any("ZZ0-a" in world.remote_text(p) for p in files if p.startswith("public/data/") and p.endswith(".json")), "the snapshot was not pushed"
    assert "public/research/index.json" in files
    # and the other way round, at the same moment
    library = _library_with(world, 2)
    results: dict[str, object] = {}
    thread = threading.Thread(target=lambda: results.update(whole=_whole_publish(world, library)))
    thread.start()
    topic = world.publish(A, world.stage(A, upto=1))
    thread.join()
    assert results["whole"].returncode == 0, results["whole"].stdout + results["whole"].stderr  # type: ignore[attr-defined]
    assert topic["state"] in ("pageVerified", "pushed"), topic
    again = world.publish(A, world.stage(A, upto=1))
    assert again["state"] == "pageVerified"
    index = json.loads(world.remote_text("public/research/index.json"))
    assert sorted(t["id"] for t in index["topics"]) == sorted([A, B])
    assert any("ZZ1-a" in world.remote_text(p) for p in world.remote_files() if p.startswith("public/data/") and p.endswith(".json"))
    git("fsck", "--no-progress", cwd=world.remote)


def test_the_whole_publish_leaves_staged_research_files_alone(world: World) -> None:
    library = _library_with(world, 1)
    (world.web / "public" / "research").mkdir(exist_ok=True)
    (world.web / "public" / "research" / "mine.json").write_text("{}", encoding="utf-8")
    git("add", "public/research/mine.json", cwd=world.web)
    refused = _whole_publish(world, library)
    assert refused.returncode == 1 and "staged" in refused.stdout + refused.stderr
    git("reset", "-q", "public/research/mine.json", cwd=world.web)
    assert _whole_publish(world, library).returncode == 0
    assert "public/research/mine.json" not in world.remote_files()


# --- the returned links in real headless Chrome --------------------------------------------------------------------

@pytest.mark.skipif(page_check.find_chrome() is None, reason="NOT RUN: no headless browser")
def test_the_returned_links_open_in_real_chrome(world: World, tmp_path: Path) -> None:
    result = world.publish(A, world.stage(A, upto=2))
    assert result["state"] == "pageVerified"
    chrome = page_check.find_chrome()

    def dom(url: str) -> str:
        # A loaded machine can dump the page before it has drawn: look again a few times, never accept "loading".
        text = ""
        for attempt in range(4):
            profile = tmp_path / f"profile-{attempt}-{hashlib.sha1(url.encode()).hexdigest()[:6]}"
            out = subprocess.run([chrome, "--headless=new", "--disable-gpu", "--no-first-run", f"--user-data-dir={profile}",
                                  "--virtual-time-budget=20000", "--dump-dom", url], capture_output=True, text=True, timeout=120)
            text = out.stdout
            if 'data-state="ready"' in text:
                break
        return text

    topic_dom = dom(result["topicLink"])
    import re
    state = re.search(r'<main[^>]*topics-root[^>]*>.{0,300}', topic_dom, re.S)
    assert 'data-state="ready"' in topic_dom and "AI draft" in topic_dom, state.group(0) if state else topic_dom[-600:]
    update = json.loads(world.remote_text(f"public/research/{A}/updates/{result['updateID']}/update.json"))
    update_dom = dom(result["updateLink"])
    assert 'data-state="ready"' in update_dom and update["title"].split(":")[0][:20] in update_dom.replace("&amp;", "&")
