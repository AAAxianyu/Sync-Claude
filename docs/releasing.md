# 发布 macOS 和 Ubuntu 版本

两个平台使用同一份 `main` 发布提交。更新应用版本、构建号、Debian 包版本及 [更新日志](../CHANGELOG.md)。在该提交的 GitHub Actions「Build and test」运行中确认 macOS 两套 Desktop 适配测试、DMG 构建和 Ubuntu 检查均通过，记下 run ID。

## macOS 签名与公证

在 Apple Silicon 签名机上，从发布提交构建。下列命令在同一个终端会话中执行。将 `SIGNING_IDENTITY` 和 `notary_profile` 换成本机钥匙串中的 Developer ID Application 身份和已保存的公证凭据名称。

```sh
export SIGNING_IDENTITY='<Developer ID Application identity>'
notary_profile='<notarytool keychain profile>'
mkdir -p dist
work=$(mktemp -d "$PWD/dist/release.XXXXXX")
release_dir="$work/assets"
mkdir -p "$release_dir" "$work/stapled"

SYNC_CLAUDE_DIST_DIR="$work/build" zsh scripts/build-app.sh
app="$work/build/Sync Claude.app"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
codesign --verify --deep --strict "$app"
codesign -dv --verbose=4 "$app"
lipo -archs "$app/Contents/MacOS/SyncClaude"
```

核对版本、arm64 架构、Developer ID、Hardened Runtime 和安全时间戳。发行流程给用户拖出的应用和外层磁盘映像各自附加票据。先将签名应用压成临时 ZIP 提交给 Apple，保存返回的 submission ID。[Apple 公证与票据说明](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)

```sh
ditto -c -k --keepParent --norsrc --noextattr "$app" "$work/app-notary.zip"
xcrun notarytool submit "$work/app-notary.zip" --keychain-profile "$notary_profile" \
  --wait --output-format json > "$work/app-submission.json"
app_id=$(jq -er 'select(.status == "Accepted") | .id' "$work/app-submission.json")
xcrun notarytool log "$app_id" --keychain-profile "$notary_profile" "$work/app-notary-log.json"
jq -e '(.issues // []) | length == 0' "$work/app-notary-log.json"
```

公证状态为 `Accepted` 且日志无问题后，解压同一份提交包，给其中尚未启动的应用附票。然后从这份应用制作并签名正式 DMG。

```sh
ditto -x -k "$work/app-notary.zip" "$work/stapled"
stapled_app="$work/stapled/Sync Claude.app"
xcrun stapler staple "$stapled_app"
xcrun stapler validate "$stapled_app"
codesign --verify --deep --strict "$stapled_app"
zsh scripts/build-dmg.sh "$stapled_app" "$release_dir"
dmg="$release_dir/Sync-Claude-$version-macos-arm64.dmg"
codesign --verify --strict "$dmg"

xcrun notarytool submit "$dmg" --keychain-profile "$notary_profile" \
  --wait --output-format json > "$work/dmg-submission.json"
dmg_id=$(jq -er 'select(.status == "Accepted") | .id' "$work/dmg-submission.json")
xcrun notarytool log "$dmg_id" --keychain-profile "$notary_profile" "$work/dmg-notary-log.json"
jq -e '(.issues // []) | length == 0' "$work/dmg-notary-log.json"
```

确认这次 DMG 公证同样通过后，在已提交的映像上附票，再以只读方式挂载，检查实际交付的应用和 Applications 拖放入口。

```sh
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
codesign --verify --strict "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
hdiutil verify "$dmg"
(
  set -e
  mounted=$(mktemp -d "$work/mount.XXXXXX")
  hdiutil attach -readonly -nobrowse -mountpoint "$mounted" "$dmg"
  trap 'hdiutil detach "$mounted"' EXIT
  test "$(readlink "$mounted/Applications")" = /Applications
  installed="$mounted/Sync Claude.app"
  xcrun stapler validate "$installed"
  codesign --verify --deep --strict "$installed"
  spctl --assess --type execute --verbose=2 "$installed"
  cmp "$stapled_app/Contents/MacOS/SyncClaude" "$installed/Contents/MacOS/SyncClaude"
)
```

如果等待公证时终端断开，用已保存的 submission ID 运行 `xcrun notarytool info` 或 `xcrun notarytool wait` 查询进度。正式发布前，按首页步骤从最终 DMG 把应用拖到应用程序目录，在测试环境中打开并检查主窗口。[macOS 安装步骤](../README.md#安装)

## Ubuntu 软件包与发布资产

CI 在 Ubuntu 24.04 构建 amd64 软件包，再在 Ubuntu 24.04 和 26.04 安装同一份包，验证命令行、归档、GTK 和桌面密钥环。将 `RUN_ID` 设为发布提交对应的成功 CI 运行，下载其中的 `sync-claude-ubuntu-amd64` 工件，与已附票的 DMG 一起生成校验清单。

```sh
gh run download "$RUN_ID" -n sync-claude-ubuntu-amd64 -D "$release_dir"
(cd "$release_dir" && shasum -a 256 *.dmg *.deb > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
```

在 GitHub Release 发布最终 DMG、`.deb`、`SHA256SUMS` 和脱敏后的 `validation.json`。核对版本标签指向发布提交，从公开下载地址重新取得两个安装包并验证校验和。macOS 的 CI 使用 ad-hoc 签名，正式发行资产使用上面已通过公证的磁盘映像。
