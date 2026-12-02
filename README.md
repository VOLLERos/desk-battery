# 电池管家（desk-battery）

原生 macOS 菜单栏电池监控与充电管理工具（Swift / AppKit / SwiftUI），用于替代 AlDente 等电池管理软件。本项目独立开发和维护，与 AlDente 或 AppHouseKitchen 无任何关联，也不使用其商标、图标或界面素材。

## 界面预览

| 顶栏状态面板 | 仪表板 |
| --- | --- |
| ![顶栏状态面板](docs/images/panel.png) | ![仪表板](docs/images/dashboard.png) |

| 充电控制 | 睡眠行为 |
| --- | --- |
| ![充电控制](docs/images/charge-control.png) | ![睡眠行为](docs/images/sleep-behavior.png) |

## 功能概览

- **无需提权的日常监控与管理**：
  - 实时读取电量、电池温度、电池净功率、整机系统负载、电源适配器输入功率、循环次数、设计容量与满充容量比、系统最大容量及健康状态。
  - 24 小时 / 7 天 / 30 天本地历史曲线（SQLite 存储，约每 5 分钟采样一次）及 CSV 导出。
  - 接电至充电上限前阻止空闲睡眠、手动限时防睡眠（支持低电量下限与拔线解除）、高低电量通知。
  - 通过系统设置控制 macOS 原生充电上限（80%–100% 五档）与周计划定时调整。
  - 命令行只读输出：`./电池管家.app/Contents/MacOS/BatteryMonitor --status`。
