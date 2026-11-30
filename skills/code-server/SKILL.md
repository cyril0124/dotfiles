---
name: code-server
description: Use when asked to open a project directory in browser-based VS Code with code-server, check a session, or close one or all managed sessions.
---

# Code Server

Run `scripts/code-server.py` (path relative to this skill) by absolute path on the Linux host that holds the project. For "open the current project", pass the shell's working directory (`pwd`); an enclosing repository root is not the current directory. Use the directory the user names otherwise, and ask for a path when the project cannot be identified.

| Request | Command |
| --- | --- |
| Open or reopen a project | `python3 /abs/path/scripts/code-server.py open PROJECT [--slug SLUG] [--port PORT] [--password PASSWORD] [--force]` |
| Check the session | `python3 /abs/path/scripts/code-server.py status PROJECT [--slug SLUG]` |
| Close the session | `python3 /abs/path/scripts/code-server.py close PROJECT [--slug SLUG]` |
| Close all managed sessions on this host | `python3 /abs/path/scripts/code-server.py close-all` |

- Reopening a running project reuses its session. `--port` defaults to a kernel-chosen port; report a port-in-use startup error instead of retrying. Quote paths containing spaces. Check status on the host where the session was opened.
- `--force` only on an explicit restart request: stop the recorded session, SIGKILL it after the stop timeout, then start fresh. A fresh session rewrites the config, so a custom password reverts to the account name unless `--password` is passed. With `--port` it also SIGKILLs this user's listeners that still block the port; a listener owned by another user or a missing `lsof` fails before the session is stopped.
- `close-all` only on an explicit bulk-close request: it stops this launcher's sessions for the current user on the current host. Ask the user to save open edits before any close. Report `SESSIONS_STOPPED` and `SESSIONS_FAILED`; a failed stop exits nonzero.

## Project launchers

`open` creates `PROJECT/.code-server/<slug>/` with executable `open.sh`, `status.sh` and `close.sh`. The slug defaults to the project folder name; `--slug SLUG` renames the launcher. Each slug keeps its own session, editor state, password and `server.log`, and its local `.gitignore` keeps those files out of staging. The scripts work from any directory but need the skill at its generated path. `open.sh [--port PORT] [--password PASSWORD] [--force]` reopens the same launcher; `close.sh` stops it and releases the port.

## Dashboard

Open the `DASHBOARD` URL printed by `open` or `open.sh`. On a remote host, start the printed `DASHBOARD_SSH` tunnel first. The page lists managed sessions on this host, with their project paths, ports, start times and elapsed time. Click a project to open VS Code in a new tab on the Dashboard address. The Dashboard SSH tunnel carries both the session list and the editor. Sign in through code-server as usual.

The Dashboard uses `ss` to restrict session data, editor traffic and actions to connections from the owning account. Save edits before confirming **Close**, **Restart** or either bulk action. **Restart** keeps the session port, password configuration and editor data. **Close all** leaves the Dashboard running. **Close all and stop Dashboard** and CLI `close-all` also stop the Dashboard if all managed sessions close successfully.

## Connect and verify

Use this template after `open` or `open.sh` passes the loopback health check. Keep the labels and order fixed.

```markdown
Code Server Dashboard {DASHBOARD}

- Dashboard 隧道 `{DASHBOARD_SSH}`
- 浏览器地址 {BROWSER}
- 会话端口 `{PORT}`
- 密码文件 `{PASSWORD_FILE}`
- 启动脚本目录 `{LAUNCHER_DIR}`
```

Use values from this invocation. Omit missing fields. Show bare URLs and render the list directly, without a code fence or fold. For remote access, include the printed `DASHBOARD_SSH` command. If the user needs to open `BROWSER` directly from another host, add a `会话隧道` list item immediately after the browser address and show `{SSH}` as inline code.

Sign in with `password` from the mode-0600 config at `PASSWORD_FILE`. New sessions default to the account name or use `--password PASSWORD` when supplied. Changing a running session's password requires a close and reopen. Keep passwords out of chat and URLs.

For `status` and single-session `close`, report `STATUS=running` or `STATUS=stopped` as printed. Diagnose failures from the error and `server.log`. Requires `code-server` on `PATH` and Python 3.9+ on Linux with PID file descriptor support.
