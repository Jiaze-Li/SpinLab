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
import hashlib
import json
import os
import re
import shutil
import signal
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import urllib.parse
from pathlib import Path
from typing import Any

# Runs from inside the signed app bundle: a __pycache__ written there would break its signature.
sys.dont_write_bytecode = True

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from web_library_export.publish_transport import (  # noqa: E402
    Lock,
    MAX_PUSH_ATTEMPTS,
    RESEARCH,
    TransportStop,
    changed_paths,
    check_checkout_target,
    first_line,
    git,
    redact,
    sync_clone,
    target_key,
)

SAFE_ID = re.compile(r"^[A-Za-z0-9_-]+$")
Stop = TransportStop


def read_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def dump(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")


# --- 1. what the checkout says ------------------------------------------------------------------------------------

check_checkout = check_checkout_target


# --- 3. build the topic into the clone ----------------------------------------------------------------------------------

def stage_files(stage_topic: Path) -> dict[str, bytes]:
    files: dict[str, bytes] = {}
    for path in sorted(stage_topic.rglob("*")):
        if path.is_symlink():
            raise Stop("refused", f"The staged topic contains a link ({path.name}); nothing was sent.")
        if path.is_file():
            files[path.relative_to(stage_topic).as_posix()] = path.read_bytes()
    return files


def check_same_updates(topic: str, staged: dict[str, bytes], entry: dict[str, Any]) -> None:
    """topic.json, the staged update folders and the index entry must name exactly the same updates. An update saved while
    the stage was being built was never checked for release, so nothing of it (not even its title) may go out."""
    try:
        listed = json.loads(staged["topic.json"])["updateIDs"]
        indexed = [line["id"] for line in entry["updates"]]
        latest = entry.get("latestUpdateID")
    except (KeyError, TypeError, ValueError, AttributeError):
        raise Stop("refused", "The staged topic or its index entry cannot be read. Nothing was sent.")
    folders = {rel.split("/")[1] for rel in staged if rel.startswith("updates/")}
    problems: list[str] = []
    if not isinstance(listed, list) or not listed:
        problems.append("topic.json lists no updates")
    else:
        if entry.get("id") != topic:
            problems.append("the index entry is for another topic")
        if indexed != listed:
            problems.append("the index entry does not list the same updates as topic.json")
        if latest != listed[-1]:
            problems.append("the index entry names another latest update than topic.json")
        if folders != set(listed):
            problems.append("the staged update folders are not the updates in topic.json")
    if problems:
        raise Stop("refused", "The staged topic and its index entry do not agree, so an unchecked update could go out. "
                   "Nothing was sent; run the command again.", problems)


def build_topic(repo: Path, topic: str, staged: dict[str, bytes], entry: dict[str, Any]) -> None:
    check_same_updates(topic, staged, entry)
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
                was, now = read_json(target), json.loads(data)
                if all(was.get(key) == now.get(key) for key in ("datasets", "screenings")):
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


def commit_topic(repo: Path, branch: str, topic: str) -> tuple[str | None, list[str]]:
    """Commit what was built; (None, []) when there is nothing new. Checks the real commit before anyone pushes it."""
    git(repo, "add", "-A", "--", RESEARCH)
    stray = [p for _, p in changed_paths(repo, "--cached") if not allowed_path(p, topic)]
    leftovers = git(repo, "status", "--porcelain", "-z").stdout.split("\0")
    outside = [x[3:] for x in leftovers if x and not allowed_path(x[3:], topic)]
    if stray or outside:
        raise Stop("refused", "The commit would contain files other than this topic; nothing was sent.", sorted(set(stray + outside)))
    staged_paths = [p for _, p in changed_paths(repo, "--cached")]
    if not staged_paths:
        return None, []
    summary = f"Publish research topic {topic}"
    body = "Only public/research/ changes."
    git(repo, "commit", "--quiet", "-m", summary, "-m", body)
    base = f"refs/remotes/origin/{branch}"
    commit = git(repo, "rev-parse", "HEAD").stdout.strip()
    paths = changed_paths(repo, base, "HEAD")
    count = git(repo, "rev-list", "--count", f"{base}..HEAD").stdout.strip()
    parent = git(repo, "rev-parse", "HEAD^").stdout.strip()
    if parent != git(repo, "rev-parse", base).stdout.strip() or count != "1" or any(not allowed_path(p, topic) for _, p in paths):
        raise Stop("refused", "The commit does not only add this topic; nothing was sent.", [p for _, p in paths])
    before = json.loads(git(repo, "show", f"{base}:{RESEARCH}/index.json", check=False).stdout or '{"topics": []}')
    after = read_json(repo / RESEARCH / "index.json")
    ids = lambda value: [t.get("id") for t in value.get("topics", [])]  # noqa: E731
    if set(ids(after)) != set(ids(before)) | {topic}:
        raise Stop("refused", "The index would drop or add a topic other than this one; nothing was sent.")
    return commit, sorted(p for _, p in paths)


# --- 5. the page --------------------------------------------------------------------------------------------------

class AccessDenied(Exception):
    """Never include server-supplied text or request headers in this error."""


class PageRedirect(urllib.request.HTTPRedirectHandler):
    # Python 3.9 does not register 308 as a redirect.
    http_error_308 = urllib.request.HTTPRedirectHandler.http_error_302

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        # Pages canonicalizes /topics.html to /topics. Only this exact same-origin
        # rewrite can inherit the credentials, never an Access login redirect.
        source = urllib.parse.urlsplit(req.full_url)
        if source.path == "/topics.html" and source._replace(path="/topics").geturl() == newurl:
            # Keep the HTML probe identity. urllib otherwise substitutes its default user agent.
            target = urllib.request.Request(newurl)
            for key, value in req.header_items():
                if key.lower() in ("user-agent", "cache-control", "cf-access-client-id", "cf-access-client-secret"):
                    target.add_unredirected_header(key, value)
            return target
        destination = urllib.parse.urlsplit(newurl)
        category = "same-origin" if (destination.scheme, destination.netloc) == (source.scheme, source.netloc) else "external"
        raise AccessDenied(f"Blocked {category} redirect (HTTP {code}).")


def _open(request, access):
    if access is None:
        return urllib.request.urlopen(request, timeout=10)
    origin = access["site"]
    if not origin.startswith("https://") or not request.full_url.startswith(origin + "/"):
        raise AccessDenied()
    for name, value in [("Id", access["id"]), ("Secret", access["secret"])]:
        if not re.fullmatch(r"[!-~]+", value):
            raise AccessDenied()
        request.add_unredirected_header("CF-Access-Client-" + name, value)
    # Some macOS Python installations have no default CA bundle.
    context = ssl.create_default_context(cafile="/etc/ssl/cert.pem" if sys.platform == "darwin" else None)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), PageRedirect(),
                                         urllib.request.HTTPSHandler(context=context))
    try:
        return opener.open(request, timeout=10)
    except urllib.error.HTTPError as error:
        if 300 <= error.code < 400 or error.code in (401, 403):
            route = "canonical page" if urllib.parse.urlsplit(error.url).path == "/topics" else "original request"
            raise AccessDenied(f"HTTP {error.code} on {route}.") from None
        raise


