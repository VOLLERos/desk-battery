"""Exercise the real client transport against a temporary Unix socket, without a hardware daemon."""
import hashlib
import http.server
import json
import os
import socketserver
import re
import time
from pathlib import Path
import subprocess
import sys
import tempfile
import threading

expected = [
    ("PUT", "/limit", 85), ("POST", "/charge-once/full", None), ("POST", "/charge-once/cancel", None),
    ("PUT", "/adapter/disable", "20m"), ("PUT", "/adapter", True),
    ("POST", "/calibration/start", None), ("POST", "/calibration/cancel", None),
    ("PUT", "/magsafe-led", "enabled"), ("PUT", "/magsafe-led", "disabled"),
    ("PUT", "/disable-charging-pre-sleep", True), ("PUT", "/disable-charging-pre-sleep", False),
    ("PUT", "/lower-limit-delta", 5), ("PUT", "/limit", 90), ("PUT", "/limit", 95)
]
calls = []
config = {"limit": 80}
capabilities = dict(chargingControl=True, adapterControl=True, magSafeLED=True,
                    calibration=True, sleepHooks=True, chargeControlMode="legacy")


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, value, code=200):
        self.send_response(code)
        self.end_headers()
        self.wfile.write(json.dumps(value, ensure_ascii=False).encode())

    def do_GET(self):
        self.reply({"/compatibility": capabilities, "/config": config}[self.path])

    def write_request(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        value = json.loads(body) if body else None
        calls.append((self.command, self.path, value))
        fields = {"/lower-limit-delta": "lowerLimitDelta", "/disable-charging-pre-sleep": "disableChargingPreSleep",
                  "/magsafe-led": "controlMagSafeLED"}
        if self.path in fields:
            config[fields[self.path]] = value
        if self.path == "/adapter/disable":
            config["adapterDisableUntil"] = "2026-11-30T12:00:00+09:00"
        if self.path == "/adapter":
            config.pop("adapterDisableUntil", None)
        if self.path == "/charge-once/full":
            config["chargeOnceTarget"] = 100
        if self.path == "/charge-once/cancel":
            config.pop("chargeOnceTarget", None)
        if self.path == "/limit" and value == 85:
            config["limit"] = value
        if self.path == "/limit" and value == 95:
            return self.reply("模拟拒绝", 403)
        self.reply({"ok": True})

    do_PUT = do_POST = write_request


def wait_for_socket(path, proc):
    for _ in range(120):
        if proc.poll() is not None:
            raise RuntimeError(f"proxy exited {proc.returncode}")
        if path.is_socket():
            return
        time.sleep(.05)
    raise RuntimeError("proxy startup timeout")


def cdhash(binary):
    out = subprocess.check_output(["codesign", "-dvvv", binary], stderr=subprocess.STDOUT, text=True)
    return re.search(r"^CDHash=([0-9a-f]{40})$", out, re.M)[1]


assert os.getuid() != 0
good, broker, wrong, adhoc, bundle_id, team_id = sys.argv[1:7]
good, broker, wrong, adhoc = map(Path, (good, broker, wrong, adhoc))
with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
    base = Path(tmp)
    for name in ["ipc", "state", "client"]:
        (base / name).mkdir(mode=0o700)
    (base/"ipc/guard-policy").write_bytes(bytes([1, 0, 0, 36]) + bytes(12))
    (base/"state/owner-uid").write_text(str(os.getuid()))
    (base/"state/client-identifier").write_text(bundle_id)
    (base/"state/client-team").write_text(team_id)
    pin = base/"state/client-cdhash"
    pin.write_text(cdhash(good))
    endpoint = base/"client/control.sock"
    def call(binary, *args, error=None):
        proc = subprocess.run([binary, endpoint, *args], capture_output=True, text=True, timeout=10)
        assert proc.returncode == (1 if error else 0), (args, proc.stderr, proc.stdout)
        if error:
            assert error in proc.stdout, (error, proc.stdout)
        return proc.stdout

    with socketserver.UnixStreamServer(str(base/"ipc/control.sock"), Handler) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        proc = subprocess.Popen([broker, base])
        try:
            wait_for_socket(endpoint, proc)
            print(call(good).strip())
            assert calls == expected, calls
            for args in [("PUT", "/limit", "49"), ("PUT", "/limit", "101"), ("PUT", "/lower-limit-delta", "21"),
                         ("PUT", "/adapter/disable", '"21m"'), ("PUT", "/adapter", "false"), ("POST", "/unknown")]:
                call(good, *args, error="拒绝")
            for n in ["50", "100"]:
                call(good, "PUT", "/limit", n)
            (base/"conflict").touch()
            call(good, "PUT", "/limit", "80", error="竞争")
            (base/"conflict").unlink()
            assert calls[len(expected):] == [("PUT", "/limit", 50), ("PUT", "/limit", 100)]
            for client in [wrong, adhoc]:
                call(client, "GET", "/policy", error="身份验证失败")
            assert call(good, "GET", "/plans").strip() == "[]"
            plan = dict(id="00000000-0000-4000-8000-000000000001", hour=8, minute=0, weekdays=[2], percent=85)
            update = dict(previousDigest=hashlib.sha256(b"[]").hexdigest(), plans=[plan])
            digest = json.loads(call(good, "PUT", "/plans", json.dumps(update)))
            call(good, "PUT", "/plans", json.dumps(update), error="另一实例")
            assert json.loads(call(good, "GET", "/plans")) == [plan]
            call(good, "PUT", "/plans", json.dumps(dict(previousDigest=digest, plans=[dict(plan, percent=15)])), error="拒绝")
            call(good, "PUT", "/adapter/disable", '"20m"')
            call(good, "PUT", "/adapter/disable", '"20m"', error="不可延长")
            call(good, "PUT", "/adapter", "true")
            settings = json.dumps(dict(thermal=False, threshold=36, afterQuit=True, automaticDischarge=False))
            assert json.loads(call(good, "PUT", "/policy", settings))["afterQuit"]
            call(good, "PUT", "/policy", settings.replace("36","46"), error="拒绝")
            call(good, "PUT", "/policy", json.dumps(dict(json.loads(settings), holdUntil=9999999999)), error="拒绝")
            start = int(time.time())
            lease = json.loads(call(good, "POST", "/policy/quit"))["holdUntil"]
            assert start + 3600 <= lease <= int(time.time()) + 3600
            call(good, "POST", "/policy/quit", error="已使用")
            assert json.loads(call(good, "POST", "/policy/reopen"))["holdUntil"] == 0
            call(good, "POST", "/policy/quit", error="已使用")
        finally:
            proc.terminate()
            proc.wait(timeout=5)
            server.shutdown()
    # Isolate signer/identifier checks from the build hash check by pinning each rejected candidate.
    for client in [wrong, adhoc]:
        endpoint.unlink(missing_ok=True)
        pin.write_text(cdhash(client))
        proc = subprocess.Popen([broker, base])
        try:
            wait_for_socket(endpoint, proc)
            call(client, "GET", "/policy", error="身份验证失败")
            call(good, "GET", "/policy", error="身份验证失败")
        finally:
            proc.terminate()
            proc.wait(timeout=5)
    print("通过：普通账号代理，内核对端身份、正确签名、错 ID、同 ID 临时签名、摘要不符、越界拒绝、竞争控制器与一次性退出租约。")
