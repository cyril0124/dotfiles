---
name: x-search
description: Search X (Twitter) by keyword, topic, date range, or author, and read posts, X Articles, unrolled threads, or reply conversations without external API keys. Use when asked to research recent X discussions, search tweets on a topic, check what people on X are saying, or read an x.com, twitter.com, fxtwitter.com, or fixupx.com link.
---

# X Search

Run `scripts/x_tool.py` (path relative to this skill) by absolute path. It requires only Python 3.9+ and the local `agent-browser` binary on `PATH` (for `search`, `auth-check`, and `login`). It uses no external API keys.

## Commands

| Request | Command |
| --- | --- |
| Search X by keyword (default zero-login) | `python3 /abs/path/scripts/x_tool.py search "QUERY" [--days N \| --since YYYY-MM-DD] [--from HANDLE] [--limit N]` |
| Search X live (logged-in session) | `python3 /abs/path/scripts/x_tool.py search "QUERY" --mode live [--tab top\|live] [--days N \| --since YYYY-MM-DD] [--limit N]` |
| Read a single post or X Article | `python3 /abs/path/scripts/x_tool.py status URL_OR_ID [--lang CODE]` |
| Unroll an author thread | `python3 /abs/path/scripts/x_tool.py thread URL_OR_ID [--lang CODE]` |
| Read a post and its replies | `python3 /abs/path/scripts/x_tool.py conversation URL_OR_ID [--limit N] [--cursor CURSOR]` |
| Read a user profile (best-effort) | `python3 /abs/path/scripts/x_tool.py profile HANDLE` |
| Check X login state for `--mode live` | `python3 /abs/path/scripts/x_tool.py auth-check [--profile PATH \| --state PATH]` |
| Save an X login session for `--mode live` | `python3 /abs/path/scripts/x_tool.py login [--profile PATH]` |

## Search workflow

1. Start with default `--mode index`: it opens Startpage in an isolated headless `agent-browser` session (`site:x.com ...`), extracts deduplicated `/status/<id>` links, and hydrates full post text, X Articles, and engagement metrics from `https://api.fxtwitter.com/2/status/{id}`.
2. For broad research (such as recent AI news over the last N days), run 2 to 4 focused queries serially (for example combining English and Chinese keywords or key accounts with `--days N`), then merge and deduplicate results by `id` and sort by relevance or engagement.
3. For a promising post that is part of a thread or has active discussion, follow up with `thread` or `conversation` on its `id`.
4. Keep Startpage queries serial. Do not fan out parallel `search` invocations against Startpage; high request frequency can trigger verification pages. FxTwitter hydration is rate-limited to 1,000 requests/minute per IP.

## Optional live mode

Default `--mode index` covers most queries without login, including posts from the last 1 to 3 days, subject to search-engine indexing delay. Use `--mode live` only when the user needs posts from the last few minutes or X-native operators such as `min_faves:`.

1. Run `auth-check` first.
2. If it returns `status: "login_required"`, ask the user to run `login` (requires GUI or X11 display) to sign in once to the persistent profile (`~/.local/share/x-search/profile`, overridable via `--profile` or `X_SEARCH_PROFILE`), or export an auth state JSON file and pass `--state` (or `X_SEARCH_STATE`).

## Boundaries and failure handling

- **`captcha_blocked`**: Stop immediately and report the block to the user. Never attempt to solve or bypass a captcha or anti-bot challenge.
- **`login_required`**: Do not retry `--mode live` in a loop. Fall back to `--mode index` if acceptable, or ask the user to complete one-time login.
- **Upstream `profile` 404**: `api.fxtwitter.com/2/profile/{handle}` returns `404` for some valid accounts. When researching an account whose `profile` returns `404`, switch to `search "..." --from HANDLE`.
- **Network proxy**: Inherited automatically from `HTTP_PROXY` / `HTTPS_PROXY` environment variables.

## Response format

When summarizing search results, rank the most relevant or highest-signal posts first and include concrete facts for each item:

- **Author & time**: `@screen_name` and UTC or local date
- **Engagement**: views, likes, and reposts when present
- **Summary**: core takeaway from the fetched post text or X Article body
- **Source**: direct `https://x.com/.../status/...` link
