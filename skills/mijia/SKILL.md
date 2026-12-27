---
name: mijia
description: Control and query Xiaomi Mi Home devices and manual scenes via Xiaomi's official miloco-miot OAuth2 SDK.
disable-model-invocation: true
---

# Mijia

Run `scripts/mijia-ctl` (path relative to this skill) by absolute path. Everything is self-contained inside this skill; `scripts/mijia-ctl` auto-bootstraps Xiaomi's official `miloco-miot` SDK (`XiaoMi/xiaomi-miloco`, `backend/miot/`) into `~/.local/share/mijia-ctl/venv` on first run and stores OAuth2 tokens at `~/.config/mijia-official/auth.json`.

## Workflow

Follow these steps in order on every invocation:

1. **Check authentication first**: Run `/abs/path/scripts/mijia-ctl status`.
   - If it exits with code `2` (not logged in, auth missing/corrupt, or token refresh failed), **immediately run `/abs/path/scripts/mijia-ctl login-url`** (non-blocking) and present the returned Xiaomi official OAuth2 URL directly to the user as a bare clickable link. Do not tell the user to run a terminal login command.
   - Ask the user to open the link, approve Xiaomi authorization, and paste the redirect URL (or `code` value) back in chat.
   - Once the user pastes the redirect URL or `code`, run `/abs/path/scripts/mijia-ctl login-finish '<pasted_url_or_code>'`, then immediately continue with their original request.
   - Never run interactive `mijia-ctl login` from an agent shell, and never read or print raw tokens from `~/.config/mijia-official/auth.json`.
2. **Discover devices**: Run `/abs/path/scripts/mijia-ctl devices` (add `--room <room>`, `--query <text>`, or `--shared` as needed) to obtain real `did` values and online status. Never fabricate a `did`.
   - When multiple devices match and the user did not ask for all of them, list the candidates with room names and ask which device to operate.
   - When a target device is `offline`, report it instead of sending blind writes.
3. **Inspect spec before reading or writing**: Run `/abs/path/scripts/mijia-ctl spec <did>` to verify exact `siid.piid` / `siid.aiid`, `access` (`r`/`w`), `format`, `range`, and `values`.
   - Never assume two devices of the same category share the same `siid.piid` or value mapping.
4. **Execute and report**:
   - Read properties: `/abs/path/scripts/mijia-ctl get <did> <siid.piid> [...]`
   - Write properties: `/abs/path/scripts/mijia-ctl set <did> <siid.piid>=<value> [...]` (locally validated against the device's spec; pass `--no-validate` only when the spec is incomplete)
   - Trigger action: `/abs/path/scripts/mijia-ctl action <did> <siid.aiid> [--in '[...]']`
   - Manual scenes: list with `scenes`, trigger with `run-scene <scene_id_or_name>`
   - Report each operated device name, target parameter/action, and returned status or value. Treat any non-zero `code` as a failure.

## Command Reference

| Task | Command |
| --- | --- |
| Check auth status | `/abs/path/scripts/mijia-ctl status [--json]` |
| Generate OAuth2 URL (non-blocking) | `/abs/path/scripts/mijia-ctl login-url [--cloud-server cn] [--json]` |
| Complete OAuth2 with pasted URL/code | `/abs/path/scripts/mijia-ctl login-finish '<code_or_url>' [--json]` |
| Bootstrap or upgrade SDK venv | `/abs/path/scripts/mijia-ctl setup [--upgrade]` |
| List homes and rooms | `/abs/path/scripts/mijia-ctl homes [--shared] [--json]` |
| List devices | `/abs/path/scripts/mijia-ctl devices [--query TEXT] [--room TEXT] [--shared] [--cached] [--json]` |
| Inspect device spec | `/abs/path/scripts/mijia-ctl spec <did_or_urn> [--refresh] [--json]` |
| Read properties | `/abs/path/scripts/mijia-ctl get <did> <siid.piid> [...] [--json]` |
| Write properties | `/abs/path/scripts/mijia-ctl set <did> <siid.piid>=<value> [...] [--no-validate] [--json]` |
| Invoke action | `/abs/path/scripts/mijia-ctl action <did> <siid.aiid> [--in JSON_LIST] [--json]` |
| List manual scenes | `/abs/path/scripts/mijia-ctl scenes [--shared] [--json]` |
| Run manual scene | `/abs/path/scripts/mijia-ctl run-scene <scene_id_or_name> [--shared] [--json]` |

## Exceptions

- Remote door-lock unlocking and other high-security writes are blocked by Xiaomi cloud APIs; only readable properties work.
- Pure Bluetooth devices without a Bluetooth Mesh gateway cannot be accessed via cloud APIs.
- Legacy non-MIoT-spec devices and virtual IR remotes lack writable properties; suggest triggering a Mi Home manual scene via `run-scene` instead.
