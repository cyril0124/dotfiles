#!/usr/bin/env python3
"""Lightweight CLI for controlling Xiaomi Mi Home devices via Xiaomi's official miloco-miot SDK."""

from __future__ import annotations

import argparse
import asyncio
import hashlib
import json
import os
import re
import sys
import tempfile
import time
import uuid
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlparse

import aiohttp
from miot.cloud import MIoTHttpClient, MIoTOAuth2Client
from miot.const import OAUTH2_REDIRECT_URI_LIST
from miot.error import MIoTErrorCode, MIoTHttpError, MIoTOAuth2Error
from miot.types import (
    MIoTActionParam,
    MIoTDeviceInfo,
    MIoTGetPropertyParam,
    MIoTManualSceneInfo,
    MIoTOauthInfo,
    MIoTSetPropertyParam,
)

DEFAULT_CLOUD_SERVER = "cn"
DEFAULT_REDIRECT_URI = OAUTH2_REDIRECT_URI_LIST[1]
SPEC_INSTANCE_URL = "https://miot-spec.org/miot-spec-v2/instance"
TOKEN_REFRESH_MARGIN_SECONDS = 300
EXIT_AUTH_REQUIRED = 2


class CliError(Exception):
    """Expected CLI error with explicit process exit code."""

    def __init__(self, message: str, exit_code: int = 1) -> None:
        super().__init__(message)
        self.exit_code = exit_code


def login_command_hint() -> str:
    wrapper = os.environ.get("MIJIA_CTL_BIN")
    if wrapper:
        return f"{wrapper} login"
    return f"{Path(__file__).resolve().parent / 'mijia-ctl'} login"


def config_dir() -> Path:
    env_dir = os.environ.get("MIJIA_CONFIG_DIR")
    if env_dir:
        return Path(env_dir).expanduser()
    return Path.home() / ".config" / "mijia-official"


def auth_file() -> Path:
    return config_dir() / "auth.json"


def pending_login_file() -> Path:
    return config_dir() / "pending_login.json"


def cache_dir() -> Path:
    return config_dir() / "cache"


def devices_cache_file() -> Path:
    return cache_dir() / "devices.json"


def spec_cache_file(urn: str) -> Path:
    digest = hashlib.sha256(urn.encode("utf-8")).hexdigest()[:16]
    safe = re.sub(r"[^a-zA-Z0-9._-]+", "_", urn)[:80]
    return cache_dir() / "specs" / f"{safe}_{digest}.json"


def atomic_write_json(path: Path, payload: Any, mode: int = 0o644) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    if mode == 0o600:
        os.chmod(path.parent, 0o700)
    fd, tmp_name = tempfile.mkstemp(dir=str(path.parent), prefix=".tmp-", suffix=".json")
    try:
        os.chmod(fd, mode)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
        os.replace(tmp_name, path)
        os.chmod(path, mode)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def load_auth() -> dict[str, Any]:
    path = auth_file()
    hint = login_command_hint()
    if not path.exists():
        raise CliError(
            f"Not authenticated ({path} not found). Run `{hint}` in your terminal.",
            exit_code=EXIT_AUTH_REQUIRED,
        )
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise CliError(
            f"Auth file {path} is unreadable ({exc}). Run `{hint}` in your terminal.",
            exit_code=EXIT_AUTH_REQUIRED,
        ) from exc
    for key in ("access_token", "refresh_token", "uuid", "cloud_server", "redirect_uri"):
        if not data.get(key):
            raise CliError(
                f"Auth file {path} is missing `{key}`. Run `{hint}` in your terminal.",
                exit_code=EXIT_AUTH_REQUIRED,
            )
    return data


def save_auth(
    *,
    device_uuid: str,
    cloud_server: str,
    redirect_uri: str,
    oauth_info: MIoTOauthInfo,
    uid: str | None = None,
    nickname: str | None = None,
) -> dict[str, Any]:
    payload: dict[str, Any] = {
        "uuid": device_uuid,
        "cloud_server": cloud_server,
        "redirect_uri": redirect_uri,
        "access_token": oauth_info.access_token,
        "refresh_token": oauth_info.refresh_token,
        "expires_ts": oauth_info.expires_ts,
        "updated_ts": int(time.time()),
    }
    if uid:
        payload["uid"] = uid
    if nickname:
        payload["nickname"] = nickname
    atomic_write_json(auth_file(), payload, mode=0o600)
    return payload


