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
def _rules_book(directory: Path, treatments: list[dict]) -> Path:
    directory.mkdir(parents=True, exist_ok=True)
    (directory / "library_import_rules.json").write_text(
        json.dumps({"registry": {"labOptions": ["LabA"], "growthMaterialOptions": ["SRO"]}}), encoding="utf-8"
    )
    (directory / "sample_identification.json").write_text(
        json.dumps({
            "sampleId": {"matches": [{"type": "starts-with", "value": "PN"}]},
            "substrate": {"treatments": treatments, "materials": [{"displayName": "STO"}], "orientations": [{"displayName": "001"}]},
        }), encoding="utf-8"
    )
    return directory
from test_web_library_publish_guards import _export, _make_library, _write_json  # noqa: E402

A, B = fixture.TOPIC_A, fixture.TOPIC_B
GIT_ENV = {**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "t",
           "GIT_COMMITTER_EMAIL": "t@example.com", "GIT_TERMINAL_PROMPT": "0"}


def git(*args: str, cwd: Path | str, check: bool = True) -> str:
    result = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True, env=GIT_ENV)
    if check and result.returncode != 0:
        raise AssertionError(f"git {args}: {result.stderr}")
    return result.stdout


class _HTTPServer(http.server.ThreadingHTTPServer):
    # Chrome opens 6+ concurrent connections for CSS/JS/data; Python's default backlog (5) can reset them.
    request_queue_size = 64
    daemon_threads = True

    def handle_error(self, request: object, client_address: object) -> None:
        _, exc, _ = sys.exc_info()
        if isinstance(exc, (BrokenPipeError, ConnectionResetError)):
            return
        super().handle_error(request, client_address)


class Site:
    """A local web server over a folder that the remote's post-receive hook keeps equal to its branch."""

    def __init__(self, folder: Path) -> None:
        self.folder = folder
        self.override: dict[str, bytes] = {}
        self.requests: list[str] = []
        outer = self

        class Handler(http.server.SimpleHTTPRequestHandler):
            def do_GET(self) -> None:  # noqa: N802
                path = self.path.split("?")[0]
                outer.requests.append(path)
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

        self.server = _HTTPServer(("127.0.0.1", 0), partial(Handler, directory=str(folder)))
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
                verify: float = 0.0, web: Path | None = None, extra_args: list[str] | None = None) -> dict:
        # The post-receive hook deploys synchronously. Probe once (including real Chrome):
        # the JSON-only fixture cannot gain missing PNGs by waiting. Retry cases pass their own budget.
        cmd = [sys.executable, str(SCRIPTS / "publish_research_topics.py"), "--web-repo", str(web or self.web),
               "--remote", remote or str(self.remote), "--branch", branch, "--site", site or self.site.url, "--topic", topic,
               "--stage", str(stage), "--work-dir", str(self.work), "--verify-seconds", str(verify), "--verify-interval", "0.3"]
        if extra_args:
            cmd.extend(extra_args)
        result = subprocess.run(cmd, capture_output=True, text=True, timeout=240, env=GIT_ENV)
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


