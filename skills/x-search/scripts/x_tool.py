#!/usr/bin/env python3
"""Standalone CLI for searching X/Twitter and reading posts without API keys."""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
from typing import Any
import urllib.error
import urllib.parse
import urllib.request

FXTWITTER_BASE = "https://api.fxtwitter.com"
FXTWITTER_UA = "x-search/1.0"
CHROME_UA = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/147.0.0.0 Safari/537.36"
)
DEFAULT_PROFILE = Path.home() / ".local" / "share" / "x-search" / "profile"
MAX_HYDRATE_WORKERS = 6

STATUS_URL_RE = re.compile(
    r"(?:https?://)?(?:www\.|mobile\.)?"
    r"(?:x\.com|twitter\.com|fxtwitter\.com|fixupx\.com|vxtwitter\.com)"
    r"/(?:[^/\s]+/status|i/web/status)/(\d+)",
    re.IGNORECASE,
)
HANDLE_URL_RE = re.compile(
    r"(?:https?://)?(?:www\.|mobile\.)?(?:x\.com|twitter\.com)/([A-Za-z0-9_]{1,30})(?:[/?#]|$)",
    re.IGNORECASE,
)
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")

STARTPAGE_EXTRACT_JS = r"""JSON.stringify({
  title: document.title || "",
  url: location.href || "",
  textHead: document.body ? document.body.innerText.replace(/\s+/g, " ").slice(0, 400) : "",
  ids: [...new Set([...document.querySelectorAll("a[href]")].map(a => {
    const m = a.href.match(/(?:x\.com|twitter\.com)\/([A-Za-z0-9_]+)\/status\/(\d+)/i);
    return m ? { handle: m[1], id: m[2], url: "https://x.com/" + m[1] + "/status/" + m[2] } : null;
  }).filter(Boolean).map(x => JSON.stringify(x)))].map(s => JSON.parse(s))
})"""

X_SEARCH_EXTRACT_JS = r"""JSON.stringify({
  title: document.title || "",
  url: location.href || "",
  textHead: document.body ? document.body.innerText.replace(/\s+/g, " ").slice(0, 400) : "",
  ids: [...new Set([...document.querySelectorAll('article a[href*="/status/"]')].map(a => {
    const m = a.href.match(/(?:x\.com|twitter\.com)\/([A-Za-z0-9_]+)\/status\/(\d+)/i);
    return m ? { handle: m[1], id: m[2], url: "https://x.com/" + m[1] + "/status/" + m[2] } : null;
  }).filter(Boolean).map(x => JSON.stringify(x)))].map(s => JSON.parse(s))
})"""

X_AUTH_CHECK_JS = r"""JSON.stringify({
  title: document.title || "",
  url: location.href || "",
  textHead: document.body ? document.body.innerText.replace(/\s+/g, " ").slice(0, 300) : "",
  hasAccountSwitcher: Boolean(document.querySelector('[data-testid="SideNav_AccountSwitcher_Button"]')),
  hasTweetComposer: Boolean(document.querySelector('[data-testid="SideNav_NewTweet_Button"]')),
  hasLoginPrompt: Boolean(document.querySelector('input[autocomplete="username"], a[href*="/i/flow/login"]'))
})"""


def emit(payload: dict[str, Any], exit_code: int = 0) -> int:
    print(json.dumps(payload, ensure_ascii=False, indent=2))
    return exit_code


def extract_status_id(target: str) -> str:
    cleaned = target.strip()
    if cleaned.isdigit():
        return cleaned
    match = STATUS_URL_RE.search(cleaned)
    if match:
        return match.group(1)
    raise ValueError(f"Could not extract a numeric status ID from: {target}")


def extract_handle(target: str) -> str:
    cleaned = target.strip()
    if cleaned.startswith("@"):
        cleaned = cleaned[1:]
    match = HANDLE_URL_RE.match(cleaned)
    if match:
        cleaned = match.group(1)
    if not re.fullmatch(r"[A-Za-z0-9_]{1,30}", cleaned):
        raise ValueError(f"Invalid X handle: {target}")
    return cleaned


