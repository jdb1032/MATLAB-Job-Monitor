"""Read-only dashboard for MATLAB job status snapshots on the same Windows PC."""
import argparse
import ctypes as ct
from ctypes import wintypes as win
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from ipaddress import IPv4Address
import json
import os
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parent
ASSETS = {
    "/": ("index.html", "text/html; charset=utf-8"),
    "/dashboard.css": ("dashboard.css", "text/css; charset=utf-8"),
    "/dashboard.js": ("dashboard.js", "text/javascript; charset=utf-8"),
}
STATES = {"Running", "Completed", "Failed"}


class WindowsProcesses:
    def __init__(self):
        kernel = ct.WinDLL("kernel32", use_last_error=True)
        self.open = kernel.OpenProcess
        self.open.argtypes = (win.DWORD, win.BOOL, win.DWORD)
        self.open.restype = win.HANDLE
        self.times = kernel.GetProcessTimes
        self.times.argtypes = (win.HANDLE,) + (ct.POINTER(win.FILETIME),) * 4
        self.times.restype = win.BOOL
        self.wait = kernel.WaitForSingleObject
        self.wait.argtypes = (win.HANDLE, win.DWORD)
        self.wait.restype = win.DWORD
        self.close = kernel.CloseHandle
        self.close.argtypes = (win.HANDLE,)
        self.close.restype = win.BOOL

    def state(self, pid, expected_creation):
        # Query creation time to distinguish the original process from a reused PID.
        handle = self.open(0x1000 | 0x00100000, False, pid)  # Query + synchronize
        if not handle:
            return "ended" if ct.get_last_error() == 87 else "unknown"
        try:
            created, exited, kernel, user = (win.FILETIME() for _ in range(4))
            if not self.times(handle, ct.byref(created), ct.byref(exited),
                              ct.byref(kernel), ct.byref(user)):
                return "unknown"
            actual_creation = (created.dwHighDateTime << 32) | created.dwLowDateTime
            if actual_creation != int(expected_creation):
                return "ended"
            result = self.wait(handle, 0)
            if result == 0:  # WAIT_OBJECT_0
                return "ended"
            return "alive" if result == 258 else "unknown"  # WAIT_TIMEOUT
        finally:
            self.close(handle)


def read_snapshot(path):
    with path.open("rb") as file:
        data = file.read(512 * 1024 + 1)
    if len(data) > 512 * 1024:
        raise ValueError("Status file too large")
    job = json.loads(data, parse_constant=reject_json_constant)
    if not isinstance(job, dict) or job.get("version") != 1 or job.get("id") != path.stem:
        raise ValueError("Unrecognized job snapshot")
    if job.get("state") not in STATES:
        raise ValueError("Unrecognized job state")
    for key in ("name", "stage", "started_at", "updated_at", "finished_at",
                "eta_at", "output_folder", "error"):
        if not isinstance(job.get(key), str):
            raise ValueError(f"Invalid {key}")
    pid, created = job.get("pid"), job.get("process_created")
    if type(pid) is not int or not 0 < pid <= 0xFFFFFFFF:
        raise ValueError("Invalid PID")
    if not isinstance(created, str) or not created.isascii() or not created.isdecimal() or len(created) > 20:
        raise ValueError("Invalid process creation time")
    progress = job.get("progress")
    if progress is not None and (type(progress) not in (int, float) or not 0 <= progress <= 100):
        raise ValueError("Invalid progress")
    logs = job.get("logs")
    if not isinstance(logs, list) or len(logs) > 30 or any(
        not isinstance(entry, dict) or not isinstance(entry.get("time"), str)
        or not isinstance(entry.get("message"), str) for entry in logs
    ):
        raise ValueError("Invalid log entries")
    job["logs"] = [{"time": entry["time"], "message": entry["message"]} for entry in logs]
    fields = (
        "id", "name", "state", "stage", "started_at", "updated_at", "finished_at", "eta_at",
        "progress", "output_folder", "pid", "process_created", "error", "logs",
    )
    job["progress"] = progress
    return {field: job[field] for field in fields}


