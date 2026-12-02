# 充电控制探针与可选硬件助手

本目录包含 `charge-hold` 工具与可选的 root 级硬件控制会话封装脚本。日常查看电量、历史和原生五档限充**不需要**安装本目录的提权助手。

## 架构与能力边界

- **只读探针（普通账号）**：运行 `./charge-hold status` 可只读查看系统 `ChargeInhibit` 断言状态、有效 UID 与当前电池读数。
- **独占检查（普通账号）**：运行 `./charge-hold check-exclusive` 检查系统中是否存在其他竞争充电控制器（例如 AlDente 及其后台助手、标准 `/var/run/batt.sock`）。退出码 `0` 表示独占，`75` 表示存在竞争或无法确认独占。
- **可选硬件助手（root，仅 Apple Silicon `arm64`）**：
  - 由 `install-helper.sh` 按需从上游 GitHub Release 下载固定版本 `charlie0129/batt v0.10.0`（GPL-2.0，校验 SHA-256），不随本仓库分发。
  - `run-session` 在独立进程组中监督 `batt`、`charge-hold broker` 和 `charge-hold policy-session`；收到退出信号或检测到竞争控制器时，先关闭客户端接入，再取消进行中的校准/临时充满并恢复适配器供电，最后向 `batt` 发送 `SIGTERM` 交回系统充电控制。

## 一次性安装、启动与卸载

1. 先在仓库根目录配置 `config.local.sh`（填写 Apple 开发者签名证书 `SIGN_ID`、`DEVELOPMENT_TEAM` 与自定义标识），并执行 `./build.sh` 与 `./tests/check.sh`。
2. 退出并停用其他充电控制工具，运行只读检查确认返回 `0`：

```sh
./charge-control/charge-hold check-exclusive
```

3. 预览卸载行为或执行安装：

```sh
./charge-control/uninstall-helper.sh --dry-run
sudo ./charge-control/install-helper.sh
```

安装完成后服务处于**待命状态**（`RunAtLoad = false`），不会自动接管充电控制。

4. 显式启动本次硬件控制会话（将 `<HELPER_LABEL>` 替换为你配置的 `HELPER_LABEL`）：

```sh
sudo launchctl kickstart system/<HELPER_LABEL>
```

5. 主动停止并把控制交回系统：

```sh
sudo launchctl kill SIGTERM system/<HELPER_LABEL>
```

6. 彻底卸载：

```sh
sudo ./charge-control/uninstall-helper.sh
```

卸载脚本会先停止运行中的会话、核对恢复标记和 socket 均已清理，再从 `launchd` 注销并将旧安装目录移至备份路径。

## 安全设计

- **严格客户端鉴权**：`install-helper.sh` 会严格校验主应用和 `charge-hold` 的代码签名，并将允许连接的 `owner-uid`、`client-cdhash`、`client-identifier`、`client-team` 写入仅 root 可访问的 `state/` 目录。代理在 `accept` 后通过内核 `LOCAL_PEERTOKEN` 取得对端 audit token，验证安装者 UID、Apple 签发链、Bundle ID、Team ID 与已批准构建的 CDHash，缺一即拒绝。应用重新构建导致 CDHash 变化时，必须先卸载再重新批准安装。
- **最小权限隔离**：`ipc/`、`state/`、上游 `batt` socket、策略与助手周计划均为 root 专用；普通安装账号仅对 `client/` 目录拥有穿越权限。
- **参数边界与租约限制**：代理对路由、HTTP 方法、消息体大小与参数范围做白名单校验（上限 50–100%、航海差异 0–20%、温控阈值 25–45°C、直接放电固定 20 分钟不可延长、每次会话最多发放一次 1 小时退出停充租约）。
- **异常留证**：若关闭阶段未能确认适配器恢复与后端退出，监督脚本会保留 `state/session-active` 标记以阻止新一轮盲目接管，请结合 `state/session.log`、`state/batt-session.log` 与系统电源状态现场核查。