def parse_date_cutoff(days: int | None, since: str | None) -> tuple[str | None, int | None]:
    if since:
        if not DATE_RE.fullmatch(since):
            raise ValueError(f"--since must be YYYY-MM-DD, got: {since}")
        dt = datetime.strptime(since, "%Y-%m-%d").replace(tzinfo=timezone.utc)
        return since, int(dt.timestamp())
    if days is not None:
        if days <= 0:
            raise ValueError("--days must be a positive integer")
        dt = datetime.now(timezone.utc) - timedelta(days=days)
        return dt.strftime("%Y-%m-%d"), int(dt.timestamp())
    return None, None


def fxtwitter_get(path: str, params: dict[str, Any] | None = None, timeout: int = 15) -> tuple[int, dict[str, Any]]:
    query = urllib.parse.urlencode({k: v for k, v in (params or {}).items() if v is not None})
    url = f"{FXTWITTER_BASE}{path}" + (f"?{query}" if query else "")
    req = urllib.request.Request(url, headers={"User-Agent": FXTWITTER_UA, "Accept": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = resp.read().decode("utf-8", errors="replace")
            return resp.status, json.loads(body)
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace")
        try:
            parsed = json.loads(body)
        except json.JSONDecodeError:
            parsed = {"code": exc.code, "message": body[:300] or str(exc)}
        return exc.code, parsed
    except urllib.error.URLError as exc:
        return 0, {"code": 0, "message": f"Network error: {exc.reason}"}
    except TimeoutError:
        return 0, {"code": 0, "message": f"Request timed out after {timeout}s"}


def extract_article_body(article: dict[str, Any] | None) -> dict[str, Any] | None:
    if not isinstance(article, dict):
        return None
    blocks = (article.get("content") or {}).get("blocks") or []
    paragraphs = [b.get("text", "") for b in blocks if isinstance(b, dict) and b.get("text")]
    result: dict[str, Any] = {
        "title": article.get("title"),
        "preview_text": article.get("preview_text"),
    }
    if paragraphs:
        result["body"] = "\n\n".join(paragraphs)
    return result


def normalize_post(post: dict[str, Any]) -> dict[str, Any]:
    author = post.get("author") or {}
    media = post.get("media") or {}
    photos = [p.get("url") for p in (media.get("photos") or []) if isinstance(p, dict) and p.get("url")]
    videos = [v.get("url") for v in (media.get("videos") or []) if isinstance(v, dict) and v.get("url")]

    normalized: dict[str, Any] = {
        "id": post.get("id"),
        "url": post.get("url"),
        "author": {
            "screen_name": author.get("screen_name"),
            "name": author.get("name"),
            "verified": (author.get("verification") or {}).get("verified"),
            "followers": author.get("followers"),
            "url": author.get("url"),
        },
        "created_at": post.get("created_at"),
        "created_timestamp": post.get("created_timestamp"),
        "lang": post.get("lang"),
        "text": post.get("text"),
        "metrics": {
            "views": post.get("views"),
            "likes": post.get("likes"),
            "reposts": post.get("reposts"),
            "replies": post.get("replies"),
            "bookmarks": post.get("bookmarks"),
            "quotes": post.get("quotes"),
        },
    }

    article = extract_article_body(post.get("article"))
    if article:
        normalized["article"] = article

    if photos or videos:
        normalized["media"] = {"photos": photos, "videos": videos}

    quote = post.get("quote")
    if isinstance(quote, dict):
        normalized["quote"] = {
            "id": quote.get("id"),
            "url": quote.get("url"),
            "author": (quote.get("author") or {}).get("screen_name"),
            "text": quote.get("text"),
            "article": extract_article_body(quote.get("article")),
        }

    return normalized


class AgentBrowserSession:
    """Manages an isolated agent-browser session with guaranteed teardown."""

    def __init__(
        self,
        prefix: str = "x-search",
        profile: Path | None = None,
        state: Path | None = None,
        headed: bool = False,
    ) -> None:
        self.binary = shutil.which("agent-browser")
        if not self.binary:
            raise RuntimeError("agent-browser binary not found on PATH")
        self.session = f"{prefix}-{os.getpid()}-{int(time.time() * 1000) % 100000}"
        self.profile = profile
        self.state = state
        self.headed = headed
        # Pass launch options via env vars instead of per-command CLI flags because
        # agent-browser 0.26.0 resets subsequent commands when flags like --user-agent
        # or --profile differ across invocations in the same session.
        self.env = {k: v for k, v in os.environ.items() if k not in {
            "AGENT_BROWSER_PROFILE",
            "AGENT_BROWSER_STATE",
            "AGENT_BROWSER_HEADED",
        }}
        self.env["AGENT_BROWSER_USER_AGENT"] = CHROME_UA
        if self.profile is not None:
            self.profile.mkdir(parents=True, exist_ok=True)
            self.env["AGENT_BROWSER_PROFILE"] = str(self.profile)
        if self.state is not None:
            self.env["AGENT_BROWSER_STATE"] = str(self.state)
        if self.headed:
            self.env["AGENT_BROWSER_HEADED"] = "1"

    def _base_cmd(self) -> list[str]:
        return [self.binary, "--session", self.session]

    def run(
        self,
        *args: str,
        timeout: int = 20,
    ) -> subprocess.CompletedProcess[str]:
        cmd = self._base_cmd() + list(args)
        try:
            return subprocess.run(cmd, env=self.env, capture_output=True, text=True, timeout=timeout)
        except subprocess.TimeoutExpired:
            return subprocess.CompletedProcess(cmd, 124, "", f"timed out after {timeout}s")

    def open(self, url: str, timeout: int = 25) -> subprocess.CompletedProcess[str]:
        return self.run("open", url, timeout=timeout)

    def eval_json(self, js: str, timeout: int = 12) -> dict[str, Any]:
        proc = self.run("eval", js, timeout=timeout)
        raw = proc.stdout.strip()
        if not raw:
            return {"_error": proc.stderr.strip() or f"eval failed (rc={proc.returncode})"}
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, str):
                parsed = json.loads(parsed)
            return parsed if isinstance(parsed, dict) else {"value": parsed}
        except json.JSONDecodeError:
            return {"_error": f"non-JSON eval output: {raw[:200]}"}

    def close(self) -> None:
        # Strip launch-only env vars so close never fails on a missing state file.
        close_env = {
            k: v
            for k, v in self.env.items()
            if k not in {"AGENT_BROWSER_PROFILE", "AGENT_BROWSER_STATE", "AGENT_BROWSER_HEADED"}
        }
        try:
            subprocess.run(
                self._base_cmd() + ["close"],
                env=close_env,
                capture_output=True,
                text=True,
                timeout=10,
            )
        except subprocess.TimeoutExpired:
            pass

    def __enter__(self) -> AgentBrowserSession:
        return self

    def __exit__(self, *_: Any) -> None:
        self.close()


def looks_like_captcha(title: str, text_head: str, url: str) -> bool:
    haystack = f"{title} {text_head} {url}".lower()
    markers = (
        "captcha",
        "unusual traffic",
        "verify you are human",
        "are you a robot",
        "drag the slider",
        "/sorry/index",
        "/account/access",
    )
    return any(marker in haystack for marker in markers)


def looks_like_x_login(url: str, title: str, data: dict[str, Any]) -> bool:
    lower_url = url.lower().rstrip("/")
    if any(p in lower_url for p in ("/i/flow/login", "/i/jf/onboarding", "/login")):
        return True
    if lower_url in ("https://x.com", "https://twitter.com") and not data.get("hasAccountSwitcher"):
        return True
    if data.get("hasLoginPrompt") and not data.get("hasAccountSwitcher"):
        return True
    if "log in" in title.lower() and not data.get("hasAccountSwitcher"):
        return True
    return False


def hydrate_items(
    items: list[dict[str, str]],
    lang: str | None = None,
    cutoff_ts: int | None = None,
    limit: int = 10,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]], int]:
    def fetch_one(item: dict[str, str]) -> dict[str, Any]:
        params = {"lang": lang} if lang else None
        http_code, data = fxtwitter_get(f"/2/status/{item['id']}", params=params)
        if http_code == 200 and isinstance(data.get("status"), dict):
            return {"ok": True, "post": normalize_post(data["status"])}
        return {
            "ok": False,
            "id": item["id"],
            "url": item["url"],
            "code": data.get("code", http_code),
            "message": data.get("message", "Failed to hydrate status"),
        }

    workers = min(MAX_HYDRATE_WORKERS, max(1, len(items)))
    with ThreadPoolExecutor(max_workers=workers) as pool:
        fetched = list(pool.map(fetch_one, items))

    results: list[dict[str, Any]] = []
    errors: list[dict[str, Any]] = []
    filtered_old = 0
    for entry in fetched:
        if not entry["ok"]:
            errors.append(entry)
            continue
        post = entry["post"]
        ts = post.get("created_timestamp") or 0
        if cutoff_ts is not None and ts and ts < cutoff_ts:
            filtered_old += 1
            continue
        results.append(post)
        if len(results) >= limit:
            break
    return results, errors, filtered_old