def test_an_update_that_only_the_index_entry_names_is_refused_before_anything_is_written(tmp_path: Path) -> None:
    import publish_research_topics as publisher

    index = tmp_path / publisher.RESEARCH / "index.json"
    index.parent.mkdir(parents=True)
    index.write_text('{"schema": "spinlab.research-index/v1", "topics": []}', encoding="utf-8")
    before = index.read_bytes()
    staged = {"topic.json": b'{"updateIDs":["A"]}', "updates/A/update.json": b"{}"}
    good = {"id": "T", "latestUpdateID": "A", "updates": [{"id": "A"}]}
    leaked = {"id": "B", "summary": "LOCAL_ONLY_MARKER"}
    cases = [
        (staged, {**good, "latestUpdateID": "B", "updates": [{"id": "A"}, leaked]}),
        (staged, {**good, "updates": [{"id": "A"}, leaked]}),
        (staged, {**good, "latestUpdateID": "B"}),
        ({**staged, "topic.json": b'{"updateIDs":["A","B"]}'}, good),
        ({**staged, "updates/B/update.json": b"{}"}, good),
        ({"topic.json": b'{"updateIDs":["A","B"]}', **{k: v for k, v in staged.items() if k != "topic.json"}},
         {**good, "latestUpdateID": "B", "updates": [{"id": "A"}, leaked]}),
        (staged, {**good, "id": "other"}),
        (staged, {"id": "T"}),
    ]
    for files, entry in cases:
        with pytest.raises(publisher.Stop) as stopped:
            publisher.build_topic(tmp_path, "T", files, entry)
        assert stopped.value.state == "refused"
        assert index.read_bytes() == before and not (index.parent / "T").exists()
    publisher.build_topic(tmp_path, "T", staged, good)
    assert [t["id"] for t in json.loads(index.read_text(encoding="utf-8"))["topics"]] == ["T"]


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
    from test_web_library_publish_guards import _seed_exported_data
    _seed_exported_data(library, world.web / "public")
    return subprocess.run(
        ["bash", str(SCRIPTS / "publish_web_library.sh"), "--skip-data-export", "--library-root", str(library),
         "--web-repo", str(world.web), "--rules-book-dir", os.environ["SPINLAB_RULES_BOOK_DIR"]],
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
            text = page_check.dump_dom(chrome, url, profile)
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


# --- #711: reproduction, standalone page upgrade, no downgrade, and online readability cases --------------------

def test_reproduction_verify_page_alone_misses_missing_or_home_topics_html(tmp_path: Path) -> None:
    """Acceptance 1: verify_page only checks update.json, so missing topics.html or a home page passes it."""
    import publish_research_topics as prt  # noqa: E402

    folder = tmp_path / "site"
    u = folder / "research" / "top_1" / "updates" / "upd_1"
    u.mkdir(parents=True)
    payload = b'{"schema":"spinlab.research-update/v1","id":"upd_1","title":"T","summary":"S","figures":[]}'
    (u / "update.json").write_bytes(payload)
    site = Site(folder)
    try:
        ok_missing, _ = prt.verify_page(site.url, "top_1", "upd_1", payload, 0.5, 0.1)
        assert ok_missing is True, "reproduction: old verify_page passes even when topics.html is missing"
        readable_missing, why_missing, _, _ = prt.verify_page_readable(site.url, "top_1", "upd_1", payload, 0.5, 0.1)
        assert readable_missing == "notReadable" and "404" in why_missing

        (folder / "topics.html").write_text("<html><body><div id='sample-list'>Library</div></body></html>", encoding="utf-8")
        ok_home, _ = prt.verify_page(site.url, "top_1", "upd_1", payload, 0.5, 0.1)
        assert ok_home is True, "reproduction: old verify_page passes even when topics.html serves the home page"
        readable_home, why_home, _, _ = prt.verify_page_readable(site.url, "top_1", "upd_1", payload, 0.5, 0.1)
        assert readable_home == "notReadable" and "topics-root" in why_home
    finally:
        site.close()


def _commit_and_push_web(world: World, message: str) -> None:
    git("add", "-A", cwd=world.web)
    git("commit", "-q", "-m", message, cwd=world.web)
    git("push", "-q", "origin", "main", cwd=world.web)


ONE_PIXEL = bytes.fromhex(
    "89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c489"
    "0000000a49444154789c63000100000500010d0a2db40000000049454e44ae426082"
)


def _stage_with_real_png(world: World, topic: str, update_id: str, featured: bool = True) -> Path:
    """Create a stage folder with a tiny valid 1x1 PNG key figure."""
    stage = world.stage(topic)
    update_path = stage / topic / "updates" / update_id / "update.json"
    update = json.loads(update_path.read_text(encoding="utf-8"))
    fig_rel = "figures/key.png"
    fig_path = stage / topic / "updates" / update_id / fig_rel
    fig_path.parent.mkdir(parents=True, exist_ok=True)
    fig_path.write_bytes(ONE_PIXEL)
    update["figures"] = [{
        "id": "fig_key",
        "kind": "loopOverlay",
        "sampleUID": "smp_pn01",
        "caption": "Synthetic key figure",
        "image": fig_rel,
        "width": 1,
        "height": 1,
        "featured": featured,
        "view": "processed",
    }]
    update_path.write_text(json.dumps(update, indent=2), encoding="utf-8")
    return stage


def test_standalone_page_upgrade_missing_and_legacy_touches_only_page_files(world: World) -> None:
    """Acceptances 2 & 3: missing or legacy topics.html is upgraded alone without touching data/index/phone write-back or existing sw.js/_headers."""
    from web_library_export.templates import RESEARCH_PAGE_FILES  # noqa: E402

    # Remove topics.html and topics.js; plant sentinel files in index.html, data/, phone write-back, sw.js and _headers.
    (world.web / "public" / "topics.html").unlink()
    (world.web / "public" / "topics.js").unlink()
    index_before = (world.web / "public" / "index.html").read_text(encoding="utf-8")
    sw_before = (world.web / "public" / "sw.js").read_text(encoding="utf-8")
    headers_before = (world.web / "public" / "_headers").read_text(encoding="utf-8")
    (world.web / "public" / "data" / "sentinel.json").write_text('{"keep":true}', encoding="utf-8")
    (world.web / "functions" / "api").mkdir(parents=True, exist_ok=True)
    (world.web / "functions" / "api" / "ops.js").write_text("// phone write-back", encoding="utf-8")
    _commit_and_push_web(world, "Simulate site missing research pages")

    before_data = world.remote_text("public/data/sentinel.json")
    before_ops = world.remote_text("functions/api/ops.js")
    before_head = world.remote_head()

    result = world.publish(B, world.stage(B))
    assert result["state"] == "pageVerified", result
    assert result["pageUpgrade"]["state"] == "upgraded", result["pageUpgrade"]
    assert "public/topics.html" in result["pageUpgrade"]["changedFiles"]
    assert "public/topics.js" in result["pageUpgrade"]["changedFiles"]
    assert "public/sw.js" not in result["pageUpgrade"]["changedFiles"]
    assert "public/_headers" not in result["pageUpgrade"]["changedFiles"]
    assert "public/topics.html" not in result["pageFilesBefore"]
    assert "public/topics.html" in result["pageFilesAfter"]
    changed = git("diff", "--name-only", before_head, world.remote_head(), cwd=world.remote).split()
    allowed = {f"public/{name}" for name in RESEARCH_PAGE_FILES}
    for path in changed:
        assert path in allowed or path == "public/research/index.json" or path.startswith(f"public/research/{B}/"), path
    assert world.remote_text("public/index.html") == index_before
    assert world.remote_text("public/sw.js") == sw_before
    assert world.remote_text("public/_headers") == headers_before
    assert world.remote_text("public/data/sentinel.json") == before_data
    assert world.remote_text("functions/api/ops.js") == before_ops
    assert result["checkedWhere"]["realPhone"] == "notVerified"
    if page_check.find_chrome() and shutil.which("node"):
        assert result["checkedWhere"]["isolatedSite"] == "checked"
    else:
        assert result["checkedWhere"]["isolatedSite"] == "notRun"


def test_page_check_finds_node_with_the_path_of_an_app_opened_from_the_dock(tmp_path, monkeypatch) -> None:
    import publish_research_topics as publish

    on_path, fallback = tmp_path / "path", tmp_path / "homebrew"
    for folder in (on_path, fallback):
        folder.mkdir()
    monkeypatch.setenv("PATH", str(on_path))
    monkeypatch.setattr(publish, "NODE_FALLBACK_DIRS", (str(fallback),))
    monkeypatch.setattr(publish, "_probe_topics_html", lambda site, access=None: ("ok", ""))
    monkeypatch.setattr(publish, "_extract_key_figure_paths", lambda *args: (False, []))

    assert publish.find_node() is None
    status, reason, _, ran_chrome = publish.verify_page_readable("http://127.0.0.1:1", "top_a", "upd_a", b"{}", 0, 1)
    assert (status, ran_chrome) == ("notVerified", False) and "node is not available" in reason

    def install(folder: Path) -> str:
        node = folder / "node"
        node.write_text("#!/bin/sh\necho '{\"status\": \"readable\"}'\n")
        node.chmod(0o755)
        return str(node)

    installed = install(fallback)
    assert publish.find_node() == installed
    status, _, _, ran_chrome = publish.verify_page_readable("http://127.0.0.1:1", "top_a", "upd_a", b"{}", 0, 1)
    assert (status, ran_chrome) == ("readable", True)
    assert install(on_path) == publish.find_node()


def test_research_page_version_and_template_digest_stay_in_sync() -> None:
    """Guard against changing research web page templates without updating RESEARCH_PAGE_VERSION / digest."""
    from web_library_export.templates import (  # noqa: E402
        RESEARCH_PAGE_FILES,
        RESEARCH_PAGE_TEMPLATE_DIGEST,
        RESEARCH_PAGE_VERSION,
        parse_research_page_version,
        web_library_template_dir,
    )

    template_dir = web_library_template_dir()
    meta_version = parse_research_page_version((template_dir / "topics.html").read_text(encoding="utf-8"))
    assert meta_version == RESEARCH_PAGE_VERSION, (
        f"Resources/WebLibraryTemplate/topics.html declares spinlab-research-page-version={meta_version}, "
        f"but scripts/web_library_export/templates.py has RESEARCH_PAGE_VERSION={RESEARCH_PAGE_VERSION}. "
        "Keep both equal."
    )
    digest = hashlib.sha256()
    for name in sorted(RESEARCH_PAGE_FILES):
        digest.update(name.encode("utf-8") + b"\0")
        digest.update((template_dir / name).read_bytes() + b"\0")
    actual = digest.hexdigest()
    assert actual == RESEARCH_PAGE_TEMPLATE_DIGEST, (
        f"Research page template files changed (digest {actual} != recorded {RESEARCH_PAGE_TEMPLATE_DIGEST}). "
        "If the change is breaking or adds a required capability, raise RESEARCH_PAGE_VERSION in "
        "scripts/web_library_export/templates.py AND <meta name='spinlab-research-page-version'> in "
        "Resources/WebLibraryTemplate/topics.html, then update RESEARCH_PAGE_TEMPLATE_DIGEST. "
        "If non-breaking, verify compatibility and update RESEARCH_PAGE_TEMPLATE_DIGEST."
    )


def test_page_upgrade_preserves_existing_sw_js_and_headers_and_writes_missing(world: World) -> None:
    """Existing sw.js and _headers are never overwritten by a topic publish; missing ones are created."""
    old_sw = '// pre-topic sw\nconst CACHE_NAME = "spinlab-shell-old";\n'
    old_headers = "/*\n  X-Old: 1\n"
    (world.web / "public" / "topics.html").unlink()
    (world.web / "public" / "sw.js").write_text(old_sw, encoding="utf-8")
    (world.web / "public" / "_headers").write_text(old_headers, encoding="utf-8")
    _commit_and_push_web(world, "Pre-topic sw.js and _headers")
    res = world.publish(B, world.stage(B))
    assert res["pageUpgrade"]["state"] == "upgraded"
    assert world.remote_text("public/sw.js") == old_sw
    assert world.remote_text("public/_headers") == old_headers
    assert "public/sw.js" not in res["changedFiles"]
    assert "public/_headers" not in res["changedFiles"]

    # When sw.js and _headers are absent entirely, they are created.
    git("pull", "-q", "--ff-only", "origin", "main", cwd=world.web)
    (world.web / "public" / "sw.js").unlink()
    (world.web / "public" / "_headers").unlink()
    _commit_and_push_web(world, "Remove sw.js and _headers")
    res_missing = world.publish(A, world.stage(A, upto=1))
    assert res_missing["pageUpgrade"]["state"] == "upgraded"
    assert "public/sw.js" in res_missing["changedFiles"]
    assert "public/_headers" in res_missing["changedFiles"]


@pytest.mark.skipif(page_check.find_chrome() is None or shutil.which("node") is None, reason="NOT RUN: no headless browser or node")
def test_verify_research_page_fails_when_expect_figures_has_no_img(tmp_path: Path) -> None:
    """A page with expectFigures=true and no rendered <img> must be notReadable even if the PNG is fetchable."""
    folder = tmp_path / "site"
    fig = folder / "research" / "top_1" / "updates" / "upd_1" / "figures" / "key.png"
    fig.parent.mkdir(parents=True)
    fig.write_bytes(ONE_PIXEL)
    (folder / "topics.html").write_text(
        '<html><body><main id="topics-root" data-state="ready"><h1>Update Title</h1><p>No img here</p></main></body></html>',
        encoding="utf-8",
    )
    site = Site(folder)
    try:
        spec = tmp_path / "spec.json"
        spec.write_text(json.dumps({
            "site": site.url,
            "topicID": "top_1",
            "updateID": "upd_1",
            "title": "Update Title",
            "summary": "No img here",
            "expectFigures": True,
            "keyFigurePaths": ["research/top_1/updates/upd_1/figures/key.png"],
            "timeoutMs": 6000,
        }), encoding="utf-8")
        out = subprocess.run(
            [shutil.which("node"), str(SCRIPTS / "verify_research_page.mjs"), str(spec)],
            capture_output=True, text=True, timeout=30,
        )
        parsed = json.loads(out.stdout.strip().splitlines()[-1])
        assert parsed["status"] == "notReadable", parsed
        assert "no <img>" in parsed["reason"], parsed
    finally:
        site.close()


@pytest.mark.skipif(page_check.find_chrome() is None or shutil.which("node") is None, reason="NOT RUN: no headless browser or node")
@pytest.mark.parametrize(("figure", "status"), [("key.png", "readable"), ("gone.png", "notReadable")])
def test_a_figure_folded_away_before_it_loads_is_still_checked(tmp_path: Path, figure: str, status: str) -> None:
    """A lazy figure in a closed section never loads by itself: a good one was reported as broken (#789)."""
    folder = tmp_path / "site"
    fig = folder / "research" / "top_1" / "updates" / "upd_1" / "figures" / "key.png"
    fig.parent.mkdir(parents=True)
    fig.write_bytes(ONE_PIXEL)
    (folder / "topics.html").write_text(
        '<html><body><main id="topics-root" data-state="ready"><h1>Update Title</h1><details><summary>Standard plots</summary>'
        f'<img loading="lazy" src="./research/top_1/updates/upd_1/figures/{figure}"></details></main></body></html>',
        encoding="utf-8",
    )
    site = Site(folder)
    try:
        spec = tmp_path / "spec.json"
        spec.write_text(json.dumps({"site": site.url, "topicID": "top_1", "updateID": "upd_1", "title": "Update Title", "summary": "",
                                    "expectFigures": True, "keyFigurePaths": [], "timeoutMs": 6000}), encoding="utf-8")
        out = subprocess.run([shutil.which("node"), str(SCRIPTS / "verify_research_page.mjs"), str(spec)],
                             capture_output=True, text=True, timeout=60)
        parsed = json.loads(out.stdout.strip().splitlines()[-1])
        assert parsed["checks"]["updatePage"]["status"] == status, parsed
    finally:
        site.close()


def _check_page_with_chrome(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, script: str) -> tuple[str, str]:
    """(status, reason) of the page check of a good page when Chrome is replaced by a shell script."""
    import publish_research_topics as publish

    folder = tmp_path / "site"
    folder.mkdir()
    (folder / "topics.html").write_text(
        '<html><body><main id="topics-root" data-state="ready"><h1>Update Title</h1></main><script src="topics.js"></script></body></html>',
        encoding="utf-8")
    (folder / "topics.js").write_text("", encoding="utf-8")
    chrome = tmp_path / "chrome"
    chrome.write_text("#!/bin/sh\n" + script)
    chrome.chmod(0o755)
    monkeypatch.setenv("SPINLAB_CHROME", str(chrome))
    site = Site(folder)
    try:
        payload = json.dumps({"title": "Update Title", "summary": ""}).encode()
        # The app tests leave the page check no more time than this; a started check still gets its own limit.
        status, reason, _, _ = publish.verify_page_readable(site.url, "top_1", "upd_1", payload, 1, 0.1)
        return status, reason
    finally:
        site.close()


@pytest.mark.skipif(page_check.find_chrome() is None or shutil.which("node") is None, reason="NOT RUN: no headless browser or node")
def test_a_chrome_that_needs_more_than_five_seconds_to_start_still_checks_the_page(tmp_path, monkeypatch) -> None:
    """A busy Mac left a published update unverified because Chrome got only 5 s to start (#900)."""
    real = page_check.find_chrome()
    status, reason = _check_page_with_chrome(tmp_path, monkeypatch, f"sleep 7\nexec '{real}' \"$@\"\n")
    assert (status, reason) == ("readable", "")


@pytest.mark.skipif(shutil.which("node") is None, reason="NOT RUN: no node")
def test_a_chrome_that_does_not_start_is_not_verified_and_says_why(tmp_path, monkeypatch) -> None:
    status, reason = _check_page_with_chrome(tmp_path, monkeypatch, "echo 'no usable display' >&2\nexit 7\n")
    assert status == "notVerified"
    assert "did not start" in reason and "code 7" in reason and "no usable display" in reason


def test_topic_publish_upgrades_existing_v1_navigation(world: World) -> None:
    from web_library_export.templates import RESEARCH_PAGE_VERSION

    page = world.web / "public" / "topics.html"
    page.write_text(page.read_text().replace(f'page-version" content="{RESEARCH_PAGE_VERSION}"',
                                             'page-version" content="1"'))
    (page.parent / "site-nav.js").write_text("// old navigation")
    _commit_and_push_web(world, "Complete v1 site")
    before = world.remote_text("public/data/library.json")
    result = world.publish(B, world.stage(B))
    assert result["pageUpgrade"]["state"] == "upgraded"
    assert result["pageUpgrade"]["siteVersion"] == 1
    assert "view=library" in world.remote_text("public/site-nav.js")
    assert world.remote_text("public/data/library.json") == before


def test_no_downgrade_when_site_has_newer_pages(world: World) -> None:
    """Acceptance 3: an older SpinLab never replaces pages whose version meta is higher."""
    from web_library_export.templates import RESEARCH_PAGE_VERSION

    newer_html = (world.web / "public" / "topics.html").read_text(encoding="utf-8").replace(
        f'content="{RESEARCH_PAGE_VERSION}"', 'content="99"', 1
    )
    assert 'content="99"' in newer_html
    (world.web / "public" / "topics.html").write_text(newer_html, encoding="utf-8")
    _commit_and_push_web(world, "Simulate newer research pages")
    result = world.publish(B, world.stage(B))
    assert result["pageUpgrade"]["state"] == "skippedNewer", result["pageUpgrade"]
    assert result["pageUpgrade"]["siteVersion"] == 99
    assert result["pageUpgrade"]["changedFiles"] == []
    assert world.remote_text("public/topics.html") == newer_html


def test_skip_page_upgrade_states_outside_scope_gap(world: World) -> None:
    """Acceptance 2: when page upgrade is disallowed, missing pages are not written and the gap is stated."""
    (world.web / "public" / "topics.html").unlink()
    _commit_and_push_web(world, "Remove topics.html")
    result = world.publish(B, world.stage(B), extra_args=["--skip-page-upgrade"], verify=1.0)
    assert result["pageUpgrade"]["state"] == "outsideScope", result["pageUpgrade"]
    assert "public/topics.html" not in world.remote_files()
    assert result["pageReadable"] == "notReadable"


def test_page_readability_cases_sign_in_cache_blank_missing_script_missing_figure_zero_figure_slow_and_repeat(world: World) -> None:
    """Acceptance 6: cover sign-in page, old cache, blank page, missing script, missing key figure, zero-figure, slow deploy, timeout+repeat."""
    def make_zero_figure(dest: Path) -> None:
        up = dest / "updates" / fixture.UPD_B1 / "update.json"
        data = json.loads(up.read_text(encoding="utf-8"))
        data["figures"] = []
        up.write_text(json.dumps(data, indent=2), encoding="utf-8")

    stage_zero = world.stage(B, mutate=make_zero_figure)
    res_zero = world.publish(B, stage_zero, verify=15.0)
    assert res_zero["state"] == "pageVerified", res_zero
    if page_check.find_chrome() and shutil.which("node"):
        assert res_zero["pageReadable"] == "readable", res_zero
        assert res_zero["checkedWhere"]["localRendering"] == "checked"
    assert res_zero["checkedWhere"]["realPhone"] == "notVerified"

    # 1. Sign-in page (HTTP 401 on topics.html) -> notVerified, never bypassed.
    class StatusSite:
        def __init__(self, folder: Path) -> None:
            self.folder = folder
            self.status_override: dict[str, tuple[int, bytes, str]] = {}
            self.sequence: dict[str, list[tuple[int, bytes, str]]] = {}
            outer = self

            class Handler(http.server.SimpleHTTPRequestHandler):
                def do_GET(self) -> None:  # noqa: N802
                    path = self.path.split("?")[0]
                    if path in outer.sequence and outer.sequence[path]:
                        code, body, ctype = outer.sequence[path].pop(0)
                        self.send_response(code)
                        self.send_header("Content-Type", ctype)
                        self.send_header("Cache-Control", "no-store")
                        self.end_headers()
                        self.wfile.write(body)
                        return
                    if path in outer.status_override:
                        code, body, ctype = outer.status_override[path]
                        self.send_response(code)
                        self.send_header("Content-Type", ctype)
                        self.send_header("Cache-Control", "no-store")
                        self.end_headers()
                        self.wfile.write(body)
                        return
                    super().do_GET()

                def log_message(self, *args: object) -> None:
                    pass

            self.server = _HTTPServer(("127.0.0.1", 0), partial(Handler, directory=str(folder)))
            self.url = f"http://127.0.0.1:{self.server.server_address[1]}/"
            threading.Thread(target=self.server.serve_forever, daemon=True).start()

        def close(self) -> None:
            self.server.shutdown()
            self.server.server_close()

    custom = StatusSite(world.deploy / "public")
    try:
        # 1. Sign-in / access control (401) -> notVerified, and Chrome never ran so isolatedSite is notRun
        custom.status_override["/topics.html"] = (401, b"<html><title>Sign in</title></html>", "text/html")
        r_signin = world.publish(B, stage_zero, site=custom.url, verify=2.0)
        assert r_signin["state"] == "pageVerified" and r_signin["changed"] is False
        assert r_signin["pageReadable"] == "notVerified" and "401" in (r_signin.get("reason") or "")
        assert r_signin["checkedWhere"]["localRendering"] == "notRun"
        assert r_signin["checkedWhere"]["isolatedSite"] == "notRun"

        # 2. Old cache (stale update.json) -> pushed, notVerified
        upd_path = f"/research/{B}/updates/{fixture.UPD_B1}/update.json"
        custom.status_override.clear()
        custom.status_override[upd_path] = (200, b'{"old": true}', "application/json")
        r_cache = world.publish(B, stage_zero, site=custom.url, verify=0.8)
        assert r_cache["state"] == "pushed" and r_cache["pageReadable"] == "notVerified" and r_cache["changed"] is False
        assert r_cache["checkedWhere"]["isolatedSite"] == "notRun"

        # 3. Right JSON with a blank topics.html -> pageVerified, notReadable
        custom.status_override.clear()
        custom.status_override["/topics.html"] = (200, b"", "text/html")
        r_blank = world.publish(B, stage_zero, site=custom.url, verify=0.8)
        assert r_blank["state"] == "pageVerified" and r_blank["pageReadable"] == "notReadable" and r_blank["changed"] is False
        assert r_blank["checkedWhere"]["isolatedSite"] == "notRun"

        # 4. Missing script (topics.js returns 404) -> pageVerified, notReadable (when Chrome available)
        if page_check.find_chrome() and shutil.which("node"):
            custom.status_override.clear()
            custom.status_override["/topics.js"] = (404, b"missing", "application/javascript")
            r_script = world.publish(B, stage_zero, site=custom.url, verify=10.0)
            assert r_script["state"] == "pageVerified" and r_script["changed"] is False
            assert r_script["pageReadable"] == "notReadable", r_script
            assert r_script["checkedWhere"]["isolatedSite"] == "checked"

            # 5. Missing key figure (404) -> pageVerified, notReadable
            stage_fig = _stage_with_real_png(world, A, fixture.UPD_A1, featured=True)
            stage_a_only = world.stage(A, upto=1)
            fig_bytes = (stage_fig / A / "updates" / fixture.UPD_A1 / "figures" / "key.png").read_bytes()
            upd_a_json = json.loads((stage_fig / A / "updates" / fixture.UPD_A1 / "update.json").read_text(encoding="utf-8"))
            (stage_a_only / A / "updates" / fixture.UPD_A1 / "update.json").write_text(json.dumps(upd_a_json), encoding="utf-8")
            (stage_a_only / A / "updates" / fixture.UPD_A1 / "figures").mkdir(parents=True, exist_ok=True)
            (stage_a_only / A / "updates" / fixture.UPD_A1 / "figures" / "key.png").write_bytes(fig_bytes)
            assert world.publish(A, stage_a_only, verify=15.0)["pageReadable"] == "readable"
            custom.status_override.clear()
            custom.status_override[f"/research/{A}/updates/{fixture.UPD_A1}/figures/key.png"] = (404, b"missing", "text/plain")
            r_fig = world.publish(A, stage_a_only, site=custom.url, verify=10.0)
            assert r_fig["state"] == "pageVerified" and r_fig["changed"] is False
            assert r_fig["pageReadable"] == "notReadable", r_fig

            # 7. Slow deployment: first 2 requests to update.json return 404, then succeeds
            real_bytes = (stage_zero / B / "updates" / fixture.UPD_B1 / "update.json").read_bytes()
            custom.status_override.clear()
            custom.sequence[upd_path] = [
                (404, b"not deployed yet", "text/plain"),
                (200, b'{"old": true}', "application/json"),
                (200, real_bytes, "application/json"),
            ]
            r_slow = world.publish(B, stage_zero, site=custom.url, verify=15.0)
            assert r_slow["state"] == "pageVerified" and r_slow["pageReadable"] == "readable" and r_slow["changed"] is False, r_slow

            # 8. Timeout then repeat through normal publish: no new commit, no second update, transitions to readable
            head_before = world.remote_head()
            custom.status_override.clear()
            custom.sequence[upd_path] = [
                (404, b"slow", "text/plain"),
                (404, b"slow", "text/plain"),
                (404, b"slow", "text/plain"),
            ]
            r_timeout = world.publish(B, stage_zero, site=custom.url, verify=0.4)
            assert r_timeout["state"] == "pushed" and r_timeout["changed"] is False
            custom.sequence.clear()
            r_repeat = world.publish(B, stage_zero, site=custom.url, verify=15.0)
            assert r_repeat["state"] == "pageVerified" and r_repeat["pageReadable"] == "readable"
            assert r_repeat["changed"] is False and world.remote_head() == head_before
    finally:
        custom.close()


def test_private_verification_only(world: World, monkeypatch: pytest.MonkeyPatch) -> None:
    """A local TLS server stands in for Access. Only a matching pair may read any file."""
    import ssl
    import urllib.error
    import urllib.request
    import publish_research_topics as publisher

    stage = _stage_with_real_png(world, B, fixture.UPD_B1)
    world.publish(B, stage)
    head = world.remote_head()
    public = world.deploy / "public"
    outside = world.site.url + "outside-origin"
    with (public / "topics.html").open("a") as html:
        html.write(f'<img src="{outside}">')
    cert, key = world.root / "test.crt", world.root / "test.key"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                    "-subj", "/CN=localhost", "-addext", "subjectAltName=IP:127.0.0.1",
                    "-out", str(cert), "-keyout", str(key)], capture_output=True, check=True)
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(cert, key)
    trusted = ssl.create_default_context(cafile=str(cert))
    monkeypatch.setattr(ssl, "create_default_context", lambda **_: trusted)
    monkeypatch.setenv("NODE_EXTRA_CA_CERTS", str(cert))
    token = {"id": "synthetic.client.id", "secret": "synthetic.secret.value"}
    requests = []
    denied = {}

    class Protected(http.server.SimpleHTTPRequestHandler):
        def do_GET(self):
            path = self.path.split("?")[0]
            valid = (self.headers.get("CF-Access-Client-Id") == token["id"] and
                     self.headers.get("CF-Access-Client-Secret") == token["secret"])
            if path == "/topics" and "?spinlab-check=" in self.path:
                valid = (valid and self.headers.get("User-Agent") == "spinlab-publish-check"
                         and self.headers.get("Cache-Control") == "no-cache")
            requests.append((path, valid))
            if path in denied or not valid:
                self.send_response(denied.get(path, 403))
                self.send_header("Location", world.site.url + "must-not-follow")
                self.end_headers()
                return
            if path == "/topics.html":
                self.send_response(308)
                self.send_header("Location", self.path.replace("/topics.html", "/topics", 1))
                self.end_headers()
                return
            if path == "/topics":
                self.path = "/topics.html"
            super().do_GET()

        def log_message(self, *args):
            pass

    server = _HTTPServer(("127.0.0.1", 0), partial(Protected, directory=str(public)))
    server.socket = tls.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    origin = f"https://127.0.0.1:{server.server_port}"
    args = type("Args", (), dict(site=origin, access=dict(token, site=origin), topic=B, stage=stage,
                                  verify_only=fixture.UPD_B1, verify_seconds=0, verify_interval=0.1))
    run_helper = publisher._run_page_check_helper

    def inspect_command(cmd, input_text, timeout):
        assert token["secret"] not in str(cmd)
        assert token["id"] not in str(cmd)
        assert token["secret"] not in Path(cmd[2]).read_text()
        result = run_helper(cmd, input_text, timeout)
        assert token["secret"] not in result.stdout + result.stderr
        return result

    monkeypatch.setattr(publisher, "_run_page_check_helper", inspect_command)
    try:
        with pytest.raises(urllib.error.HTTPError) as exc:
            urllib.request.urlopen(origin + "/topics.html", context=trusted)
        assert exc.value.code == 403
        requests.clear()
        result = publisher.run(args)
        assert result["pageReadable"] == "readable", result
        assert result["pageCheck"] == {"updatePage": "readable", "topicPage": "readable"}
        assert all(valid for _, valid in requests)
        assert requests.count(("/topics", True)) >= 3
        assert any(path.endswith("key.png") for path, _ in requests)
        assert result["changed"] is False
        with monkeypatch.context() as context:
            context.setattr(publisher, "_run_page_check_helper", run_helper)
            assert world.remote_head() == head
        assert token["secret"] not in json.dumps(result)
        args.verify_seconds = 30
        for path, status in [(f"/research/{B}/updates/{fixture.UPD_B1}/update.json", 403),
                             ("/topics.html", 302), ("/topics", 403), ("/topics.js", 307)]:
            requests.clear()
            denied.clear()
            denied[path] = status
            result = publisher.run(args)
            assert result["accessDenied"] and result["pageReadable"] == "notVerified", result
            if path == "/topics":
                assert "HTML check: HTTP 403 on canonical page" in result["reason"]
            elif path == "/topics.html":
                assert "Blocked external redirect (HTTP 302)" in result["reason"]
            elif path == "/topics.js":
                assert "Browser check" in result["reason"]
            assert sum(p == path for p, _ in requests) == 1
            assert token["secret"] not in json.dumps(result)
        assert "/must-not-follow" not in world.site.requests
        assert "/outside-origin" not in world.site.requests
    finally:
        server.shutdown()
        server.server_close()