def parse_oauth_input(raw: str) -> tuple[str, str | None]:
    text = raw.strip()
    if not text:
        raise CliError("Empty authorization input.")
    if "://" in text or "code=" in text:
        parsed = urlparse(text if "://" in text else f"https://dummy.local/?{text.lstrip('?')}")
        params = parse_qs(parsed.query)
        codes = params.get("code")
        if not codes or not codes[0].strip():
            raise CliError("No `code` query parameter found in the pasted URL.")
        states = params.get("state")
        state = states[0].strip() if states and states[0].strip() else None
        return codes[0].strip(), state
    return text, None


async def refresh_auth_async(auth: dict[str, Any]) -> dict[str, Any]:
    oauth = MIoTOAuth2Client(
        redirect_uri=auth["redirect_uri"],
        cloud_server=auth["cloud_server"],
        uuid=auth["uuid"],
    )
    try:
        new_info = await oauth.refresh_access_token_async(auth["refresh_token"])
    except MIoTOAuth2Error as exc:
        raise CliError(
            f"OAuth2 token refresh failed ({exc}). Run `{login_command_hint()}` in your terminal.",
            exit_code=EXIT_AUTH_REQUIRED,
        ) from exc
    finally:
        await oauth.deinit_async()

    return save_auth(
        device_uuid=auth["uuid"],
        cloud_server=auth["cloud_server"],
        redirect_uri=auth["redirect_uri"],
        oauth_info=new_info,
        uid=auth.get("uid"),
        nickname=auth.get("nickname"),
    )


async def ensure_fresh_auth_async(auth: dict[str, Any], force: bool = False) -> dict[str, Any]:
    expires_ts = int(auth.get("expires_ts", 0))
    if force or time.time() >= expires_ts - TOKEN_REFRESH_MARGIN_SECONDS:
        return await refresh_auth_async(auth)
    return auth


async def with_http_client(fn):
    """Run an async callable with an authenticated MIoTHttpClient, retrying once on 401."""
    auth = await ensure_fresh_auth_async(load_auth())
    client = MIoTHttpClient(
        cloud_server=auth["cloud_server"],
        access_token=auth["access_token"],
    )
    try:
        try:
            return await fn(client, auth)
        except MIoTHttpError as exc:
            is_unauth = (
                getattr(exc, "code", None) == MIoTErrorCode.CODE_OAUTH_UNAUTHORIZED
                or "401" in str(exc)
                or "unauthorized" in str(exc).lower()
            )
            if not is_unauth:
                raise
            auth = await ensure_fresh_auth_async(auth, force=True)
            client.update_http_header(
                cloud_server=auth["cloud_server"],
                access_token=auth["access_token"],
            )
            return await fn(client, auth)
    finally:
        await client.deinit_async()


def serialize_device(dev: MIoTDeviceInfo) -> dict[str, Any]:
    return {
        "did": dev.did,
        "name": dev.name,
        "home_id": dev.home_id,
        "home_name": dev.home_name,
        "room_id": dev.room_id,
        "room_name": dev.room_name,
        "online": dev.online,
        "model": dev.model,
        "urn": dev.urn,
        "manufacturer": dev.manufacturer,
        "parent_id": dev.parent_id,
    }


def flatten_devices(devices: dict[str, MIoTDeviceInfo]) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    for dev in devices.values():
        rows.append(serialize_device(dev))
        for sub in dev.sub_devices.values():
            rows.append(serialize_device(sub))
    rows.sort(
        key=lambda item: (
            item.get("home_name") or "",
            item.get("room_name") or "",
            item.get("name") or "",
            item["did"],
        )
    )
    return rows


def load_cached_devices() -> list[dict[str, Any]] | None:
    path = devices_cache_file()
    if not path.exists():
        return None
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data.get("devices") if isinstance(data, dict) else None
    except (OSError, json.JSONDecodeError):
        return None


def save_cached_devices(rows: list[dict[str, Any]]) -> None:
    atomic_write_json(
        devices_cache_file(),
        {"updated_ts": int(time.time()), "devices": rows},
        mode=0o600,
    )


async def fetch_devices_rows_async(*, shared: bool = False, cached: bool = False) -> list[dict[str, Any]]:
    if cached:
        rows = load_cached_devices()
        if rows is not None:
            return rows

    async def _run(client: MIoTHttpClient, _auth: dict[str, Any]) -> list[dict[str, Any]]:
        devices = await client.get_devices_async(fetch_share_home=shared)
        return flatten_devices(devices)

    rows = await with_http_client(_run)
    save_cached_devices(rows)
    return rows


