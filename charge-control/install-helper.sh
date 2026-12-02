#!/bin/bash
# User runs this once, in person, after inspecting the code. Installation leaves the daemon idle.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
cd "$(dirname "$0")"
source ../build-config.sh
if [[ ! "$HELPER_LABEL" =~ ^[A-Za-z0-9.-]+$ || ! "$APP_BUNDLE_ID" =~ ^[A-Za-z0-9.-]+$ || ! "$PROBE_IDENTIFIER" =~ ^[A-Za-z0-9.-]+$ ]]; then
    echo '无效的 HELPER_LABEL / APP_BUNDLE_ID / PROBE_IDENTIFIER 配置。' >&2
    exit 64
fi
if [[ "$SIGN_ID" == "-" || ! "$DEVELOPMENT_TEAM" =~ ^[A-Z0-9]{10}$ || ! "$SIGN_CERT_SHA1" =~ ^[0-9a-fA-F]{40}$ ]]; then
    echo '安装特权硬件助手必须先在 config.local.sh 或环境变量中配置 Apple 签名证书（SIGN_ID / SIGN_CERT_SHA1）与 10 位 DEVELOPMENT_TEAM，不支持 ad-hoc 签名。' >&2
    exit 64
fi
cert_sha1="$(printf '%s' "$SIGN_CERT_SHA1" | tr '[:upper:]' '[:lower:]')"
base="/Library/PrivilegedHelperTools/$HELPER_LABEL"
job="/Library/LaunchDaemons/$HELPER_LABEL.plist"
if [[ $(id -u) != 0 ]]; then
    echo '请先正常退出 AlDente，并按 README 的一次性安装命令运行。' >&2
    exit 77
fi
[[ ${SUDO_UID:-0} =~ ^[0-9]+$ && ${SUDO_UID:-0} -gt 0 && $(uname -m) == arm64 ]]
owner=$(id -un "$SUDO_UID")
if [[ -e $base || -L $base || -e $job || -L $job || -S /var/run/batt.sock ]]; then
    echo '请先核对已有助手或正在运行的 AlDente，本次未安装。' >&2
    exit 1
fi
tmp=$(mktemp -d /private/var/tmp/battery-helper-install.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
curl -q -fsSL --max-time 120 https://github.com/charlie0129/batt/releases/download/v0.10.0/batt-v0.10.0-darwin-arm64.tar.gz -o "$tmp/batt.tgz"
echo "fe4e3900c3388278c3af0892ae17dae12f800667bad24ce538ffda2e811f0d8f  $tmp/batt.tgz" | shasum -a 256 -c -
tar -xOzf "$tmp/batt.tgz" batt > "$tmp/batt"
sed "s|app\.deskbattery\.battery-control|$HELPER_LABEL|g" helper.plist > "$tmp/helper.plist"
plutil -lint "$tmp/helper.plist"
# Verify and hash the very same private copy, including its sealed resources.
app="$tmp/电池管家.app"
/usr/bin/ditto "../电池管家.app" "$app"
app_req="anchor apple generic and identifier \"$APP_BUNDLE_ID\" and certificate leaf[subject.OU] = \"$DEVELOPMENT_TEAM\" and certificate leaf = H\"$cert_sha1\""
codesign --verify --strict -R="$app_req" "$app"
signature=$(codesign -dvvv "$app" 2>&1)
hash=$(sed -n 's/^CDHash=//p' <<< "$signature")
[[ $hash =~ ^[0-9a-f]{40}$ && $signature == *"(runtime)"* ]]
umask 077
mkdir -m 755 "$base"
rollback() { rm -f "$job"; rm -rf "$base"; }
trap 'rollback' ERR
chmod -N "$base"
install -m 755 "$tmp/batt" "$base/batt"
install -m 755 charge-hold "$base/charge-hold"
probe_req="identifier \"$PROBE_IDENTIFIER\" and certificate leaf = H\"$cert_sha1\""
codesign --verify --strict -R="$probe_req" "$base/charge-hold"
"$base/charge-hold" check-exclusive
install -m 755 run-session "$base/run-session"
mkdir -m 700 "$base/ipc" "$base/state" "$base/client"
chmod -N "$base/ipc" "$base/state" "$base/client"
chmod +a "user:$owner allow search" "$base/client"
printf '%s\n' "$SUDO_UID" > "$base/state/owner-uid"
printf '%s\n' "$hash" > "$base/state/client-cdhash"
printf '%s\n' "$APP_BUNDLE_ID" > "$base/state/client-identifier"
printf '%s\n' "$DEVELOPMENT_TEAM" > "$base/state/client-team"
touch "$base/state/session.log"
# Version 1, both policies off, 36 C, and a zero expiry.
printf '\001\000\000\044\000\000\000\000\000\000\000\000\000\000\000\000' > "$base/ipc/guard-policy"
chmod 600 "$base/ipc/guard-policy"

echo '{"limit":80,"lowerLimitDelta":5,"preventIdleSleep":false,"disableChargingPreSleep":false,"controlMagSafeLED":"disabled","calibrationDischargeThreshold":10}' > "$base/state/batt.json"
install -m 644 "$tmp/helper.plist" "$job"
launchctl bootstrap system "$job"
echo "已安装，尚未接管。确认原版已退出后，运行 sudo launchctl kickstart system/$HELPER_LABEL 开始本次测试。"