def verify_page(site: str, topic: str, update: str, expected: bytes, seconds: float, interval: float, access=None) -> tuple[bool, str]:
    """Check whether the live site serves this update's update.json with the exact SHA-256 digest."""
    url = f"{site.rstrip('/')}/research/{topic}/updates/{update}/update.json"
    want = hashlib.sha256(expected).hexdigest()
    end = time.monotonic() + seconds
    reason = "not asked yet"
    n = 0
    while True:
        n += 1
        request = urllib.request.Request(f"{url}?spinlab-check={n}-{int(time.time())}", headers={"Cache-Control": "no-cache", "User-Agent": "spinlab-publish-check"})
        try:
            with _open(request, access) as response:
                body = response.read(64 * 1024 * 1024)
            if hashlib.sha256(body).hexdigest() == want:
                return True, ""
            if body.lstrip()[:1] == b"<" and re.search(br"sign[ -]?in|cloudflare access|type=.password", body, re.I):
                raise AccessDenied()
            reason = ("the site answered with a web page (a sign-in or error page), not the update"
                      if body.lstrip()[:1] == b"<" else "the site still serves an older or different copy of the update")
        except urllib.error.HTTPError as error:
            if error.code in (401, 403):
                raise AccessDenied() from None
            else:
                reason = f"the site answered HTTP {error.code} for the update"
        except (urllib.error.URLError, OSError, ValueError) as error:
            reason = "The protected site could not be reached." if access else f"the site could not be reached ({redact(str(getattr(error, 'reason', error)))})"
        if time.monotonic() + interval > end:
            return False, reason
        time.sleep(interval)