def search_index(
    query: str,
    handle: str | None,
    since: str | None,
    cutoff_ts: int | None,
    limit: int,
    hydrate: bool,
    lang: str | None,
    timeout: int,
) -> tuple[dict[str, Any], int]:
    parts: list[str] = []
    if "site:" not in query.lower():
        if handle:
            parts.append(f"site:x.com/{handle}/status")
        else:
            parts.append("site:x.com")
    parts.append(query.strip())
    if since and "after:" not in query.lower():
        parts.append(f"after:{since}")
    effective_query = " ".join(p for p in parts if p)
    search_url = "https://www.startpage.com/do/dsearch?" + urllib.parse.urlencode({"q": effective_query})

    try:
        with AgentBrowserSession(prefix="x-search-idx") as browser:
            open_proc = browser.open(search_url, timeout=timeout)
            if open_proc.returncode != 0:
                return {
                    "ok": False,
                    "status": "browser_error",
                    "mode": "index",
                    "query": query,
                    "effective_query": effective_query,
                    "message": (open_proc.stderr or open_proc.stdout).strip() or "Failed to open search page",
                }, 1

            data: dict[str, Any] = {}
            # Poll instead of wait --load networkidle because Startpage background
            # pings frequently stall networkidle past 20s even after results render.
            for _ in range(8):
                browser.run("wait", "1000", timeout=5)
                data = browser.eval_json(STARTPAGE_EXTRACT_JS, timeout=10)
                title = str(data.get("title") or "")
                text_head = str(data.get("textHead") or "")
                cur_url = str(data.get("url") or "")
                if looks_like_captcha(title, text_head, cur_url):
                    return {
                        "ok": False,
                        "status": "captcha_blocked",
                        "mode": "index",
                        "query": query,
                        "effective_query": effective_query,
                        "url": cur_url,
                        "message": "Search engine returned a verification or captcha page. Stopped without bypassing.",
                    }, 2
                if data.get("ids") or "Startpage Search Results" in title:
                    break
    except RuntimeError as exc:
        return {"ok": False, "status": "missing_dependency", "mode": "index", "message": str(exc)}, 1

    raw_items: list[dict[str, str]] = data.get("ids") or []
    candidate_cap = max(limit * 2, limit) if cutoff_ts is not None else limit
    candidates = raw_items[:candidate_cap]

    if not hydrate:
        trimmed = candidates[:limit]
        return {
            "ok": True,
            "status": "ok",
            "mode": "index",
            "query": query,
            "effective_query": effective_query,
            "since": since,
            "count": len(trimmed),
            "results": trimmed,
        }, 0

    results, errors, filtered_old = hydrate_items(candidates, lang=lang, cutoff_ts=cutoff_ts, limit=limit)
    payload: dict[str, Any] = {
        "ok": True,
        "status": "ok",
        "mode": "index",
        "query": query,
        "effective_query": effective_query,
        "since": since,
        "discovered": len(raw_items),
        "filtered_out_old": filtered_old,
        "count": len(results),
        "results": results,
    }
    if errors:
        payload["hydration_errors"] = errors
    return payload, 0


