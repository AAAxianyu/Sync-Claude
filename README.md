# Sync Claude

在同一台电脑上切换 Claude Desktop 的官方账号和第三方 API 配置，继续上次的 Claude Code 会话。支持 macOS 和 Ubuntu。

[![构建与测试](https://github.com/Chiiz0/Sync-Claude/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Chiiz0/Sync-Claude/actions/workflows/ci.yml) · [下载最新版](https://github.com/Chiiz0/Sync-Claude/releases/latest) · [快速开始](#快速开始) · [使用指南](docs/usage.md)

## 主要功能

- **切换账号和 API**　保存多个官方登录，或添加兼容 Anthropic Messages API 的服务。切换时，Sync Claude 会正常退出并重开 Claude Desktop。
- **接续本地会话**　在目标账号已建立的个人或团队工作区补齐 Code 记录，保留正文、归档状态和父子层级。子任务卡片沿用自己的权限模式，包括明确选择的 Bypass。逐项工具审批由各账号分别保存。
- **同步定时任务**　切换后沿用本机任务的调度、启用状态和提示词文件，可按任务查看运行历史。
- **归档与恢复**　在本机保留会话记录和正文快照。切换中断后，可从操作日志恢复。

## 安装

先安装并打开一次 Claude Desktop，再从 [GitHub Releases](https://github.com/Chiiz0/Sync-Claude/releases/latest) 下载对应的安装包。

| 平台 | 安装方式 |
| --- | --- |
| macOS 13 或更高版本 · Apple Silicon | 打开以 `macos-arm64.dmg` 结尾的已公证磁盘映像，将 **Sync Claude.app** 拖到映像内的 **Applications**。弹出映像，再从“应用程序”打开。 |
| Ubuntu 24.04 / 26.04 LTS · amd64 | 下载 `_amd64.deb` 结尾的安装包，在下载目录运行下方命令，然后从应用菜单打开 **Sync Claude**。 |

```sh
sudo apt install ./sync-claude_*_amd64.deb
```

## 快速开始

1. 在 Claude Desktop 中登录并进入一次 **Code**，然后打开 Sync Claude，点击 **保存当前账号** 并命名。
2. 添加另一个官方账号时，macOS 选择 **添加官方账号**，Ubuntu 选择 **登录新账号**，再重复上一步。使用第三方服务时，选择 **添加 API 配置**（Ubuntu 为 **添加 API**），填写服务地址和 API Key。新添加的 Key 保存在系统钥匙串或桌面密钥环中。
3. 等当前 Code 任务完成或可以暂停后，选中目标账号或 API 配置并点击切换。Claude Desktop 重开后，进入 Code 即可继续已有会话。只想补齐当前账号的记录时，点击 **同步并重载**。

同步范围限于这台电脑上的本地 Code 数据。在 Claude 中主动删除本地会话后，下次同步也会从其他账号移除对应的列表记录。永久清理正文和备份需要单独确认。账号快照可能包含登录信息，请勿随问题反馈上传。[数据与恢复说明](docs/usage.md#归档与恢复)

## 从源码构建

获取源码后，在仓库根目录运行对应平台的命令。

```sh
git clone https://github.com/Chiiz0/Sync-Claude.git
cd Sync-Claude
```

**macOS** 需要 Xcode 和 Swift 5.9 或更高版本。以下命令先生成 `dist/Sync Claude.app`，再将它打包为同目录下的 DMG。

```sh
swift test
zsh scripts/build-app.sh
zsh scripts/build-dmg.sh
```

**Ubuntu** 使用 Ubuntu 24.04 和 Swift 6.1 构建。其他 Ubuntu 环境可通过 Docker 运行同一打包脚本，生成的 `.deb` 位于 `dist/`。

```sh
./scripts/build-deb.sh
```

## 文档与反馈

- 账号管理、同步规则与命令行诊断见[使用指南](docs/usage.md)。
- 查看各版本的变化，或了解如何打包、签名与公证。[更新日志](CHANGELOG.md) · [发布指南](docs/releasing.md)
- 反馈问题时，请附上操作系统、Sync Claude 和 Claude Desktop 版本，以及脱敏后的复现步骤。[GitHub Issues](https://github.com/Chiiz0/Sync-Claude/issues)

## 许可与致谢

项目采用 [MIT 许可证](LICENSE)，由社区独立维护。配置切换与恢复的设计参考了 [CC Switch](https://github.com/farion1231/cc-switch)。