def reject_json_constant(value):
    raise ValueError(f"Unexpected JSON constant {value}")


def collect_jobs(status_dir, processes):
    jobs, unreadable = [], 0
    process_states = {}
    for path in status_dir.glob("*.json"):
        if path.is_symlink():
            continue
        try:
            job = read_snapshot(path)
            if job["state"] == "Running":
                identity = (job["pid"], job["process_created"])
                if identity not in process_states:
                    process_states[identity] = processes.state(*identity)
                process_state = process_states[identity]
                if process_state == "ended":
                    # A successful terminal write may have landed after the first read.
                    job = read_snapshot(path)
                    if job["state"] == "Running":
                        job.update(state="Failed", eta_at="", exit_inferred=True,
                                   error="MATLAB exited before recording a final status.")
                elif process_state == "unknown":
                    job["process_check_unavailable"] = True
            job.pop("pid")
            job.pop("process_created")
            jobs.append(job)
        except FileNotFoundError:
            continue
        except (OSError, ValueError, TypeError, RecursionError):
            unreadable += 1
    jobs.sort(key=lambda job: (job["state"] == "Running", job["updated_at"]), reverse=True)
    return {"jobs": jobs, "unreadable": unreadable,
            "server_time": datetime.now(timezone.utc).isoformat()}


class DashboardHandler(BaseHTTPRequestHandler):
    timeout = 5

    def reply(self, body, content_type, status=200):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy",
                         "default-src 'self'; frame-ancestors 'none'; base-uri 'none'")
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_GET(self):
        # Restrict Host to the address being served, plus localhost on loopback.
        if self.headers.get("Host", "").lower() not in self.server.allowed_hosts:
            self.reply(b"Invalid Host header", "text/plain", 400)
            return
        try:
            path = urlsplit(self.path).path
        except ValueError:
            self.reply(b"Invalid request path", "text/plain", 400)
            return
        if path == "/api/jobs":
            try:
                state = collect_jobs(self.server.status_dir, self.server.processes)
            except OSError:
                self.reply(b"Cannot read the status folder", "text/plain", 503)
                return
            self.reply(json.dumps(state, allow_nan=False).encode("utf-8"), "application/json")
        elif path in ASSETS:
            filename, content_type = ASSETS[path]
            self.reply((ROOT / "web" / filename).read_bytes(), content_type)
        else:
            self.reply(b"Not found", "text/plain", 404)

    def log_message(self, format, *args):
        # The browser polls regularly. Keep the terminal focused on startup errors.
        pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bind", type=IPv4Address, default=IPv4Address("127.0.0.1"),
                        help="IPv4 address on this PC. Default: loopback only.")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--status-dir", type=Path,
                        default=Path(os.environ.get("MATLAB_JOB_STATUS_DIR") or ROOT / "status"))
    args = parser.parse_args()
    if os.name != "nt":
        parser.error("This version uses Windows process monitoring and requires Windows.")
    if args.bind.is_unspecified:
        parser.error("Specify the PC's Wi-Fi IPv4 address or use the loopback default.")
    if not 1 <= args.port <= 65535:
        parser.error("--port must be between 1 and 65535.")

    status_dir = args.status_dir.resolve()
    try:
        status_dir.mkdir(parents=True, exist_ok=True)
        with ThreadingHTTPServer((str(args.bind), args.port), DashboardHandler) as server:
            hosts = [str(args.bind)]
            if str(args.bind) == "127.0.0.1":
                hosts.append("localhost")
            server.allowed_hosts = {f"{host}:{args.port}" for host in hosts}
            if args.port == 80:
                server.allowed_hosts.update(hosts)
            server.status_dir = status_dir
            server.processes = WindowsProcesses()
            print(f"Dashboard: http://{args.bind}:{args.port}/", flush=True)
            print(f"Status folder: {status_dir}", flush=True)
            try:
                server.serve_forever()
            except KeyboardInterrupt:
                pass
    except OSError as error:
        parser.exit(1, f"Cannot start dashboard: {error}\n")


if __name__ == "__main__":
    main()