def search_live(
    query: str,
    handle: str | None,
    since: str | None,
    cutoff_ts: int | None,
    tab: str,
    limit: int,
    hydrate: bool,
    lang: str | None,
    profile: Path | None,
    state: Path | None,
    timeout: int,
) -> tuple[dict[str, Any], int]:
    parts = [query.strip()]
    if handle and f"from:{handle}".lower() not in query.lower():
        parts.append(f"from:{handle}")
    if since and "since:" not in query.lower():
        parts.append(f"since:{since}")
    effective_query = " ".join(p for p in parts if p)
    params = {"q": effective_query, "src": "typed_query"}
    if tab == "live":
        params["f"] = "live"
    search_url = "https://x.com/search?" + urllib.parse.urlencode(params)

    try:
        with AgentBrowserSession(prefix="x-search-live", profile=profile, state=state) as browser:
            open_proc = browser.open(search_url, timeout=timeout)
            if open_proc.returncode != 0:
                return {
                    "ok": False,
                    "status": "browser_error",
                    "mode": "live",
                    "query": query,
                    "effective_query": effective_query,
                    "message": (open_proc.stderr or open_proc.stdout).strip() or "Failed to open X search",
                }, 1

            seen: dict[str, dict[str, str]] = {}
            for step in range(8):
                browser.run("wait", "1000", timeout=5)
                data = browser.eval_json(X_SEARCH_EXTRACT_JS, timeout=10)
                title = str(data.get("title") or "")
                text_head = str(data.get("textHead") or "")
                cur_url = str(data.get("url") or "")
                if looks_like_captcha(title, text_head, cur_url):
                    return {
                        "ok": False,
                        "status": "captcha_blocked",
                        "mode": "live",
                        "query": query,
                        "url": cur_url,
                        "message": "X returned an access verification or captcha challenge. Stopped without bypassing.",
                    }, 2
                if looks_like_x_login(cur_url, title, data):
                    return {
                        "ok": False,
                        "status": "login_required",
                        "mode": "live",
                        "query": query,
                        "url": cur_url,
                        "profile": str(profile) if profile else None,
                        "message": "X live search requires a logged-in browser session. Run `login` or pass `--state <auth.json>`, or omit `--mode live` to use default zero-login search.",
                    }, 2
                for item in data.get("ids") or []:
                    seen.setdefault(item["id"], item)
                if len(seen) >= limit:
                    break
                if step >= 2 and seen:
                    browser.run("scroll", "down", "1600", timeout=8)
    except RuntimeError as exc:
        return {"ok": False, "status": "missing_dependency", "mode": "live", "message": str(exc)}, 1

    raw_items = list(seen.values())
    candidates = raw_items[: max(limit * 2, limit) if cutoff_ts is not None else limit]
    if not hydrate:
        trimmed = candidates[:limit]
        return {
            "ok": True,
            "status": "ok",
            "mode": "live",
            "query": query,
            "effective_query": effective_query,
            "since": since,
            "count": len(trimmed),
            "results": trimmed,
        }, 0

    results, errors, filtered_old = hydrate_items(candidates, lang=lang, cutoff_ts=cutoff_ts, limit=limit)
    payload: dict[str, Any] = {
        "ok": True,
        "status": "ok",
        "mode": "live",
        "query": query,
        "effective_query": effective_query,
        "since": since,
        "discovered": len(raw_items),
        "filtered_out_old": filtered_old,
        "count": len(results),
        "results": results,
    }
    if errors:
        payload["hydration_errors"] = errors
    return payload, 0


