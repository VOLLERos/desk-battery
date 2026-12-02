"""Read-only comparison. Only field names and numeric summaries leave the process."""
import datetime
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess

root = Path(__file__).resolve().parents[1]
def run(*cmd):
    return subprocess.check_output(cmd)
def registry(name):
    return plistlib.loads(run("/usr/sbin/ioreg", "-arn", name))

assert os.geteuid() != 0, "请用普通账号运行只读检查"
for attempt in range(3):
    sysrow = registry("AppleSmartBattery")[0]
    packs = registry("AppleSmartBatteryPack")
    pmset = run("/usr/bin/pmset", "-g", "batt").decode()
    app = json.loads(run(root / "电池管家.app/Contents/MacOS/BatteryMonitor", "--status"))
    after = registry("AppleSmartBattery")[0]
    profiler = json.loads(run("/usr/sbin/system_profiler", "-json", "SPPowerDataType"))["SPPowerDataType"]
    probe = json.loads(run(root / "charge-control/charge-hold", "status"))
    data = sysrow["BatteryData"]
    health = next(row["sppower_battery_health_info"] for row in profiler if "sppower_battery_health_info" in row)
    try:
        pmset_percent = int(re.search(r"(\d+)%;", pmset)[1])
        assert abs(app["percent"] - pmset_percent) <= 1
        assert app["pluggedIn"] == ("'AC Power'" in pmset)
        assert app["cycles"] == int(health["sppower_battery_cycle_count"]) == sysrow["CycleCount"]
        assert app["designMAh"] == data["DesignCapacity"]
        assert abs(app["maximumMAh"] - data["FullChargeCapacity"]) <= 30
        assert app["systemHealthPercent"] == int(health["sppower_battery_health_maximum_capacity"].rstrip("%"))
        assert app["healthCondition"] == health["sppower_battery_health"]
        temperatures = [p.get("Temperature", p.get("BatteryData", {}).get("Temperature")) for p in packs + [sysrow]]
        assert abs(app["celsius"] - max(v for v in temperatures if v is not None) / 100) <= 0.8
        if app["pluggedIn"]:
            rating = sysrow["AdapterDetails"]["Watts"]
            profiler_power = next(p["sppower_ac_charger_watts"] for p in profiler if "sppower_ac_charger_watts" in p)
            assert app["adapterRatedWatts"] == rating == int(str(profiler_power).split()[0])
        stable = []
        for field, key in [("netBatteryWatts", "BatteryPower"), ("systemWatts", "SystemLoad"), ("inputWatts", "SystemPowerIn")]:
            raw = sysrow.get("PowerTelemetryData", {}).get(key)
            if raw is not None and raw == after.get("PowerTelemetryData", {}).get(key):
                signed = raw - (1 << 64) if raw >= (1 << 63) else raw
                assert abs(app[field] - signed/1000) < 0.001, field
                stable.append(field)
        for field, key in [("minutesToEmpty", "AvgTimeToEmpty"), ("minutesToFull", "AvgTimeToFull")]:
            if field in app and sysrow.get(key) == after.get(key):
                assert app[field] == sysrow[key], field
                stable.append(field)
        assert probe["mode"] == "readOnly" and probe["effectiveUID"] == os.geteuid()
        assert abs(probe["battery"]["percent"] - app["percent"]) <= 1
        break
    except AssertionError:
        if attempt == 2:
            raise

print(json.dumps(dict(checked_at=datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
                      pmset_percent=pmset_percent, app_percent=app["percent"], stable_fields=stable, plugged_in=app["pluggedIn"], cycles=app["cycles"],
                      max_mAh=app["maximumMAh"], design_mAh=app["designMAh"], system_health=app["systemHealthPercent"],
                      temperature_C=app["celsius"], net_W=app.get("netBatteryWatts"), adapter_W=app.get("adapterRatedWatts"),
                      estimate_empty_min=app.get("minutesToEmpty"), estimate_full_min=app.get("minutesToFull"),
                      probe_mode=probe["mode"], inhibit_level=probe.get("systemAssertionLevel")), ensure_ascii=False))
