import json
import os
import select
import secrets
import subprocess
import sys
import threading
import time
from contextlib import suppress
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class BlankPage(BaseHTTPRequestHandler):
    # about:blank windows have separate opaque origins and cannot share a channel.
    def do_GET(self):
        body = b'<!doctype html><meta charset="utf-8"><title>Tern Music</title>'
        self.send_response(200)
        self.send_header('Content-Type', 'text/html')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def tern(command, *args):
    result = subprocess.run(['tern', command, *window, *args], capture_output=True,
                            text=True, timeout=12, check=True)
    return json.loads(result.stdout)


def browser(op, **params):
    answer = tern('browser', '--timeout', '8', json.dumps(dict(op=op, **params)))
    if 'error' in answer:
        raise RuntimeError(answer['error'])
    return answer['ok']


pending_close = set()


def close(block):
    if block is None:
        return
    try:
        browser('close', block=block)
    except errors:
        pending_close.add(block)
    else:
        pending_close.discard(block)


def retry_close(panes):
    for block in tuple(pending_close):
        if block not in panes:
            pending_close.discard(block)
        else:
            close(block)


def open_view(owner, corner, mirror=False):
    block = browser('open', owner=owner, url=url, corner=corner)['block']
    try:
        # Remote Tern rewrites the loopback port, so wait for the page rather than the URL.
        deadline = time.monotonic() + 5
        while browser('eval', block=block, function='() => document.title')['value'] != 'Tern Music':
            if time.monotonic() >= deadline:
                raise RuntimeError('player page did not load')
            time.sleep(0.05)
        setup = ui + '\nmountMirror(channel);' if mirror else 'window.musicChannel = channel;'
        js = f'() => {{ const channel = new BroadcastChannel("{channel_name}"); {setup} return true; }}'
        browser('eval', block=block, function=js)
        if mirror:
            browser('release', block=block)
        return block
    except Exception:
        close(block)
        raise


def layout():
    sessions = tern('ls', '--json')['sessions']
    tabs = [t for s in sessions for t in s['tabs']]
    active = next((t for s in sessions if s['shown'] for t in s['tabs'] if t['shown']), None)
    panes = {b['id']: (t, b) for t in tabs for b in t['blocks']}
    return active, panes


def focused(tab):
    if not tab:
        return None
    panes = [b for b in tab['blocks'] if not b.get('pip')]
    return next((b['id'] for b in panes if b['focused']), panes[0]['id'] if panes else None)


def layout_updates():
    # Reconcile periodically even if an event was lost during a remote reconnect.
    while True:
        with subprocess.Popen(['tern', 'events', *window, '--filter', 'layout_changed,pane_closed'],
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as events:
            try:
                yield
                while True:
                    if select.select([events.stdout], [], [], 8)[0]:
                        time.sleep(0.12)
                        if not os.read(events.stdout.fileno(), 65536):
                            break
                    yield
            finally:
                events.terminate()
        time.sleep(1)


def update_view(active, home, source, view):
    # Never move the audio block: Tern's pip command clears zoom on the destination.
    target = focused(active)
    if not target:
        return view
    mirror, destination, _ = view
    owner = source['pip']['owner']
    if active['id'] == home['id'] and (not active['zoomed'] or target == owner):
        close(mirror)
        return None, None, None

    key = (active['id'], target if active['zoomed'] else None)
    if key == destination:
        return view
    replacement = open_view(target, source['pip']['corner'], mirror=True)
    close(mirror)
    return replacement, key, target


def track(player):
    view = (None, None, None)
    retry_delay = 1
    updates = layout_updates()
    try:
        while True:
            if retry_delay == 1:
                next(updates)
            try:
                active, panes = layout()
                retry_close(panes)
                if player not in panes or not panes[player][1].get('pip'):
                    return
                mirror, destination, mirror_owner = view
                if mirror is not None:
                    if mirror not in panes:
                        if mirror_owner in panes:
                            close(player)
                            view = (None, None, None)
                            return
                        view = (None, None, None)
                    else:
                        pip = panes[mirror][1].get('pip')
                        if pip:
                            view = (mirror, destination, pip['owner'])
                home, source = panes[player]
                view = update_view(active, home, source, view)
                retry_delay = 1
            except errors:
                time.sleep(retry_delay)
                retry_delay = min(8, retry_delay * 2)
    finally:
        updates.close()
        close(view[0])
        for delay in (1, 2, 4):
            if not pending_close:
                break
            time.sleep(delay)
            with suppress(*errors):
                retry_close(layout()[1])


errors = (subprocess.SubprocessError, OSError, ValueError, KeyError, RuntimeError)
window = sys.argv[2:]
ui = sys.stdin.read() + '\n' + Path(__file__).with_name('mirror.js').read_text()
channel_name = secrets.token_hex(24)
with ThreadingHTTPServer(('127.0.0.1', 0), BlankPage) as server:
    url = f'http://127.0.0.1:{server.server_port}/'
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        active_tab, _ = layout()
        player = open_view(focused(active_tab) or int(sys.argv[1]), 'br')
    except errors as error:
        print('Cannot open music player:', error, flush=True)
        sys.exit(1)
    print(player, flush=True)
    sys.stdout.close()
    track(player)
