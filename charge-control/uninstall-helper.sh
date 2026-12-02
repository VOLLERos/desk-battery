#!/bin/bash
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
script_dir="$(cd "$(dirname "$0")" && pwd)"
source "$script_dir/../build-config.sh"
label="$HELPER_LABEL"
base="/Library/PrivilegedHelperTools/$label"
plist="/Library/LaunchDaemons/$label.plist"
if [[ ${1:-} == --dry-run && $# == 1 ]]; then
    if [[ -e "$plist" || -e "$base" ]]; then
        echo "预演：检测到安装文件，目标服务为 system/$label。"
    else
        echo "预演：当前没有本项目的安装文件。"
    fi
    echo '预演：通知当前任务 SIGTERM，等待恢复适配器、充电和进程退出；核对恢复标记和 socket，再 bootout 并备份。'
    exit 0
fi
[[ $# == 0 && $(id -u) == 0 && -d "$base" && ! -L "$base" && -f "$plist" ]]
[[ $(plutil -extract Label raw "$plist") == "$label" && -f "$base/state/client-cdhash" ]] || {
    echo '安装记录不匹配。旧版助手需按原版本卸载并核对已恢复供电。' >&2; exit 1;
}
job=system/$label
running() { launchctl print "$job" 2>/dev/null | awk '/^[[:space:]]*pid = [0-9]+$/ {found=1} END {exit !found}'; }
if running; then launchctl kill SIGTERM "$job"; fi
for ((i=0; i<240; i++)); do
    if ! running && [[ ! -d "$base/state/session-active" ]]; then break; fi
    sleep 0.25
done
if running || [[ -d "$base/state/session-active" || -S "$base/ipc/control.sock" || -S "$base/client/control.sock" ]]; then
    echo "恢复尚未确认，已保留安装。请核对 $base/state/ 中的日志与实际供电。" >&2
    exit 1
fi
if launchctl print "$job" >/dev/null 2>&1; then launchctl bootout "$job"; fi
# Recheck after deregistration to cover a concurrent manual kickstart.
[[ ! -d "$base/state/session-active" && ! -S "$base/ipc/control.sock" && ! -S "$base/client/control.sock" ]]
backup=$(mktemp -d "/private/var/tmp/$label.XXXXXX")
mv "$plist" "$backup/"
mv "$base" "$backup/"
echo "助手已移除。备份在 $backup。请核对系统充电上限和实际供电。"