async def fetch_spec_raw_async(urn: str, *, refresh: bool = False) -> dict[str, Any]:
    path = spec_cache_file(urn)
    if not refresh and path.exists():
        try:
            return json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            pass

    timeout = aiohttp.ClientTimeout(total=20)
    async with aiohttp.ClientSession(timeout=timeout) as session:
        async with session.get(SPEC_INSTANCE_URL, params={"type": urn}) as resp:
            if resp.status != 200:
                body = await resp.text()
                raise CliError(f"Failed to fetch spec for `{urn}`: HTTP {resp.status} {body[:200]}")
            data = await resp.json()

    if not isinstance(data, dict) or "services" not in data:
        raise CliError(f"Unexpected spec payload for `{urn}`.")
    atomic_write_json(path, data)
    return data


def short_urn_name(urn: str) -> str:
    parts = urn.split(":")
    return parts[3] if len(parts) >= 4 else urn


def format_access(access: list[str] | None) -> str:
    flags = set(access or [])
    out = []
    if "read" in flags:
        out.append("r")
    if "write" in flags:
        out.append("w")
    if "notify" in flags:
        out.append("n")
    return "".join(out) or "-"


def parse_pair(text: str, label: str) -> tuple[int, int]:
    match = re.fullmatch(r"(\d+)[.:](\d+)", text.strip())
    if not match:
        raise CliError(f"Invalid {label} `{text}`. Expected `<siid>.<iid>`, e.g. `2.1`.")
    return int(match.group(1)), int(match.group(2))


def find_property_spec(spec_data: dict[str, Any], siid: int, piid: int) -> dict[str, Any] | None:
    for service in spec_data.get("services", []):
        if service.get("iid") != siid:
            continue
        for prop in service.get("properties", []):
            if prop.get("iid") == piid:
                return prop
    return None


def parse_raw_value(raw: str) -> Any:
    lowered = raw.lower()
    if lowered == "true":
        return True
    if lowered == "false":
        return False
    try:
        return json.loads(raw)
    except json.JSONDecodeError:
        return raw


def coerce_and_validate_value(raw: str, prop_spec: dict[str, Any] | None, *, validate: bool) -> Any:
    if not validate or prop_spec is None:
        return parse_raw_value(raw)

    access = prop_spec.get("access") or []
    if "write" not in access:
        raise CliError(
            f"Property `{prop_spec.get('description') or prop_spec.get('type')}` is not writable (access={access})."
        )

    fmt = prop_spec.get("format", "")
    value: Any
    if fmt == "bool":
        lowered = raw.strip().lower()
        if lowered in ("true", "1", "on", "yes"):
            value = True
        elif lowered in ("false", "0", "off", "no"):
            value = False
        else:
            raise CliError(f"Expected boolean value for format `{fmt}`, got `{raw}`.")
    elif fmt in ("uint8", "uint16", "uint32", "int8", "int16", "int32", "int64"):
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, bool) or not isinstance(parsed, int):
                raise ValueError
            value = parsed
        except (json.JSONDecodeError, ValueError) as exc:
            raise CliError(f"Expected integer value for format `{fmt}`, got `{raw}`.") from exc
    elif fmt == "float":
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, bool) or not isinstance(parsed, (int, float)):
                raise ValueError
            value = float(parsed)
        except (json.JSONDecodeError, ValueError) as exc:
            raise CliError(f"Expected float value for format `{fmt}`, got `{raw}`.") from exc
    elif fmt == "string":
        value = raw
    else:
        value = parse_raw_value(raw)

    value_range = prop_spec.get("value-range")
    if isinstance(value_range, list) and len(value_range) >= 2 and isinstance(value, (int, float)) and not isinstance(value, bool):
        min_v, max_v = value_range[0], value_range[1]
        if value < min_v or value > max_v:
            raise CliError(f"Value `{value}` is outside allowed range [{min_v}, {max_v}].")

    value_list = prop_spec.get("value-list")
    if isinstance(value_list, list) and value_list:
        allowed = [item.get("value") for item in value_list]
        if value not in allowed:
            choices = ", ".join(f"{item.get('value')}={item.get('description')}" for item in value_list)
            raise CliError(f"Value `{value}` is not in allowed value-list ({choices}).")

    return value


async def resolve_device_row_async(target: str, *, allow_fetch: bool = True) -> dict[str, Any]:
    rows = load_cached_devices()
    if rows is None and allow_fetch:
        rows = await fetch_devices_rows_async()
    rows = rows or []

    for row in rows:
        if row["did"] == target:
            return row

    exact_name = [row for row in rows if row.get("name") == target]
    if len(exact_name) == 1:
        return exact_name[0]
    if len(exact_name) > 1:
        candidates = ", ".join(f"{r['did']} ({r.get('room_name') or '-'})" for r in exact_name)
        raise CliError(f"Multiple devices named `{target}`: {candidates}. Specify a `did`.")

    if allow_fetch:
        rows = await fetch_devices_rows_async()
        for row in rows:
            if row["did"] == target:
                return row
        exact_name = [row for row in rows if row.get("name") == target]
        if len(exact_name) == 1:
            return exact_name[0]
        if len(exact_name) > 1:
            candidates = ", ".join(f"{r['did']} ({r.get('room_name') or '-'})" for r in exact_name)
            raise CliError(f"Multiple devices named `{target}`: {candidates}. Specify a `did`.")

    raise CliError(f"Device `{target}` not found. Run `devices` to inspect available dids.")


