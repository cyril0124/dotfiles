import errno
import fcntl
from contextlib import contextmanager
from hashlib import sha256
from http.client import HTTPConnection, HTTPException, HTTPResponse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import socket
import subprocess
import sys
from time import monotonic, sleep
from threading import Lock, Thread
from urllib.parse import urlencode, urlsplit

ASSETS = Path(__file__).with_suffix("")
CLI = Path(__file__).with_name("code-server.py")
SERVICE_VERSION = "3"
PROXY_ROUTE = re.compile(r"/proxy/([1-9][0-9]{0,4})(/[^#]*)\Z")
HOP_HEADERS = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te",
               "trailer", "transfer-encoding", "upgrade"}


def runtime_directory():
    root = Path(os.environ.get("XDG_RUNTIME_DIR") or "/tmp")
    directory = root / f"code-server-dashboard-{os.getuid()}"
    directory.mkdir(mode=0o700, exist_ok=True)
    info = directory.lstat()
    if directory.is_symlink() or not directory.is_dir() or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise RuntimeError("Dashboard runtime directory must be private")
    return directory


@contextmanager
def lifecycle_lock():
    with (runtime_directory() / "lifecycle.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def load_service(path):
    try:
        state = json.loads(path.read_text())
        if (type(state["port"]) is int and 0 < state["port"] <= 65535
                and isinstance(state["token"], str) and state["token"]):
            return state
    except (FileNotFoundError, ValueError, TypeError, KeyError):
        pass
    return None


def port_listening(port):
    with socket.socket() as probe:
        probe.settimeout(0.2)
        return probe.connect_ex(("127.0.0.1", port)) == 0


def control(state, method, timeout=0.6, *, version=None):
    if not state:
        return False
    connection = HTTPConnection("127.0.0.1", state["port"], timeout=timeout)
    try:
        connection.request(method, "/control", headers={"Authorization": f"Bearer {state['token']}"})
        response = connection.getresponse()
        return response.status == 204 and (version is None or response.getheader('Dashboard-Version') == version)
    except (OSError, HTTPException):
        return False
    finally:
        connection.close()


def bind_listener(preferred_port=None):
    digits = '412356789'
    repeated = [int(digit * 4) for digit in digits]
    patterned = [int(pattern) for a in '123456789' for b in '0123456789' if a != b
                 for pattern in (a + a + b + b, (a + b) * 2)]
    candidates = (*repeated, *patterned, 0)
    for port in (preferred_port, *candidates) if preferred_port else candidates:
        listener = socket.socket()
        try:
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            listener.bind(("127.0.0.1", port))
            listener.listen()
            return listener
        except OSError as error:
            listener.close()
            if not port or error.errno not in (errno.EADDRINUSE, errno.EACCES):
                raise


def dashboard_port():
    directory = runtime_directory()
    state_file = directory / "service.json"
    with (directory / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state = load_service(state_file)
        preferred_port = None
        if control(state, "GET", version=SERVICE_VERSION):
            return state["port"]
        if control(state, "GET"):
            if not control(state, "POST", timeout=25):
                raise RuntimeError("Dashboard did not accept the upgrade shutdown")
            wait_for_port_release(state["port"])
            preferred_port = state["port"]
        elif state and port_listening(state["port"]):
            raise RuntimeError("Dashboard listener did not respond")
        with bind_listener(preferred_port) as listener, (directory / "server.log").open("ab") as log:
            port = listener.getsockname()[1]
            state = {"port": port, "token": secrets.token_urlsafe(32)}
            pending = state_file.with_suffix(".tmp")
            pending.write_text(json.dumps(state))
            pending.replace(state_file)
            subprocess.Popen([sys.executable, str(Path(__file__).resolve()), "serve", str(listener.fileno())],
                             pass_fds=(listener.fileno(),), start_new_session=True,
                             stdin=subprocess.DEVNULL, stdout=log, stderr=log)
            if not control(state, "GET"):
                raise RuntimeError(f"Dashboard did not respond; see {directory / 'server.log'}")
            return port


def wait_for_port_release(port):
    deadline = monotonic() + 2
    while port_listening(port):
        if monotonic() >= deadline:
            raise RuntimeError("Dashboard did not release its listening port")
        sleep(0.05)


def stop_dashboard():
    directory = runtime_directory()
    state_file = directory / "service.json"
    with (directory / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state = load_service(state_file)
        if state and port_listening(state["port"]):
            control(state, "POST", timeout=25)
            wait_for_port_release(state["port"])
        state_file.unlink(missing_ok=True)


class Dashboard(ThreadingHTTPServer):
    def __init__(self, listener, state, manager):
        super().__init__(listener.getsockname(), Handler, bind_and_activate=False)
        self.socket.close()
        self.socket = listener
        self.state = state
        self.manager = manager
        self.action_lock = Lock()
        self.stopping = False
        self.projects = {}
        self.boot_time = next(int(line.split()[1]) for line in Path('/proc/stat').read_text().splitlines()
                              if line.startswith('btime '))

    def sessions(self):
        sessions = []
        for directory, processes in sorted(self.manager['discover_sessions']().items()):
            try:
                self.manager['require_private_directory'](directory.parent)
                self.manager['require_private_directory'](directory)
                marker = directory / '.managed'
                state = directory / '.session.json'
                if marker.is_symlink() or not marker.is_file() or state.is_symlink():
                    continue
                record = json.loads(state.read_text())
                process = (record['pid'], record['start'])
                if process not in processes:
                    continue
                handle = self.manager['session_handle'](state, {process}, clean_stale=False)
                if handle is None:
                    continue
                try:
                    port = self.manager['ready_port'](handle, directory / 'server.log', 0)
                finally:
                    os.close(handle)
            except self.manager['SESSION_ERRORS']:
                continue
            project = directory.parent.parent
            query = urlencode({'folder': str(project)})
            started = self.boot_time + int(record['start']) / os.sysconf('SC_CLK_TCK')
            key = sha256(os.fsencode(directory) + f"\0{record['pid']}:{record['start']}".encode()).hexdigest()
            row = dict(id=key, slug=directory.name, project=str(project), port=port, started_at=started,
                       browser=f'/proxy/{port}/?{query}')
            sessions.append((row, (record['pid'], record['start'])))
        self.projects = {row['port']: (Path(row['project']) / '.code-server' / row['slug'], process)
                         for row, process in sessions}
        return sessions

    def project_process(self, port):
        if port not in self.projects:
            self.sessions()
        project = self.projects.get(port)
        if project is None:
            return None
        directory, process = project
        try:
            handle = self.manager['session_handle'](directory / '.session.json', {process}, clean_stale=False)
        except self.manager['SESSION_ERRORS']:
            return None
        if handle is None:
            return None
        os.close(handle)
        return process

    def change_session(self, action, key):
        with lifecycle_lock(), self.action_lock:
            if self.stopping:
                raise RuntimeError('Dashboard is stopping.')
            for row, process in self.sessions():
                if row['id'] == key:
                    if self.manager['manage_project'](action, Path(row['project']), expected_processes={process}, slug=row['slug']):
                        return
                    break
            raise RuntimeError('Session changed. Refresh the Dashboard.')

    def close_all(self, stop):
        with self.action_lock:
            if self.stopping:
                raise RuntimeError('Dashboard is stopping.')
            result = self.manager['close_all_sessions']()
            self.stopping = stop and not result['failed']
            return {**result, 'dashboard_stopped': self.stopping}


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def log_message(self, *_):
        pass

    def setup(self):
        self.request.settimeout(5)
        super().setup()

    def send_content(self, status, body=b'', content_type='text/plain; charset=utf-8'):
        self.send_response(status)
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Connection', 'close')
        self.close_connection = True
        self.send_header('Content-Type', content_type)
        self.send_header('Cache-Control', 'no-store')
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('X-Frame-Options', 'DENY')
        self.send_header('Cross-Origin-Resource-Policy', 'same-origin')
        if status == 204:
            self.send_header('Dashboard-Version', SERVICE_VERSION)
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def send_json(self, result):
        self.send_content(200, json.dumps(result).encode(), 'application/json')

    def route(self):
        port = self.server.state['port']
        host = self.headers.get('Host')
        if host not in {f'127.0.0.1:{port}', f'localhost:{port}'}:
            return None
        if self.headers.get('Sec-Fetch-Site') in {'cross-site', 'same-site'}:
            return None
        return self.path

    def is_control_request(self):
        expected = f"Bearer {self.server.state['token']}"
        return secrets.compare_digest(self.headers.get('Authorization', '').encode(), expected.encode())

    def is_owner(self):
        host, port = self.client_address
        address, local_port = self.connection.getsockname()
        try:
            peers = subprocess.check_output(['ss', '-Htne', 'state', 'established', 'src', f'{host}:{port}',
                                             'and', 'dst', f'{address}:{local_port}'],
                                            text=True, timeout=2, stderr=subprocess.DEVNULL)
        except (OSError, subprocess.SubprocessError):
            return False
        uid = re.search(r'\buid:(\d+)\b', peers)
        return bool(peers.strip()) and int(uid[1] if uid else 0) == os.getuid()

    def proxy_project(self, route):
        match = PROXY_ROUTE.fullmatch(route)
        if not match or match[2].startswith('//'):
            self.send_content(404)
            return
        port = int(match[1])
        origin = self.headers.get('Origin')
        if (origin and urlsplit(origin).netloc != self.headers.get('Host')) or not self.is_owner():
            self.send_content(403)
            return
        process = self.server.project_process(port)
        if process is None:
            self.send_content(404, b'Code Server session is no longer running.')
            return
        connection = HTTPConnection('127.0.0.1', port, timeout=10)
        try:
            connection.connect()
            if not upstream_matches(connection.sock, process):
                self.send_content(502, b'Code Server connection could not be verified.')
                return
            self.forward_project(connection, match[2])
        except (OSError, HTTPException, ValueError):
            if not getattr(self, 'forwarding', False):
                self.send_content(502, b'Could not reach Code Server.')
        finally:
            connection.close()

    def forward_project(self, connection, path):
        upgrade = self.headers.get('Upgrade', '').lower() == 'websocket'
        connection_tokens = {token.strip().lower() for token in self.headers.get('Connection', '').split(',')}
        headers = {name: value for name, value in self.headers.items()
                   if name.lower() not in HOP_HEADERS | connection_tokens | {'expect'}}
        if self.headers.get('Transfer-Encoding'):
            self.send_content(400, b'Chunked requests are unsupported.')
            return
        length = int(self.headers.get('Content-Length', '0'))
        if length < 0:
            self.send_content(400)
            return
        if upgrade:
            headers.update(Connection='Upgrade', Upgrade='websocket')
        else:
            headers['Connection'] = 'close'
        self.close_connection = True
        body = self.read_project_body(length) if length else None
        connection.request(self.command, path, body=body, headers=headers)
        if upgrade:
            # HTTPResponse preserves any WebSocket frames buffered with the handshake.
            response = HTTPResponse(connection.sock)
            response.begin()
        else:
            response = connection.getresponse()
        with response:
            self.forwarding = True
            self.send_response_only(response.status, response.reason)
            if response.status != 101:
                self.send_header('Connection', 'close')
            for name, value in response.getheaders():
                if response.status == 101 or name.lower() not in HOP_HEADERS | {'service-worker-allowed'}:
                    self.send_header(name, value)
            self.end_headers()
            if response.status == 101:
                self.connection.settimeout(None)
                connection.sock.settimeout(None)
                Thread(target=relay, args=(self.rfile, connection.sock, self.connection), daemon=True).start()
                relay(response.fp, self.connection, connection.sock)
            elif self.command != 'HEAD':
                while data := response.read(65536):
                    self.wfile.write(data)

    def read_project_body(self, remaining):
        while remaining:
            chunk = self.rfile.read(min(remaining, 65536))
            if not chunk:
                raise OSError('Incomplete request body')
            remaining -= len(chunk)
            yield chunk

    def proxy_method(self):
        route = self.route()
        if route and route.startswith('/proxy/'):
            self.proxy_project(route)
        else:
            self.send_content(404)

    do_HEAD = do_PUT = do_PATCH = do_DELETE = do_OPTIONS = proxy_method

    def do_GET(self):
        route = self.route()
        if route == '/control' and self.is_control_request() and not self.server.stopping:
            self.send_content(204)
        elif route == '/sessions.json':
            if not self.is_owner():
                self.send_content(403)
                return
            self.send_json([row for row, _ in self.server.sessions()])
        elif route and route.startswith('/proxy/'):
            self.proxy_project(route)
        elif route in ('/', '/dashboard.js'):
            asset, content_type = ('index.html', 'text/html') if route == '/' else ('dashboard.js', 'text/javascript')
            self.send_content(200, (ASSETS / asset).read_bytes(), content_type + '; charset=utf-8')
        else:
            self.send_content(404)

    def do_POST(self):
        route = self.route()
        if route and route.startswith('/proxy/'):
            self.proxy_project(route)
            return
        if route == '/control' and self.is_control_request():
            with self.server.action_lock:
                self.server.stopping = True
            self.send_content(204)
            Thread(target=self.server.shutdown, daemon=True).start()
            return
        if not route or self.headers.get('Origin') != f"http://{self.headers.get('Host')}" or not self.is_owner():
            self.send_content(403)
            return
        action = re.fullmatch(r'/(close|restart)/([a-f0-9]{64})', route)
        try:
            if action:
                self.server.change_session(*action.groups())
                self.send_content(204)
            elif route in ('/close-all', '/close-and-stop'):
                with lifecycle_lock():
                    result = self.server.close_all(route == '/close-and-stop')
                    try:
                        self.send_json(result)
                    finally:
                        if result['dashboard_stopped']:
                            self.server.socket.close()
                            try:
                                state_file = runtime_directory() / 'service.json'
                                if load_service(state_file) == self.server.state:
                                    state_file.unlink(missing_ok=True)
                            finally:
                                Thread(target=self.server.shutdown, daemon=True).start()
            else:
                self.send_content(404)
        except self.server.manager['SESSION_ERRORS'] as error:
            self.send_content(409, str(error).encode())


def upstream_matches(connection, process):
    host, port = connection.getpeername()
    local_host, local_port = connection.getsockname()
    command = ['ss', '-Htnp', 'state', 'established', 'src', f'{host}:{port}',
               'and', 'dst', f'{local_host}:{local_port}']
    try:
        for _ in range(3):
            peers = subprocess.check_output(command, text=True, timeout=1, stderr=subprocess.DEVNULL)
            pids = re.findall(r'\bpid=(\d+),', peers)
            if pids:
                break
        for owner in pids:
            pid = int(owner)
            while pid > 1:
                fields = Path(f'/proc/{pid}/stat').read_text().rsplit(')', 1)[1].split()
                if (pid, fields[19]) == process:
                    return True
                pid = int(fields[1])
    except (OSError, subprocess.SubprocessError, IndexError, ValueError):
        return False
    return False


def relay(source, destination, other):
    try:
        while data := source.read1(65536):
            destination.sendall(data)
    except (OSError, ValueError):
        pass
    finally:
        for connection in (destination, other):
            try:
                connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


if __name__ == '__main__':
    os.umask(0o077)
    if sys.argv[1] == 'stop':
        with lifecycle_lock():
            stop_dashboard()
    else:
        state = json.loads((runtime_directory() / 'service.json').read_text())
        with Dashboard(socket.socket(fileno=int(sys.argv[2])), state, runpy.run_path(str(CLI))) as server:
            server.serve_forever(poll_interval=0.05)