def cmd_search(args: argparse.Namespace) -> int:
    try:
        handle = extract_handle(args.from_handle) if args.from_handle else None
        since, cutoff_ts = parse_date_cutoff(args.days, args.since)
    except ValueError as exc:
        return emit({"ok": False, "status": "invalid_argument", "message": str(exc)}, 1)

    if args.limit <= 0:
        return emit({"ok": False, "status": "invalid_argument", "message": "--limit must be positive"}, 1)

    if args.mode == "index":
        payload, rc = search_index(
            query=args.query,
            handle=handle,
            since=since,
            cutoff_ts=cutoff_ts,
            limit=args.limit,
            hydrate=not args.no_hydrate,
            lang=args.lang,
            timeout=args.timeout,
        )
        return emit(payload, rc)

    state = resolve_state_path(args.state)
    if state is not None and not state.exists():
        return emit(
            {
                "ok": False,
                "status": "missing_state_file",
                "mode": "live",
                "state": str(state),
                "message": f"Auth state file does not exist: {state}",
            },
            1,
        )
    profile = None if state else resolve_profile_path(args.profile)
    payload, rc = search_live(
        query=args.query,
        handle=handle,
        since=since,
        cutoff_ts=cutoff_ts,
        tab=args.tab,
        limit=args.limit,
        hydrate=not args.no_hydrate,
        lang=args.lang,
        profile=profile,
        state=state,
        timeout=args.timeout,
    )
    return emit(payload, rc)


