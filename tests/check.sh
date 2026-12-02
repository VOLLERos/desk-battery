#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source ./build-config.sh
tmp=$(mktemp -d /tmp/aldente-check.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -parse-as-library HeatControl.swift Battery.swift tests/HeatCheck.swift -framework IOKit -o "$tmp/heat"
"$tmp/heat"
xcrun swiftc -parse-as-library ControllerConflict.swift ChargePlan.swift Schedule.swift ChargeMenu.swift Battery.swift ControlSocket.swift tests/ScheduleCheck.swift -framework AppKit -framework IOKit -o "$tmp/schedule"
"$tmp/schedule"
xcrun swiftc -parse-as-library LevelAlerts.swift SleepGuard.swift History.swift Battery.swift GuardPolicy.swift ControlSocket.swift tests/AutomationCheck.swift -o "$tmp/automation"
"$tmp/automation"
xcrun swiftc -parse-as-library ChargeAssistant.swift ControlSocket.swift ControllerConflict.swift GuardPolicy.swift Battery.swift tests/AssistantCheck.swift -o "$tmp/assistant"
xcrun swiftc -parse-as-library ChargePlan.swift ControlSocket.swift GuardPolicy.swift charge-control/Broker.swift tests/BrokerFixture.swift -o "$tmp/broker"
if [[ "$SIGN_ID" != "-" && "$DEVELOPMENT_TEAM" =~ ^[A-Z0-9]{10}$ && "$SIGN_CERT_SHA1" =~ ^[0-9a-fA-F]{40}$ ]]; then
    cert_sha1="$(printf '%s' "$SIGN_CERT_SHA1" | tr '[:upper:]' '[:lower:]')"
    cp "$tmp/assistant" "$tmp/wrong-id"
    cp "$tmp/assistant" "$tmp/adhoc"
    codesign -f --options runtime -s "$SIGN_ID" -i "$APP_BUNDLE_ID" "$tmp/assistant"
    codesign -f --options runtime -s "$SIGN_ID" -i "${HELPER_LABEL}.wrong-client" "$tmp/wrong-id"
    codesign -f -s - -i "$APP_BUNDLE_ID" "$tmp/adhoc"
    python3 tests/assistant_socket.py "$tmp/assistant" "$tmp/broker" "$tmp/wrong-id" "$tmp/adhoc" "$APP_BUNDLE_ID" "$DEVELOPMENT_TEAM"
else
    echo "跳过：ad-hoc 模式未配置 Apple 签名证书与 DEVELOPMENT_TEAM，跳过 Apple 签名对端鉴权测试。"
fi
xcrun swiftc -parse-as-library HeatControl.swift GuardPolicy.swift ControlSocket.swift charge-control/EventLog.swift charge-control/PolicySession.swift tests/PolicyFixture.swift -o "$tmp/policy"
python3 tests/policy_signals.py "$tmp/policy"
python3 tests/supervisor.py
charge-control/uninstall-helper.sh --dry-run
bash -n charge-control/install-helper.sh
bash -n charge-control/uninstall-helper.sh
sh -n charge-control/run-session
plutil -lint charge-control/helper.plist
if [[ "$SIGN_ID" != "-" && "$DEVELOPMENT_TEAM" =~ ^[A-Z0-9]{10}$ && "$SIGN_CERT_SHA1" =~ ^[0-9a-fA-F]{40}$ ]]; then
    cert_sha1="$(printf '%s' "$SIGN_CERT_SHA1" | tr '[:upper:]' '[:lower:]')"
    codesign --verify --strict -R="identifier \"$PROBE_IDENTIFIER\" and certificate leaf = H\"$cert_sha1\"" charge-control/charge-hold
    codesign --verify --strict -R="anchor apple generic and identifier \"$APP_BUNDLE_ID\" and certificate leaf[subject.OU] = \"$DEVELOPMENT_TEAM\" and certificate leaf = H\"$cert_sha1\"" "电池管家.app"
else
    codesign --verify --strict charge-control/charge-hold
    codesign --verify --strict "电池管家.app"
fi
for command in broker policy-session; do
    rc=0
    charge-control/charge-hold "$command" || rc=$?
    [[ $rc == 77 ]]
done
if launchctl print system/com.apphousekitchen.aldente-pro-setapp.helper >/dev/null 2>&1; then
    rc=0
    charge-control/charge-hold check-exclusive || rc=$?
    [[ $rc == 75 ]]
    echo '通过：本机已登记原版后台助手，独占检查拒绝启动。'
fi
python3 tests/compare_power.py