def test_verify_page_readable_timeout_cleans_up_chrome_and_profile(monkeypatch) -> None:
    """A timed-out page check must terminate Chrome and remove its profile directory (#952)."""
    import tempfile
    import time

    import publish_research_topics as prt

    class HangingHandler(http.server.BaseHTTPRequestHandler):
        def do_GET(self) -> None:
            time.sleep(15)

        def log_message(self, *args: object) -> None:
            pass

    server = _HTTPServer(("127.0.0.1", 0), HangingHandler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    monkeypatch.setattr(prt, "_probe_topics_html", lambda site, access=None: ("ok", ""))
    monkeypatch.setattr(prt, "PAGE_CHECK_TIMEOUT_SEC", 4)

    created_profiles: list[Path] = []
    real_mkdtemp = tempfile.mkdtemp

    def track_mkdtemp(*args, **kwargs):
        path = Path(real_mkdtemp(*args, **kwargs))
        if path.name.startswith("spinlab-verify-page-"):
            created_profiles.append(path)
        return str(path)

    monkeypatch.setattr(tempfile, "mkdtemp", track_mkdtemp)
    try:
        status, reason, checks, ran_chrome = prt.verify_page_readable(
            f"http://127.0.0.1:{server.server_port}", "top_timeout", "upd_timeout", b"{}", 0, 1
        )
        assert status == "notVerified"
        assert "did not finish" in reason
        assert checks == {}
        assert ran_chrome is True
        assert created_profiles
        time.sleep(0.3)
        for profile in created_profiles:
            assert not profile.exists(), f"leftover profile directory: {profile}"
            ps = subprocess.run(["ps", "-eo", "pid,args"], capture_output=True, text=True, check=True).stdout
            leftover = [line for line in ps.splitlines() if str(profile) in line and "ps -eo" not in line]
            assert leftover == [], f"leftover Chrome processes: {leftover}"
    finally:
        server.shutdown()
        server.server_close()