async def complete_oauth_login_async(
    *,
    device_uuid: str,
    cloud_server: str,
    redirect_uri: str,
    raw_input: str,
) -> dict[str, Any]:
    oauth = MIoTOAuth2Client(
        redirect_uri=redirect_uri,
        cloud_server=cloud_server,
        uuid=device_uuid,
    )
    try:
        code, state = parse_oauth_input(raw_input)
        if state is not None and not await oauth.check_state_async(state):
            raise CliError("OAuth2 `state` mismatch. Generate a fresh login URL with `login-url` and retry.")
        oauth_info = await oauth.get_access_token_async(code=code)
    except MIoTOAuth2Error as exc:
        raise CliError(f"Xiaomi OAuth2 authorization failed: {exc}") from exc
    finally:
        await oauth.deinit_async()

    uid: str | None = None
    nickname: str | None = None
    http = MIoTHttpClient(cloud_server=cloud_server, access_token=oauth_info.access_token)
    try:
        user_info = await http.get_user_info_async()
        uid = user_info.uid
        nickname = user_info.nickname
    except Exception:
        pass
    finally:
        await http.deinit_async()

    saved = save_auth(
        device_uuid=device_uuid,
        cloud_server=cloud_server,
        redirect_uri=redirect_uri,
        oauth_info=oauth_info,
        uid=uid,
        nickname=nickname,
    )
    try:
        pending_login_file().unlink(missing_ok=True)
    except OSError:
        pass
    return saved


def resolve_device_uuid() -> str:
    for path in (auth_file(), pending_login_file()):
        if path.exists():
            try:
                existing = json.loads(path.read_text(encoding="utf-8")).get("uuid")
                if existing:
                    return existing
            except (OSError, json.JSONDecodeError):
                pass
    return uuid.uuid4().hex


async def cmd_login_url(args: argparse.Namespace) -> int:
    device_uuid = resolve_device_uuid()
    cloud_server = args.cloud_server
    redirect_uri = args.redirect_uri

    oauth = MIoTOAuth2Client(
        redirect_uri=redirect_uri,
        cloud_server=cloud_server,
        uuid=device_uuid,
    )
    try:
        auth_url = oauth.gen_auth_url(skip_confirm=False)
        state = oauth.state
    finally:
        await oauth.deinit_async()

    atomic_write_json(
        pending_login_file(),
        {
            "uuid": device_uuid,
            "cloud_server": cloud_server,
            "redirect_uri": redirect_uri,
            "state": state,
            "created_ts": int(time.time()),
        },
        mode=0o600,
    )
    if args.json:
        print(json.dumps({"auth_url": auth_url, "cloud_server": cloud_server, "redirect_uri": redirect_uri}, ensure_ascii=False, indent=2))
    else:
        print(auth_url)
    return 0


