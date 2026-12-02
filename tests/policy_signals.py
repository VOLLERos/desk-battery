"""Exercise the actual loop with recorded leases, including contention lasting past its retry window."""
import fcntl
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

def timeout(*_):
    raise TimeoutError("policy fixture did not reach the expected event")


signal.signal(signal.SIGALRM, timeout)
assert os.getuid() != 0
with tempfile.TemporaryDirectory() as tmp:
    record = Path(tmp) / "policy"
    for sig, exit_hold in [(signal.SIGHUP, False), (signal.SIGINT, True), (signal.SIGTERM, False)]:
        until = int(time.time()) + 3600 if exit_hold else 0
        record.write_bytes(bytes([1, int(not exit_hold), int(exit_hold), 36]) + bytes(4) + until.to_bytes(8, "big"))
        proc = subprocess.Popen([sys.argv[1], record], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        try:
            signal.alarm(8)
            assert json.loads(proc.stdout.readline())["event"] == "owned"
            events = []
            with record.open("rb") as file:
                fcntl.flock(file, fcntl.LOCK_EX)
                while "policy-read-failed" not in events:
                    events.append(json.loads(proc.stdout.readline())["event"])
            while events[-1] != "renew":
                events.append(json.loads(proc.stdout.readline())["event"])
            assert "released" not in events
            proc.send_signal(sig)
            out, _ = proc.communicate(timeout=4)
            end = [json.loads(line)["event"] for line in out.splitlines()]
            assert proc.returncode == 0 and end[-2:] == ["released", "policy-finished"], (sig, end)
        finally:
            signal.alarm(0)
            if proc.poll() is None:
                proc.kill()
                proc.wait()
print("通过：策略锁争用后继续持有，TERM / INT / HUP 子进程分别释放温控或退出停充租约。")
