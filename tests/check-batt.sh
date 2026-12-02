#!/bin/sh
# Run in a checkout of the same release the installer verifies. All selected tests use upstream's fake hardware.
set -eu
cd "${1:?请给出 batt v0.10.0 的源码目录}"
test "$(git rev-parse HEAD)" = f92b26475274a0261eab536737a51177041aaf50
exec go test -count=1 -v ./pkg/daemon -run '^(TestCalibrationFlow|TestCalibrationFlowWithFirmwareChargeControl|TestCalibrationStateIsPersistedAndRestoredPaused|TestCancelCalibration_RetriesFailedAdapterRestoration|TestStartChargeOnceToFullKeepsConfiguredLimit|TestCompleteChargeOnce|TestCancelChargeOnceRestoresConfiguredBehavior|TestExactNativeChargeOnceRestartRecovery)$'