- **可选特权硬件控制助手（仅 Apple Silicon）**：
  - 按需对接独立开源后端 [charlie0129/batt](https://github.com/charlie0129/batt) `v0.10.0`（GPL-2.0），支持更低上限、航海回落幅度、临时充满、限时放电、电池校准、睡眠前停充、退出时限时停充及 MagSafe 指示灯控制（具体可用项取决于机型固件与 `batt` 探测结果）。
  - 本仓库**不包含** `batt` 源码或二进制，仅在用户主动运行安装脚本时从上游 Release 下载并校验 SHA-256。

## 系统要求与依赖

- **macOS**：macOS 13.0 及以上（菜单栏监控与历史适用于带电池的 MacBook；系统原生五档限充需 macOS 原生充电上限界面；可选硬件助手仅支持 Apple Silicon `arm64`）。
- **构建依赖**：Xcode Command Line Tools（提供 `swiftc`、`codesign`、`PlistBuddy`）。
- **测试依赖**：系统自带 `python3`。

## 快速开始（普通用户：仅看电量与日常功能）

日常查看电池读数、历史曲线、防睡眠和原生五档限充**不需要任何管理员权限或开发者证书**，默认使用 ad-hoc 签名即可直接构建运行：

```sh
git clone https://github.com/VOLLERos/desk-battery.git
cd desk-battery
./build.sh
```

### 一次能看见结果的上手操作

1. 构建完成后，在项目根目录双击 `电池管家.app`（或在终端执行 `open 电池管家.app`）。
2. 左击菜单栏电池图标，即可在弹出面板中看到当前电量、适配器输入功率、整机负载、电池净功率、历史曲线与电池健康详情；点击面板右上角四格图标可打开完整仪表板与设置。
3. 也可以在终端运行只读状态命令直接检查 JSON 读数：

```sh
./电池管家.app/Contents/MacOS/BatteryMonitor --status
```

## 可选：配置固定签名与硬件控制助手

默认 ad-hoc 构建每次重建都会更换代码签名身份。如果你希望系统权限在重建后保持不失效，或计划启用特权硬件控制助手，请复制配置模板：

```sh
cp config.local.sh.example config.local.sh
```

在 `config.local.sh`（已被 `.gitignore` 忽略）中填写你自己的标识与 Apple 签名证书信息，也可以通过环境变量覆盖（优先级：`环境变量 > config.local.sh > 默认值`）：

| 变量 | 说明 | 默认值 |
| --- | --- | --- |
| `APP_ID_PREFIX` | 应用与助手的反向域名标识前缀 | `app.deskbattery` |
| `APP_BUNDLE_ID` | 主应用 `CFBundleIdentifier` | `${APP_ID_PREFIX}.batterymonitor` |
| `HELPER_LABEL` | 可选特权助手的 LaunchDaemon 标签 | `${APP_ID_PREFIX}.battery-control` |
| `PROBE_IDENTIFIER` | 探针可执行文件签名标识 | `${HELPER_LABEL}.probe` |
| `SIGN_ID` | `codesign` 证书 SHA-1 指纹或 `-`（ad-hoc） | `-` |
| `DEVELOPMENT_TEAM` | 10 位 Apple Developer Team ID（仅硬件助手需要） | 空 |
| `SIGN_CERT_SHA1` | 证书 SHA-1（当 `SIGN_ID` 为 40 位十六进制时自动推导） | 自动推导 |

### 硬件助手前提、独占要求与安装

- **支持机型**：仅支持 Apple Silicon（`arm64`）；各机型实际支持的硬件特性以 [batt 兼容性说明](https://github.com/charlie0129/batt/blob/v0.10.0/docs/compatibility.md) 和运行时的能力探测结果为准。
- **签名要求**：安装器与 root 代理会对客户端进行严格的内核 audit token 与签名校验（Apple 签发 + Hardened Runtime + 指定 Bundle ID + Team ID + 已批准构建 CDHash），不支持 ad-hoc 签名。
- **独占要求**：同一台 Mac 上不能同时运行两套电池硬件控制器。安装与启动前必须正常退出并停用其他充电控制工具（如 AlDente 及其特权助手、独立运行的 `batt` 服务）。可先运行只读检查确认独占状态（退出码为 `0` 才可继续）：

```sh
./charge-control/charge-hold check-exclusive
```

- **安装、启动与停止**：

```sh
# 1. 使用你配置好的 Apple 签名身份重建
./build.sh

# 2. 一次性安装助手（从上游下载 batt v0.10.0 并校验 SHA-256；安装后保持待命，不自动接管）
sudo ./charge-control/install-helper.sh

# 3. 显式启动本次硬件控制会话（将 <HELPER_LABEL> 替换为你配置的标签）
sudo launchctl kickstart system/<HELPER_LABEL>

# 4. 停止会话并把充电控制交回系统
sudo launchctl kill SIGTERM system/<HELPER_LABEL>
```

完整的安全机制、恢复流程与验证步骤见 [charge-control/README.md](charge-control/README.md)，原生滑块控制说明见 [native-limit/README.md](native-limit/README.md)。

## 所需权限与理由

| 权限 | 何时需要 | 用途说明 |
| --- | --- | --- |
| 无特殊权限 | 日常查看电量、功耗、健康、历史曲线、防空闲睡眠 | 仅调用公开的 IOKit 电源信息与 `IOPMAssertion` |
| 辅助功能与自动化（系统事件） | 首次使用「系统充电上限」读取或调整 80%–100% 档位时 | 通过系统设置「电池 → 充电」滑块读取并验证系统限充档位 |
| 通知权限 | 仅当用户主动打开「其他 → 电量通知」时请求 | 在到达高/低电量阈值时发送本机系统横幅提醒 |
| 管理员密码（`sudo`） | 仅当用户主动安装或卸载可选特权硬件助手时 | 在 `/Library/PrivilegedHelperTools` 与 `/Library/LaunchDaemons` 中部署/移除受控的 root 会话 |

## 自动化检查

```sh
./tests/check.sh
```

在 ad-hoc 模式下，脚本会自动跳过依赖 Apple 开发者证书的对端签名鉴权测试，并照常运行状态机、调度、历史数据库升级、进程监督、脚本语法与只读电池读数对照测试。配置 `config.local.sh` 后会运行完整测试。

## 卸载办法

1. **如果你安装过可选特权硬件助手**，先运行卸载脚本（可先加 `--dry-run` 预演）：

```sh
./charge-control/uninstall-helper.sh --dry-run
sudo ./charge-control/uninstall-helper.sh
```

脚本会通知会话优雅退出、等待恢复适配器供电与充电控制、从 `launchd` 注销服务，并将文件移至提示的备份目录。卸载后请核对系统设置中的充电上限和外接电源充电状态。

2. **移除应用与本地数据**：
   - 退出**电池管家**，删除 `电池管家.app`。
   - 如需一并清除本地历史与定时计划，可删除：
     - `~/Library/Application Support/电池管家/`
     - `~/Library/Application Support/<APP_BUNDLE_ID>/`（默认 `~/Library/Application Support/app.deskbattery.batterymonitor/`）

## 许可证与第三方说明

- 本项目自有代码与自绘图标采用 **MIT License**（`Copyright (c) 2026 LD`），全文见 [LICENSE](LICENSE)。
- 可选后端 `charlie0129/batt` 的版本、许可与合规说明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
