#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source ../build-config.sh
xcrun swiftc -O -target "$(uname -m)-apple-macosx13.0" ../ChargePlan.swift ../Battery.swift ../HeatControl.swift ../GuardPolicy.swift ../ControlSocket.swift ../ControllerConflict.swift Broker.swift ThermalSession.swift PolicySession.swift EventLog.swift main.swift -o charge-hold
if [[ "$SIGN_ID" == "-" ]]; then
    /usr/bin/codesign --force --identifier "$PROBE_IDENTIFIER" --sign - charge-hold
else
    /usr/bin/codesign --force --options runtime --identifier "$PROBE_IDENTIFIER" --sign "$SIGN_ID" charge-hold
fi