def cmd_status(args: argparse.Namespace) -> int:
    try:
        sid = extract_status_id(args.target)
    except ValueError as exc:
        return emit({"ok": False, "status": "invalid_argument", "message": str(exc)}, 1)

    http_code, data = fxtwitter_get(f"/2/status/{sid}", params={"lang": args.lang})
    if args.raw:
        return emit(data, 0 if http_code == 200 else 1)
    if http_code != 200 or not isinstance(data.get("status"), dict):
        return emit({"ok": False, "code": data.get("code", http_code), "message": data.get("message", "Upstream error"), "id": sid}, 1)
    return emit({"ok": True, "code": 200, "status": normalize_post(data["status"])}, 0)


def cmd_thread(args: argparse.Namespace) -> int:
    try:
        sid = extract_status_id(args.target)
    except ValueError as exc:
        return emit({"ok": False, "status": "invalid_argument", "message": str(exc)}, 1)

    http_code, data = fxtwitter_get(f"/2/thread/{sid}", params={"lang": args.lang})
    if args.raw:
        return emit(data, 0 if http_code == 200 else 1)
    if http_code != 200 or not isinstance(data.get("status"), dict):
        return emit({"ok": False, "code": data.get("code", http_code), "message": data.get("message", "Upstream error"), "id": sid}, 1)
    thread_items = [normalize_post(item) for item in (data.get("thread") or []) if isinstance(item, dict)]
    return emit(
        {
            "ok": True,
            "code": 200,
            "status": normalize_post(data["status"]),
            "thread_count": len(thread_items),
            "thread": thread_items,
        },
        0,
    )


def cmd_conversation(args: argparse.Namespace) -> int:
    try:
        sid = extract_status_id(args.target)
    except ValueError as exc:
        return emit({"ok": False, "status": "invalid_argument", "message": str(exc)}, 1)

    params = {
        "lang": args.lang,
        "cursor": args.cursor,
        "ranking_mode": args.ranking_mode,
    }
    http_code, data = fxtwitter_get(f"/2/conversation/{sid}", params=params, timeout=20)
    if args.raw:
        return emit(data, 0 if http_code == 200 else 1)
    if http_code != 200 or not isinstance(data.get("status"), dict):
        return emit({"ok": False, "code": data.get("code", http_code), "message": data.get("message", "Upstream error"), "id": sid}, 1)

    thread_items = [normalize_post(item) for item in (data.get("thread") or []) if isinstance(item, dict)]
    replies_raw = data.get("replies") or []
    replies: list[dict[str, Any]] = []
    for item in replies_raw:
        if isinstance(item, dict):
            post_obj = item.get("status") if isinstance(item.get("status"), dict) else item
            replies.append(normalize_post(post_obj))
            if args.limit and len(replies) >= args.limit:
                break

    return emit(
        {
            "ok": True,
            "code": 200,
            "status": normalize_post(data["status"]),
            "thread": thread_items,
            "reply_count": len(replies),
            "replies": replies,
            "cursor": data.get("cursor"),
        },
        0,
    )


def cmd_profile(args: argparse.Namespace) -> int:
    try:
        handle = extract_handle(args.handle)
    except ValueError as exc:
        return emit({"ok": False, "status": "invalid_argument", "message": str(exc)}, 1)

    http_code, data = fxtwitter_get(f"/2/profile/{handle}")
    if args.raw:
        return emit(data, 0 if http_code == 200 else 1)
    if http_code != 200 or not isinstance(data.get("user"), dict):
        return emit(
            {
                "ok": False,
                "code": data.get("code", http_code),
                "handle": handle,
                "message": data.get("message", "Upstream profile endpoint unavailable for this handle"),
                "note": "FxTwitter /2/profile/{handle} currently returns 404 for some valid X accounts.",
            },
            1,
        )
    return emit({"ok": True, "code": 200, "user": data["user"]}, 0)


def resolve_profile_path(raw: str | None) -> Path:
    if raw:
        return Path(raw).expanduser()
    env_profile = os.environ.get("X_SEARCH_PROFILE")
    if env_profile:
        return Path(env_profile).expanduser()
    return DEFAULT_PROFILE


def resolve_state_path(raw: str | None) -> Path | None:
    candidate = raw or os.environ.get("X_SEARCH_STATE")
    if not candidate:
        return None
    return Path(candidate).expanduser()