def _extract_key_figure_paths(topic: str, update: str, update_json: dict[str, Any]) -> tuple[bool, list[str]]:
    """Return (expect_figures, key_figure_paths) for an update.

    Key figures are those marked `featured: true` (matching topics-news.js). An update with no
    figures at all returns (False, []). An update with figures but none marked featured still
    expects rendered figures in the update view.
    """
    figures = update_json.get("figures")
    if not isinstance(figures, list) or not figures:
        return False, []
    featured: list[str] = []
    for fig in figures:
        if not isinstance(fig, dict):
            continue
        img = fig.get("image")
        if fig.get("featured") and isinstance(img, str) and img and not img.startswith(("/", "\\")) and ".." not in img.split("/"):
            featured.append(f"research/{topic}/updates/{update}/{img}")
    return True, featured


def _probe_topics_html(site: str, access=None) -> tuple[str, str]:
    """Quick HTTP probe of topics.html before invoking headless Chrome.

    Returns ("ok", ""), ("notVerified", reason), or ("notReadable", reason).
    """
    url = f"{site.rstrip('/')}/topics.html"
    request = urllib.request.Request(
        f"{url}?spinlab-check={int(time.time())}",
        headers={"Cache-Control": "no-cache", "User-Agent": "spinlab-publish-check"},
    )
    try:
        with _open(request, access) as response:
            html = response.read(4 * 1024 * 1024).decode("utf-8", errors="replace")
    except AccessDenied as error:
        raise AccessDenied(f"HTML check: {error}") from None
    except urllib.error.HTTPError as error:
        if error.code in (401, 403):
            return "notVerified", f"the site requires sign-in or blocks access (HTTP {error.code})"
        if error.code == 404:
            return "notReadable", "topics.html answered HTTP 404 (run a whole-site publish to install the web page templates)"
        return "notReadable", f"topics.html answered HTTP {error.code}"
    except (urllib.error.URLError, OSError, ValueError) as error:
        return "notVerified", "The protected page could not be reached." if access else f"topics.html could not be reached ({redact(str(getattr(error, 'reason', error)))})"
    if not html.strip():
        return "notReadable", "topics.html is blank"
    if 'id="topics-root"' not in html and "id='topics-root'" not in html:
        if re.search(r'type=["\']password["\']|sign[\s-]?in|log[\s-]?in|cloudflare access', html, re.IGNORECASE):
            return "notVerified", "topics.html answered with a sign-in page"
        return "notReadable", "topics.html answered with a wrong or home page (missing #topics-root)"
    if "topics.js" not in html:
        return "notReadable", "topics.html does not load topics.js"
    return "ok", ""


# An app opened from the Finder or the Dock has a PATH without these folders.
NODE_FALLBACK_DIRS = ("/opt/homebrew/bin", "/usr/local/bin")
PAGE_CHECK_TIMEOUT_SEC = 90  # Chrome's start (at most 30 s, start_chrome.mjs) and two pages; the helper itself stops 10 s earlier


def _run_page_check_helper(cmd: list[str], input_text: str, timeout: float) -> subprocess.CompletedProcess[str]:
    """Run verify_research_page.mjs in its own session so a timeout ends Chrome too (#952)."""
    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        start_new_session=True,
    )
    try:
        stdout, stderr = proc.communicate(input=input_text, timeout=timeout)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        try:
            proc.communicate(timeout=2)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            proc.communicate()
        raise subprocess.TimeoutExpired(cmd, timeout)
    return subprocess.CompletedProcess(cmd, proc.returncode, stdout, stderr)


def find_node() -> str | None:
    """node from PATH, else from the usual install folders."""
    return shutil.which("node") or shutil.which("node", path=os.pathsep.join(NODE_FALLBACK_DIRS))


