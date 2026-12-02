# Third-Party Notices

本项目自有源码采用 MIT 许可证（见 [LICENSE](LICENSE)）。下方列出本应用按需对接的第三方开源组件及其许可义务。

## charlie0129/batt

- **名称**：batt（macOS Apple Silicon 电池充电控制后端）
- **固定版本 / 提交**：`v0.10.0`（commit `f92b26475274a0261eab536737a51177041aaf50`）
- **许可证**：GNU General Public License v2.0（GPL-2.0）
- **版权与源码地址**：`https://github.com/charlie0129/batt`（Copyright (c) batt contributors；上游许可证全文见 `https://github.com/charlie0129/batt/blob/f92b26475274a0261eab536737a51177041aaf50/LICENSE`）
- **在本项目中的使用方式与文件范围**：
  - 本仓库**不包含** `batt` 的任何源码、发布归档或二进制可执行文件。
  - 仅在用户主动运行可选特权助手安装器 `charge-control/install-helper.sh` 时，由安装器从上游 GitHub Release 下载 `batt-v0.10.0-darwin-arm64.tar.gz`，核对 SHA-256 校验值后以独立进程方式运行，并通过本地 Unix socket HTTP 协议通信（涉及文件：`ChargeAssistant.swift`、`charge-control/Broker.swift`、`charge-control/run-session`、`charge-control/install-helper.sh`、`tests/check-batt.sh`）。
  - 如第三方将来重新打包并随安装包一并分发 `batt` 二进制文件，必须保留上游版权声明与 GPL-2.0 许可证全文，并按 GPL-2.0 第 3 条提供该二进制对应的完整源码或合规书面要约。