async def cmd_login_finish(args: argparse.Namespace) -> int:
    pending_path = pending_login_file()
    if pending_path.exists():
        try:
            pending = json.loads(pending_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            raise CliError(f"Pending login state {pending_path} is unreadable ({exc}). Run `login-url` again.") from exc
        device_uuid = pending.get("uuid") or resolve_device_uuid()
        cloud_server = args.cloud_server or pending.get("cloud_server") or DEFAULT_CLOUD_SERVER
        redirect_uri = args.redirect_uri or pending.get("redirect_uri") or DEFAULT_REDIRECT_URI
    else:
        device_uuid = resolve_device_uuid()
        cloud_server = args.cloud_server or DEFAULT_CLOUD_SERVER
        redirect_uri = args.redirect_uri or DEFAULT_REDIRECT_URI

    saved = await complete_oauth_login_async(
        device_uuid=device_uuid,
        cloud_server=cloud_server,
        redirect_uri=redirect_uri,
        raw_input=args.code_or_url,
    )
    if args.json:
        print(
            json.dumps(
                {
                    "authenticated": True,
                    "cloud_server": saved["cloud_server"],
                    "uid": saved.get("uid"),
                    "nickname": saved.get("nickname"),
                    "auth_file": str(auth_file()),
                },
                ensure_ascii=False,
                indent=2,
            )
        )
    else:
        print(
            f"Authenticated (server={saved['cloud_server']}, uid={saved.get('uid') or 'unknown'}, "
            f"nickname={saved.get('nickname') or 'unknown'})."
        )
        print(f"Saved credentials to {auth_file()} (mode 600).")
    return 0


async def cmd_login(args: argparse.Namespace) -> int:
    device_uuid = resolve_device_uuid()
    cloud_server = args.cloud_server
    redirect_uri = args.redirect_uri

    oauth = MIoTOAuth2Client(
        redirect_uri=redirect_uri,
        cloud_server=cloud_server,
        uuid=device_uuid,
    )
    try:
        auth_url = oauth.gen_auth_url(skip_confirm=False)
    finally:
        await oauth.deinit_async()

    if args.code:
        raw_input = args.code
    else:
        print("Open this Xiaomi official OAuth2 URL in your browser and authorize:")
        print(auth_url)
        print("")
        print("After authorization, copy the full redirect URL (or just the `code` value) and paste it below.")
        try:
            raw_input = input("Redirect URL or code: ")
        except EOFError as exc:
            raise CliError("Login cancelled (no interactive stdin).") from exc

    saved = await complete_oauth_login_async(
        device_uuid=device_uuid,
        cloud_server=cloud_server,
        redirect_uri=redirect_uri,
        raw_input=raw_input,
    )
    print(
        f"Authenticated (server={saved['cloud_server']}, uid={saved.get('uid') or 'unknown'}, "
        f"nickname={saved.get('nickname') or 'unknown'})."
    )
    print(f"Saved credentials to {auth_file()} (mode 600).")
    return 0


async def cmd_status(args: argparse.Namespace) -> int:
    auth = load_auth()
    now = int(time.time())
    expires_ts = int(auth.get("expires_ts", 0))
    remaining = expires_ts - now
    summary = {
        "authenticated": True,
        "auth_file": str(auth_file()),
        "cloud_server": auth["cloud_server"],
        "uid": auth.get("uid"),
        "nickname": auth.get("nickname"),
        "expires_ts": expires_ts,
        "expires_in_seconds": remaining,
        "needs_refresh": remaining <= TOKEN_REFRESH_MARGIN_SECONDS,
    }
    if args.json:
        print(json.dumps(summary, ensure_ascii=False, indent=2))
    else:
        print(
            f"authenticated=true | server={summary['cloud_server']} | uid={summary['uid'] or '-'} | "
            f"nickname={summary['nickname'] or '-'} | expires_in={remaining}s | file={summary['auth_file']}"
        )
    return 0


async def cmd_homes(args: argparse.Namespace) -> int:
    async def _run(client: MIoTHttpClient, _auth: dict[str, Any]):
        return await client.get_homes_async(fetch_share_home=args.shared)

    homes = await with_http_client(_run)
    payload = [
        {
            "home_id": h.home_id,
            "home_name": h.home_name,
            "share_home": h.share_home,
            "device_count": len(h.dids) + sum(len(r.dids) for r in h.room_list.values()),
            "rooms": [{"room_id": r.room_id, "room_name": r.room_name, "device_count": len(r.dids)} for r in h.room_list.values()],
        }
        for h in homes.values()
    ]
    if args.json:
        print(json.dumps(payload, ensure_ascii=False, indent=2))
        return 0
    for h in payload:
        rooms = ", ".join(f"{r['room_name']}({r['device_count']})" for r in h["rooms"]) or "-"
        share_tag = "shared" if h["share_home"] else "own"
        print(f"{h['home_id']} | {h['home_name']} | {share_tag} | devices={h['device_count']} | rooms={rooms}")
    return 0


async def cmd_devices(args: argparse.Namespace) -> int:
    rows = await fetch_devices_rows_async(shared=args.shared, cached=args.cached)

    if args.room:
        needle = args.room.lower()
        rows = [r for r in rows if needle in (r.get("room_name") or "").lower()]
    if args.query:
        needle = args.query.lower()
        rows = [
            r
            for r in rows
            if needle in (r.get("name") or "").lower()
            or needle in (r.get("model") or "").lower()
            or needle in (r.get("urn") or "").lower()
            or needle in (r.get("room_name") or "").lower()
            or needle in r["did"].lower()
        ]

    if args.json:
        print(json.dumps(rows, ensure_ascii=False, indent=2))
        return 0

    if not rows:
        print("No matching devices found.")
        return 0

    print("did | name | room | home | online | model | urn")
    for r in rows:
        state = "online" if r.get("online") else "offline"
        print(
            f"{r['did']} | {r.get('name') or '-'} | {r.get('room_name') or '-'} | "
            f"{r.get('home_name') or '-'} | {state} | {r.get('model') or '-'} | {r.get('urn') or '-'}"
        )
    return 0


async def cmd_spec(args: argparse.Namespace) -> int:
    target = args.target
    device_label = target
    if target.startswith("urn:"):
        urn = target
    else:
        row = await resolve_device_row_async(target)
        urn = row.get("urn") or ""
        if not urn:
            raise CliError(f"Device `{row['did']}` ({row.get('name')}) has no MIoT-spec URN.")
        device_label = f"{row['did']} ({row.get('name')}, {row.get('model')})"

    spec_data = await fetch_spec_raw_async(urn, refresh=args.refresh)
    if args.json:
        print(json.dumps(spec_data, ensure_ascii=False, indent=2))
        return 0

    print(f"device: {device_label}")
    print(f"urn: {urn}")
    print(f"description: {spec_data.get('description') or '-'}")
    for service in spec_data.get("services", []):
        siid = service.get("iid")
        sname = short_urn_name(service.get("type", ""))
        sdesc = service.get("description") or ""
        print(f"\n[S {siid}] {sname} ({sdesc})")
        for prop in service.get("properties", []):
            piid = prop.get("iid")
            pname = short_urn_name(prop.get("type", ""))
            pdesc = prop.get("description") or ""
            acc = format_access(prop.get("access"))
            fmt = prop.get("format") or "-"
            extras = []
            if prop.get("unit") and prop["unit"] != "none":
                extras.append(f"unit={prop['unit']}")
            if prop.get("value-range"):
                extras.append(f"range={prop['value-range']}")
            if prop.get("value-list"):
                vals = ",".join(f"{v.get('value')}:{v.get('description')}" for v in prop["value-list"])
                extras.append(f"values=[{vals}]")
            extra_str = f" | {' '.join(extras)}" if extras else ""
            print(f"  P {siid}.{piid} | {pname} ({pdesc}) | access={acc} | fmt={fmt}{extra_str}")
        for act in service.get("actions", []):
            aiid = act.get("iid")
            aname = short_urn_name(act.get("type", ""))
            adesc = act.get("description") or ""
            in_piids = act.get("in") or []
            out_piids = act.get("out") or []
            print(f"  A {siid}.{aiid} | {aname} ({adesc}) | in={in_piids} | out={out_piids}")
    return 0


async def cmd_get(args: argparse.Namespace) -> int:
    did = args.did
    if not did.isdigit() and "." not in did:
        did = (await resolve_device_row_async(did))["did"]

    params = []
    for item in args.props:
        siid, piid = parse_pair(item, "property")
        params.append(MIoTGetPropertyParam(did=did, siid=siid, piid=piid))

    async def _run(client: MIoTHttpClient, _auth: dict[str, Any]):
        return await client.get_props_async(params)

    results = await with_http_client(_run)
    if args.json:
        print(json.dumps(results, ensure_ascii=False, indent=2))
    else:
        for res in results:
            print(
                f"{res.get('did', did)} | {res.get('siid')}.{res.get('piid')} | "
                f"code={res.get('code')} | value={json.dumps(res.get('value'), ensure_ascii=False)}"
            )
    has_err = any(res.get("code", 0) != 0 for res in results if isinstance(res, dict))
    return 1 if has_err else 0


async def cmd_set(args: argparse.Namespace) -> int:
    row: dict[str, Any] | None = None
    did = args.did
    try:
        row = await resolve_device_row_async(did, allow_fetch=not args.no_validate)
        did = row["did"]
    except CliError:
        if not args.no_validate:
            raise

    spec_data: dict[str, Any] | None = None
    if not args.no_validate and row and row.get("urn"):
        spec_data = await fetch_spec_raw_async(row["urn"])

    params = []
    for assignment in args.assignments:
        if "=" not in assignment:
            raise CliError(f"Invalid assignment `{assignment}`. Expected `<siid>.<piid>=<value>`, e.g. `2.1=true`.")
        lhs, rhs = assignment.split("=", 1)
        siid, piid = parse_pair(lhs, "property")
        prop_spec = find_property_spec(spec_data, siid, piid) if spec_data else None
        if not args.no_validate and spec_data is not None and prop_spec is None:
            raise CliError(f"Property `{siid}.{piid}` does not exist in device spec `{row['urn'] if row else ''}`.")
        value = coerce_and_validate_value(rhs, prop_spec, validate=not args.no_validate)
        params.append(MIoTSetPropertyParam(did=did, siid=siid, piid=piid, value=value))

    async def _run(client: MIoTHttpClient, _auth: dict[str, Any]):
        return await client.set_props_async(params)

    results = await with_http_client(_run)
    if args.json:
        print(json.dumps(results, ensure_ascii=False, indent=2))
    else:
        for res in results:
            print(f"{res.get('did', did)} | {res.get('siid')}.{res.get('piid')} | code={res.get('code')}")
    has_err = any(res.get("code", 0) != 0 for res in results if isinstance(res, dict))
    return 1 if has_err else 0


async def cmd_action(args: argparse.Namespace) -> int:
    did = args.did
    if not did.isdigit() and "." not in did:
        did = (await resolve_device_row_async(did))["did"]

    siid, aiid = parse_pair(args.action, "action")
    try:
        in_values = json.loads(args.in_args)
    except json.JSONDecodeError as exc:
        raise CliError(f"Invalid JSON for `--in`: {exc}") from exc
    if not isinstance(in_values, list):
        raise CliError("`--in` must be a JSON list, e.g. `[\"hello\"]`.")

    param = MIoTActionParam(did=did, siid=siid, aiid=aiid, in_=in_values)

    async def _run(client: MIoTHttpClient, _auth: dict[str, Any]):
        return await client.action_async(param)

    result = await with_http_client(_run)
    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        print(
            f"{result.get('did', did)} | {siid}.{aiid} | code={result.get('code')} | "
            f"out={json.dumps(result.get('out', []), ensure_ascii=False)} | latency={result.get('latency')}ms"
        )
    return 0 if result.get("code") == 0 else 1


async def cmd_scenes(args: argparse.Namespace) -> int:
    async def _run(client: MIoTHttpClient, _auth: dict[str, Any]):
        return await client.get_manual_scenes_async(fetch_share_home=args.shared)

    scenes = await with_http_client(_run)
    rows = [
        {
            "scene_id": s.scene_id,
            "scene_name": s.scene_name,
            "home_id": s.home_id,
            "room_id": s.room_id,
            "enable": s.enable,
        }
        for s in scenes.values()
    ]
    rows.sort(key=lambda item: (item.get("home_id") or "", item.get("scene_name") or "", item["scene_id"]))

    if args.json:
        print(json.dumps(rows, ensure_ascii=False, indent=2))
        return 0
    if not rows:
        print("No manual scenes found.")
        return 0
    print("scene_id | scene_name | home_id")
    for r in rows:
        print(f"{r['scene_id']} | {r['scene_name']} | {r['home_id']}")
    return 0


async def cmd_run_scene(args: argparse.Namespace) -> int:
    async def _run(client: MIoTHttpClient, _auth: dict[str, Any]):
        scenes = await client.get_manual_scenes_async(fetch_share_home=args.shared)
        target: MIoTManualSceneInfo | None = scenes.get(args.scene)
        if target is None:
            matches = [s for s in scenes.values() if s.scene_name == args.scene]
            if len(matches) == 1:
                target = matches[0]
            elif len(matches) > 1:
                ids = ", ".join(f"{s.scene_id} (home={s.home_id})" for s in matches)
                raise CliError(f"Multiple manual scenes named `{args.scene}`: {ids}. Specify a `scene_id`.")
        if target is None:
            raise CliError(f"Manual scene `{args.scene}` not found. Run `scenes` to list scenes.")
        ok = await client.run_manual_scene_async(target)
        return target, ok

    scene_info, ok = await with_http_client(_run)
    payload = {"scene_id": scene_info.scene_id, "scene_name": scene_info.scene_name, "ok": ok}
    if args.json:
        print(json.dumps(payload, ensure_ascii=False, indent=2))
    else:
        print(f"{scene_info.scene_id} | {scene_info.scene_name} | ok={ok}")
    return 0 if ok else 1


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="mijia-ctl",
        description="Control Xiaomi Mi Home devices via Xiaomi's official miloco-miot OAuth2 SDK.",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_login_url = sub.add_parser("login-url", help="Generate Xiaomi official OAuth2 URL and save pending state (non-blocking).")
    p_login_url.add_argument("--cloud-server", default=DEFAULT_CLOUD_SERVER, help="Xiaomi cloud region (default: cn).")
    p_login_url.add_argument("--redirect-uri", default=DEFAULT_REDIRECT_URI, help="Registered OAuth2 redirect URI.")
    p_login_url.add_argument("--json", action="store_true", help="Output JSON.")
    p_login_url.set_defaults(func=cmd_login_url)

    p_login_finish = sub.add_parser("login-finish", help="Complete OAuth2 login using the redirect URL or code pasted by the user.")
    p_login_finish.add_argument("code_or_url", help="Full redirect URL or raw authorization code.")
    p_login_finish.add_argument("--cloud-server", help="Override cloud region from pending login.")
    p_login_finish.add_argument("--redirect-uri", help="Override redirect URI from pending login.")
    p_login_finish.add_argument("--json", action="store_true", help="Output JSON.")
    p_login_finish.set_defaults(func=cmd_login_finish)

    p_login = sub.add_parser("login", help="Interactive OAuth2 login for manual terminal use.")
    p_login.add_argument("--cloud-server", default=DEFAULT_CLOUD_SERVER, help="Xiaomi cloud region (default: cn).")
    p_login.add_argument("--redirect-uri", default=DEFAULT_REDIRECT_URI, help="Registered OAuth2 redirect URI.")
    p_login.add_argument("--code", help="Authorization code or full redirect URL (optional non-interactive input).")
    p_login.set_defaults(func=cmd_login)

    p_status = sub.add_parser("status", help="Show current authentication status without printing secrets.")
    p_status.add_argument("--json", action="store_true", help="Output JSON.")
    p_status.set_defaults(func=cmd_status)

    p_homes = sub.add_parser("homes", help="List Mi Home homes and rooms.")
    p_homes.add_argument("--shared", action="store_true", help="Include shared homes.")
    p_homes.add_argument("--json", action="store_true", help="Output JSON.")
    p_homes.set_defaults(func=cmd_homes)

    p_devices = sub.add_parser("devices", help="List Mi Home devices.")
    p_devices.add_argument("--query", help="Filter by substring across name, model, urn, room, or did.")
    p_devices.add_argument("--room", help="Filter by room name substring.")
    p_devices.add_argument("--shared", action="store_true", help="Include shared homes.")
    p_devices.add_argument("--cached", action="store_true", help="Read cached device list instead of querying cloud.")
    p_devices.add_argument("--json", action="store_true", help="Output JSON.")
    p_devices.set_defaults(func=cmd_devices)

    p_spec = sub.add_parser("spec", help="Inspect a device's MIoT-spec properties and actions.")
    p_spec.add_argument("target", help="Device did, exact device name, or MIoT-spec URN.")
    p_spec.add_argument("--refresh", action="store_true", help="Ignore local spec cache and re-fetch from miot-spec.org.")
    p_spec.add_argument("--json", action="store_true", help="Output raw spec JSON.")
    p_spec.set_defaults(func=cmd_spec)

    p_get = sub.add_parser("get", help="Read one or more device properties.")
    p_get.add_argument("did", help="Device did or exact device name.")
    p_get.add_argument("props", nargs="+", help="Property coordinates as `<siid>.<piid>`, e.g. `2.1`.")
    p_get.add_argument("--json", action="store_true", help="Output JSON.")
    p_get.set_defaults(func=cmd_get)

    p_set = sub.add_parser("set", help="Set one or more writable device properties.")
    p_set.add_argument("did", help="Device did or exact device name.")
    p_set.add_argument("assignments", nargs="+", help="Property assignments as `<siid>.<piid>=<value>`, e.g. `2.1=true`.")
    p_set.add_argument("--no-validate", action="store_true", help="Skip local spec type/range/access validation.")
    p_set.add_argument("--json", action="store_true", help="Output JSON.")
    p_set.set_defaults(func=cmd_set)

    p_action = sub.add_parser("action", help="Invoke a device action.")
    p_action.add_argument("did", help="Device did or exact device name.")
    p_action.add_argument("action", help="Action coordinates as `<siid>.<aiid>`, e.g. `5.1`.")
    p_action.add_argument("--in", dest="in_args", default="[]", help="JSON list of input arguments (default: `[]`).")
    p_action.add_argument("--json", action="store_true", help="Output JSON.")
    p_action.set_defaults(func=cmd_action)

    p_scenes = sub.add_parser("scenes", help="List Mi Home manual scenes.")
    p_scenes.add_argument("--shared", action="store_true", help="Include shared homes.")
    p_scenes.add_argument("--json", action="store_true", help="Output JSON.")
    p_scenes.set_defaults(func=cmd_scenes)

    p_run_scene = sub.add_parser("run-scene", help="Trigger a Mi Home manual scene by scene_id or exact name.")
    p_run_scene.add_argument("scene", help="Manual scene_id or exact scene_name.")
    p_run_scene.add_argument("--shared", action="store_true", help="Include shared homes.")
    p_run_scene.add_argument("--json", action="store_true", help="Output JSON.")
    p_run_scene.set_defaults(func=cmd_run_scene)

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return asyncio.run(args.func(args))
    except CliError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return exc.exit_code
    except (MIoTOAuth2Error, MIoTHttpError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    raise SystemExit(main())