def verify_page_readable(
    site: str,
    topic: str,
    update: str,
    update_bytes: bytes,
    seconds: float,
    interval: float,
    access=None,
) -> tuple[str, str, dict[str, Any], bool]:
    """Verify the rendered topic and update pages and key figures online (#711).

    Returns (page_readable_status, reason, page_check_details, ran_chrome).
    Statuses: "readable", "notReadable", "notVerified".
    """
    try:
        update_json = json.loads(update_bytes.decode("utf-8"))
    except (ValueError, UnicodeDecodeError):
        return "notReadable", "the staged update.json could not be parsed", {}, False
    expect_figures, key_figure_paths = _extract_key_figure_paths(topic, update, update_json)
    end = time.monotonic() + max(0.0, seconds)
    last_status = "notVerified"
    last_reason = "not checked yet"
    last_checks: dict[str, Any] = {}
    ran_chrome = False
    helper = SCRIPT_DIR / "verify_research_page.mjs"
    node = find_node()

    while True:
        probe_status, probe_reason = _probe_topics_html(site, access)
        if probe_status != "ok":
            last_status, last_reason, last_checks = probe_status, probe_reason, {"topicsHtml": probe_status}
            if probe_status == "notVerified" and (
                "sign-in" in probe_reason.lower() or "HTTP 401" in probe_reason or "HTTP 403" in probe_reason
            ):
                raise AccessDenied(probe_reason)
        elif not node or not helper.is_file():
            return "notVerified", "Headless browser check helper or node is not available on this Mac.", {"topicsHtml": "ok"}, False
        else:
            spec = {
                "site": site,
                "topicID": topic,
                "updateID": update,
                "title": str(update_json.get("title") or ""),
                "summary": str(update_json.get("summary") or ""),
                # The page of a screening result opens with the researcher's question, not with the update's title.
                "headings": [str((update_json.get("screening") or {}).get("question") or "")],
                "expectFigures": expect_figures,
                "keyFigurePaths": key_figure_paths,
                "timeoutMs": 25000,
                "budgetMs": (PAGE_CHECK_TIMEOUT_SEC - 10) * 1000,
            }
            with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8") as tmp:
                spec_path = Path(tmp.name)
                profile_dir = Path(tempfile.mkdtemp(prefix="spinlab-verify-page-"))
                spec["profileDir"] = str(profile_dir)
                json.dump(spec, tmp)
            try:
                ran_chrome = True
                proc = _run_page_check_helper(
                    [node, str(helper), str(spec_path)] + (["--access-stdin"] if access else []),
                    input_text=json.dumps(access) if access else "",
                    timeout=PAGE_CHECK_TIMEOUT_SEC,
                )
                line = (proc.stdout or "").strip().splitlines()
                parsed = json.loads(line[-1]) if line else {}
                if parsed.get("accessDenied"):
                    raise AccessDenied("Browser check.")
                last_status = str(parsed.get("status") or "notVerified")
                last_reason = redact(str(parsed.get("reason") or ""))
                last_checks = parsed.get("checks") or {}
                if last_status == "readable":
                    return "readable", "", last_checks, True
                if last_status == "notVerified":
                    return "notVerified", last_reason, last_checks, True
            except (subprocess.TimeoutExpired, ValueError, OSError) as error:
                last_status = "notVerified"
                last_reason = f"page check did not finish ({redact(str(error))[:200]})"
                last_checks = {}
            finally:
                spec_path.unlink(missing_ok=True)
                shutil.rmtree(profile_dir, ignore_errors=True)
        if time.monotonic() + interval > end:
            return last_status, last_reason, last_checks, ran_chrome
        time.sleep(interval)