def cmd_auth_check(args: argparse.Namespace) -> int:
    state = resolve_state_path(args.state)
    profile = None if state else resolve_profile_path(args.profile)
    if state is not None and not state.exists():
        return emit(
            {
                "ok": False,
                "authenticated": False,
                "status": "missing_state_file",
                "state": str(state),
                "message": f"Auth state file does not exist: {state}",
            },
            1,
        )

    try:
        with AgentBrowserSession(prefix="x-search-auth", profile=profile, state=state) as browser:
            open_proc = browser.open("https://x.com/home", timeout=25)
            if open_proc.returncode != 0:
                return emit(
                    {
                        "ok": False,
                        "authenticated": False,
                        "status": "browser_error",
                        "profile": str(profile) if profile else None,
                        "state": str(state) if state else None,
                        "message": (open_proc.stderr or open_proc.stdout).strip() or "Failed to open x.com/home",
                    },
                    1,
                )

            data: dict[str, Any] = {}
            for _ in range(6):
                browser.run("wait", "1000", timeout=5)
                data = browser.eval_json(X_AUTH_CHECK_JS, timeout=10)
                cur_url = str(data.get("url") or "")
                title = str(data.get("title") or "")
                text_head = str(data.get("textHead") or "")
                if looks_like_captcha(title, text_head, cur_url):
                    return emit(
                        {
                            "ok": False,
                            "authenticated": False,
                            "status": "captcha_blocked",
                            "url": cur_url,
                            "profile": str(profile) if profile else None,
                            "state": str(state) if state else None,
                            "message": "X returned a verification or captcha challenge. Stopped without bypassing.",
                        },
                        2,
                    )
                if data.get("hasAccountSwitcher") or data.get("hasTweetComposer"):
                    return emit(
                        {
                            "ok": True,
                            "authenticated": True,
                            "status": "authenticated",
                            "url": cur_url,
                            "profile": str(profile) if profile else None,
                            "state": str(state) if state else None,
                        },
                        0,
                    )
                if looks_like_x_login(cur_url, title, data):
                    return emit(
                        {
                            "ok": True,
                            "authenticated": False,
                            "status": "login_required",
                            "url": cur_url,
                            "profile": str(profile) if profile else None,
                            "state": str(state) if state else None,
                            "message": "Not logged in to X. Default `search` (index mode) works without login; run `login` or provide `--state` only if you need `--mode live`.",
                        },
                        0,
                    )
    except RuntimeError as exc:
        return emit({"ok": False, "authenticated": False, "status": "missing_dependency", "message": str(exc)}, 1)

    return emit(
        {
            "ok": True,
            "authenticated": False,
            "status": "login_required",
            "url": data.get("url"),
            "profile": str(profile) if profile else None,
            "state": str(state) if state else None,
            "message": "Could not confirm an active X login session.",
        },
        0,
    )


