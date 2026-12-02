# 发布 macOS 和 Ubuntu 版本

两个平台的发布源码来自 `main`。选定发布提交后，可在该提交的 GitHub Actions「Build and test」记录中查看 macOS 和 Ubuntu 的验证结果。

## Ubuntu 软件包

在 `scripts/build-deb.sh` 中更新 Debian 包版本。CI 在 Ubuntu 24.04 上构建 amd64 软件包，并在 24.04 和 26.04 上安装同一份包，验证命令行、归档、GTK 和桌面密钥环。该次运行的 `sync-claude-ubuntu-amd64` 工件包含已测试的 `.deb`。

记录发布提交对应的成功 CI run ID，在打包步骤中下载该运行验证过的 `.deb`。

## macOS 应用

默认本地构建不需要开发者证书。公开分发包在 macOS 签名机上制作；证书私钥和公证凭据仅保存在本机钥匙串，不提交 Git 或上传到 Release。

### 测试与签名

先更新 `scripts/build-app.sh` 中的版本/构建号及 `CHANGELOG.md`，运行：

```sh
swift test
SYNC_CLAUDE_TEST_DESKTOP_VERSION=4.4212.0 swift test
SIGNING_IDENTITY='<Developer ID Application identity>' zsh scripts/build-app.sh
codesign --verify --deep --strict 'dist/Sync Claude.app'
codesign -dv --verbose=4 'dist/Sync Claude.app'
```

确认签名类型为 Developer ID Application，包含 Hardened Runtime 和安全时间戳。应用不需要额外放宽运行时的 entitlement。

### 公证与票据

使用已通过 `notarytool store-credentials` 保存的本机 profile。以下 `<profile>` 是名称，不是密码：

profile 是公证登录凭据的本机别名，不绑定某个应用。经核对开发者团队及权限后，同一团队的多个应用可以使用同一 profile；各应用仍须保留自己的 bundle identifier、签名和发布资产。

```sh
ditto -c -k --keepParent --norsrc --noextattr \
  'dist/Sync Claude.app' dist/notary-submission.zip
xcrun notarytool submit dist/notary-submission.zip \
  --keychain-profile '<profile>' --output-format json
```

保存返回的 submission ID，后续只查询该 ID，不重复上传：

```sh
xcrun notarytool info '<submission-id>' --keychain-profile '<profile>'
xcrun notarytool log '<submission-id>' --keychain-profile '<profile>' \
  .build/notarization-log.json
```

仅在状态为 `Accepted`、日志无待处理问题时继续：

```sh
xcrun stapler staple 'dist/Sync Claude.app'
xcrun stapler validate 'dist/Sync Claude.app'
codesign --verify --deep --strict 'dist/Sync Claude.app'
spctl --assess --type execute --verbose=2 'dist/Sync Claude.app'
```

按照 [Apple 公证文档](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)，将票据附加到应用后重新打包。ZIP 本身不能附加票据；最终压缩包必须包含已附加票据的应用。

在首次启动之前完成票据附加和打包。本次签名机对已运行的构建目录拒绝写入，`stapler` 返回 Error 73；从同一已公证 ZIP 解压出尚未启动的副本后，票据附加、签名和 Gatekeeper 校验均正常通过，无需修改签名或放宽系统保护。

### 打包与发布

在新目录中打包已附加公证票据的应用，下载同一提交的 Ubuntu 软件包，生成覆盖两个平台的校验清单。以下命令读取本次构建的版本号，`RUN_ID` 取自发布提交的成功 CI 运行。

```sh
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' 'dist/Sync Claude.app/Contents/Info.plist')
release_dir=$(mktemp -d "$PWD/dist/release-$version.XXXXXX")
ditto -c -k --keepParent --norsrc --noextattr \
  'dist/Sync Claude.app' "$release_dir/Sync-Claude-$version-macos-arm64.zip"
gh run download "$RUN_ID" -n sync-claude-ubuntu-amd64 -D "$release_dir"
(cd "$release_dir" && shasum -a 256 *.zip *.deb > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
```

将最终 ZIP 解压到新目录，验证签名、公证票据、Gatekeeper 和可执行文件架构。从解压产物启动应用做冒烟检查。将 ZIP、`.deb`、`SHA256SUMS` 与脱敏后的 `validation.json` 一起作为 Release 资产。

提交已验证源码，建立版本标签，通过 `gh` 创建 Release。发布后下载资产再次比较 SHA-256，并核对本地 HEAD、远端分支和标签一致。macOS 的 CI 使用 ad-hoc 签名。