def _checked_where(site: str, ran_chrome: bool) -> dict[str, str]:
    is_local = bool(re.match(r"^https?://(127\.0\.0\.1|localhost|\[::1\])(:\d+)?(/|$)", site, re.IGNORECASE))
    return {
        "localRendering": "checked" if ran_chrome else "notRun",
        "isolatedSite": "checked" if (is_local and ran_chrome) else ("notRun" if is_local else "notApplicable"),
        "realPhone": "notVerified",
    }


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
    update_bytes = staged[f"updates/{update}/update.json"]
    result: dict[str, Any] = {
        "topicID": topic,
        "updateID": update,
        "topicLink": f"{args.site.rstrip('/')}/topics.html?topic={topic}",
        "updateLink": f"{args.site.rstrip('/')}/topics.html?topic={topic}&update={update}",
        "pageReadable": "notVerified",
        "changedFiles": [],
    }

    if args.verify_only is not None:
        if args.verify_only != update:
            raise Stop("refused", "The staged update changed before verification.")
        result["changed"] = False
    else:
        _publish(args, topic, staged, entry, result)
    result["state"] = "pushed"
    try:
        return _verify(args, topic, update, update_bytes, result)
    except AccessDenied as denied:
        result["checkedWhere"] = _checked_where(args.site, ran_chrome=False)
        result["accessDenied"] = True
        result["reason"] = "Verification failed: access denied or sign-in required. Check the Cloudflare Access policy and desktop credential before retrying."
        if str(denied):
            result["reason"] += " " + str(denied)
        return result


def _publish(args, topic, staged, entry, result):
    check_checkout(Path(args.web_repo), args.remote, args.branch)
    key = target_key(args.remote, args.branch)
    work = Path(args.work_dir)
    lock = Lock(work / f"lock-{key}", args.lock_seconds)
    try:
        repo = work / f"clone-{key}"
        commit: str | None = None
        for attempt in range(MAX_PUSH_ATTEMPTS):
            online = sync_clone(repo, args.remote, args.branch)
            build_topic(repo, topic, staged, entry)
            commit, committed_files = commit_topic(repo, args.branch, topic)
            if commit is None:
                result["changed"] = False
                result["changedFiles"] = []
                break
            result["changed"] = True
            result["changedFiles"] = committed_files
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


def _verify(args, topic, update, update_bytes, result):
    started = time.monotonic()
    ok, why = verify_page(args.site, topic, update, update_bytes, args.verify_seconds, args.verify_interval, args.access)
    if not ok:
        result["state"] = "pushed"
        result["pageReadable"] = "notVerified"
        result["checkedWhere"] = _checked_where(args.site, ran_chrome=False)
        result["reason"] = f"The commit is on the remote, but the page is not confirmed: {why}. Run the command again later to check."
        return result

    result["state"] = "pageVerified"
    remaining = max(0.0, args.verify_seconds - (time.monotonic() - started))
    readable, read_why, page_checks, ran_chrome = verify_page_readable(
        args.site, topic, update, update_bytes, remaining, args.verify_interval, args.access
    )
    result["pageReadable"] = readable
    result["pageCheck"] = page_checks
    result["checkedWhere"] = _checked_where(args.site, ran_chrome=ran_chrome)
    if readable != "readable" and read_why:
        result["reason"] = f"Online data matches, but page readability is {readable}: {read_why}."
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
    parser.add_argument("--verify-only", metavar="UPDATE")
    parser.add_argument("--access-stdin", action="store_true")
    args = parser.parse_args()
    args.access = None
    if args.access_stdin:
        try:
            args.access = json.load(sys.stdin)
            origin = args.access["site"]
            if not re.fullmatch(r"https://[a-zA-Z0-9.-]+(:[0-9]+)?", origin) or args.site not in (origin, origin + "/"):
                raise ValueError()
        except (KeyError, ValueError, TypeError):
            parser.error("Invalid verification site or credential input")
    if re.match(r"(?i)^https?://[^/]*@", args.remote):
        parser.error("the remote may not contain sign-in details")
    if args.remote.startswith("-") or not re.match(r"^[A-Za-z0-9][A-Za-z0-9._/-]*$", args.branch):
        parser.error("the remote or branch is not a plain value")
    try:
        result = run(args)
    except Stop as stop:
        result = {"topicID": args.topic, "state": stop.state, "reason": redact(stop.reason), "problems": [redact(p) for p in stop.problems]}
    except Exception as error:  # a crash is a result too: nothing is hidden, nothing was force-pushed
        if args.access is not None:
            result = {"topicID": args.topic, "state": "savedLocally", "reason": "Protected verification helper failed."}
        else:
            result = {"topicID": args.topic, "state": "savedLocally", "reason": f"Unexpected problem: {redact(str(error))[:300]}. Run the command again."}
    result.setdefault("schema", "spinlab.research-publish/v1")
    result.setdefault("problems", [])
    result.setdefault("pageReadable", "notVerified")
    print(json.dumps(result, ensure_ascii=False, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