def cmd_login(args: argparse.Namespace) -> int:
    profile = resolve_profile_path(args.profile)
    has_display = bool(os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY"))
    if not has_display:
        return emit(
            {
                "ok": False,
                "status": "no_display",
                "profile": str(profile),
                "message": "No DISPLAY or WAYLAND_DISPLAY found for headed login. Either run `login` on a machine with GUI/X11 forwarding, or export cookies/storage from a logged-in Chrome via `agent-browser --auto-connect state save ~/.local/share/x-search/state.json` and pass `--state`.",
            },
            1,
        )

    try:
        with AgentBrowserSession(prefix="x-search-login", profile=profile, headed=True) as browser:
            open_proc = browser.open("https://x.com/i/flow/login", timeout=25)
            if open_proc.returncode != 0:
                return emit(
                    {
                        "ok": False,
                        "status": "browser_error",
                        "profile": str(profile),
                        "message": (open_proc.stderr or open_proc.stdout).strip() or "Failed to launch headed login browser",
                    },
                    1,
                )
            deadline = time.time() + max(15, args.wait_seconds)
            while time.time() < deadline:
                browser.run("wait", "2000", timeout=5)
                data = browser.eval_json(X_AUTH_CHECK_JS, timeout=10)
                if data.get("hasAccountSwitcher") or data.get("hasTweetComposer"):
                    return emit(
                        {
                            "ok": True,
                            "authenticated": True,
                            "status": "authenticated",
                            "profile": str(profile),
                            "url": data.get("url"),
                            "message": "X login saved to persistent profile.",
                        },
                        0,
                    )
    except RuntimeError as exc:
        return emit({"ok": False, "status": "missing_dependency", "message": str(exc)}, 1)

    return emit(
        {
            "ok": False,
            "authenticated": False,
            "status": "login_timeout",
            "profile": str(profile),
            "message": f"Login did not complete within {args.wait_seconds}s.",
        },
        1,
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="x_tool.py",
        description="Search X/Twitter and read posts, articles, threads, and replies without API keys.",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_search = sub.add_parser("search", help="Search X posts by keyword (zero-login index mode by default)")
    p_search.add_argument("query", help="Search query string")
    p_search.add_argument("--mode", choices=["index", "live"], default="index", help="Search backend: index (default, zero-login) or live (logged-in x.com/search)")
    p_search.add_argument("--from", dest="from_handle", help="Restrict results to one X handle (with or without @)")
    p_search.add_argument("--days", type=int, help="Restrict results to the last N days")
    p_search.add_argument("--since", help="Restrict results to posts on or after YYYY-MM-DD (UTC)")
    p_search.add_argument("--tab", choices=["top", "live"], default="live", help="Search tab for --mode live (default: live)")
    p_search.add_argument("--limit", type=int, default=8, help="Maximum posts to return (default: 8)")
    p_search.add_argument("--no-hydrate", action="store_true", help="Return discovered status URLs/IDs without calling FxTwitter")
    p_search.add_argument("--lang", help="Optional FxTwitter translation language code (e.g. zh, en)")
    p_search.add_argument("--profile", help=f"Persistent Chrome profile path for --mode live (default: {DEFAULT_PROFILE})")
    p_search.add_argument("--state", help="Saved agent-browser auth state JSON path for --mode live")
    p_search.add_argument("--timeout", type=int, default=25, help="Browser navigation timeout in seconds (default: 25)")
    p_search.set_defaults(func=cmd_search)

    p_status = sub.add_parser("status", help="Read a single post or X Article by URL or numeric ID")
    p_status.add_argument("target", help="X/Twitter/FxTwitter URL or numeric status ID")
    p_status.add_argument("--lang", help="Optional translation language code (e.g. zh, en)")
    p_status.add_argument("--raw", action="store_true", help="Return raw FxTwitter JSON")
    p_status.set_defaults(func=cmd_status)

    p_thread = sub.add_parser("thread", help="Unroll an author thread by URL or numeric ID")
    p_thread.add_argument("target", help="X/Twitter/FxTwitter URL or numeric status ID")
    p_thread.add_argument("--lang", help="Optional translation language code")
    p_thread.add_argument("--raw", action="store_true", help="Return raw FxTwitter JSON")
    p_thread.set_defaults(func=cmd_thread)

    p_conv = sub.add_parser("conversation", help="Read a post, its thread, and replies by URL or numeric ID")
    p_conv.add_argument("target", help="X/Twitter/FxTwitter URL or numeric status ID")
    p_conv.add_argument("--cursor", help="Pagination cursor from previous response")
    p_conv.add_argument("--ranking-mode", choices=["Relevance", "Recency", "Likes"], help="Reply sort mode")
    p_conv.add_argument("--limit", type=int, default=20, help="Maximum replies to include (default: 20)")
    p_conv.add_argument("--lang", help="Optional translation language code")
    p_conv.add_argument("--raw", action="store_true", help="Return raw FxTwitter JSON")
    p_conv.set_defaults(func=cmd_conversation)

    p_profile = sub.add_parser("profile", help="Read a user profile via FxTwitter (best-effort)")
    p_profile.add_argument("handle", help="X handle (with or without @) or profile URL")
    p_profile.add_argument("--raw", action="store_true", help="Return raw FxTwitter JSON")
    p_profile.set_defaults(func=cmd_profile)

    p_auth = sub.add_parser("auth-check", help="Check whether an X login session is active for --mode live")
    p_auth.add_argument("--profile", help=f"Persistent Chrome profile path (default: {DEFAULT_PROFILE})")
    p_auth.add_argument("--state", help="Saved agent-browser auth state JSON path")
    p_auth.set_defaults(func=cmd_auth_check)

    p_login = sub.add_parser("login", help="Open a headed browser window to log in to X once for --mode live")
    p_login.add_argument("--profile", help=f"Persistent Chrome profile path (default: {DEFAULT_PROFILE})")
    p_login.add_argument("--wait-seconds", type=int, default=180, help="Seconds to wait for login completion (default: 180)")
    p_login.set_defaults(func=cmd_login)

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
