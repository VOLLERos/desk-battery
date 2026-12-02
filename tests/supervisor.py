"""Use the shipped launcher with ordinary-user child processes and a private fake battery."""
import http.server
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import socketserver
import subprocess
import sys
import tempfile
import time


def fixture():
    assert os.getuid() != 0
    base = Path(sys.argv[0]).parent
    state = base / "state"
    def record(msg):
        with (state/"events").open("a") as out:
            print(msg, file=out)
    if sys.argv[1] == "check-exclusive":
        sys.exit(75 if (state/"conflict").exists() else 0)
    role = sys.argv[-1]
    (state/(role+".pid")).write_text(str(os.getpid()))
    def stop(*_):
        record(role+"-terminated")
        sys.exit(0)
    signal.signal(signal.SIGTERM, stop)
    if role == "broker":
        with socket.socket(socket.AF_UNIX) as server:
            server.bind(str(base/"client/control.sock"))
            signal.pause()
    elif role == "policy-session":
        signal.pause()
    else:
        assert role == "daemon" and sys.argv[3:5] == ["--daemon-socket", str(base/"ipc/control.sock")]
        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, *_): pass
            def reply(self, value):
                self.send_response(200)
                self.end_headers()
                self.wfile.write(json.dumps(value).encode())
            def do_GET(self):
                if self.path == "/compatibility":
                    self.reply(dict(adapterControl=True, calibration=True))
                elif self.path == "/telemetry?power=0":
                    self.reply(dict(calibration=dict(canCancel=True)))
                elif self.path == "/config":
                    self.reply(dict(chargeOnceTarget=100))
                elif self.path == "/adapter":
                    record("adapter-readback")
                    self.reply(not (state/"fault").exists())
            def do_POST(self):
                assert self.path in ["/calibration/cancel", "/charge-once/cancel"]
                record(self.path)
                self.reply("ok")
            def do_PUT(self):
                assert self.path == "/adapter" and self.rfile.read(int(self.headers["Content-Length"])) == b"true"
                record("restore")
                self.reply("ok")
        with socketserver.UnixStreamServer(sys.argv[4], Handler) as server:
            server.serve_forever()


def until(check):
    for _ in range(200):
        if check(): return
        time.sleep(.05)
    raise AssertionError("timeout: " + str(check))


def test():
    assert os.getuid() != 0
    for mode in ["term", "launcher-killed", "worker-killed", "conflict", "bad-readback"]:
        with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
            base = Path(tmp)
            for name in ["ipc", "client", "state"]:
                (base/name).mkdir(mode=0o700)
            state = base/"state"
            launcher = base/"run-session"
            shutil.copy2(Path(__file__).resolve().parents[1]/"charge-control/run-session", launcher)
            for name in ["batt", "charge-hold"]:
                tool = base/name
                tool.write_text("#!" + sys.executable + "\n" + Path(__file__).read_text())
                tool.chmod(0o700)
            proc = subprocess.Popen([launcher], start_new_session=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            try:
                until(lambda: (state/"policy-session.pid").exists())
                pids = [int((state/(name+".pid")).read_text()) for name in ["broker", "policy-session", "daemon"]]
                worker = os.getpgid(pids[-1])
                assert worker != proc.pid and worker == os.getpgid(pids[0])
                if mode == "conflict": (state/"conflict").touch()
                elif mode == "launcher-killed": proc.kill()
                elif mode == "worker-killed": os.kill(worker, signal.SIGKILL)
                else:
                    if mode == "bad-readback": (state/"fault").touch()
                    proc.terminate()
                out, _ = proc.communicate(timeout=20)
                assert proc.returncode == {"launcher-killed": -9, "worker-killed": 1, "bad-readback": 1}.get(mode, 0), (mode, out)
                events = (state/"events").read_text().splitlines()
                assert "daemon-terminated" in events, (mode, events)
                if mode != "worker-killed":
                    assert events[-5:] == ["/calibration/cancel", "/charge-once/cancel", "restore", "adapter-readback", "daemon-terminated"], (mode, events)
                pending = mode in ["bad-readback", "worker-killed"]
                assert (state/"session-active").exists() == pending
                for pid in pids:
                    try: os.kill(pid, 0)
                    except ProcessLookupError: continue
                    raise AssertionError(("orphan", mode, pid))
            finally:
                if proc.poll() is None:
                    proc.terminate()
                    proc.wait(timeout=20)
    print("通过：停止、竞争、启动器 SIGKILL 后恢复并清场；工作进程 SIGKILL 无孤儿，读回失败保留未恢复标记。")


if Path(sys.argv[0]).name in ["batt", "charge-hold"]: fixture()
else: test()
