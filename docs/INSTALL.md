# 安装 NetXD

## 使用 DMG

1. 下载 `NetXD-macOS-arm64.dmg` 及对应的 `.sha256` 文件。
2. 在终端执行 `shasum -a 256 NetXD-macOS-arm64.dmg` 并核对摘要。
3. 打开 DMG，将 NetXD 拖入“应用程序”。
4. 在“应用程序”中右键 NetXD，选择“打开”。

NetXD 当前使用临时签名，未经 Apple Developer ID 公证。如果系统仍提示无法打开，
请仅在确认下载来源并核对 SHA‑256 后执行：

```sh
xattr -dr com.apple.quarantine /Applications/NetXD.app
open /Applications/NetXD.app
```

## 4G 模块

发行版已内置 DJOneHub。插入大疆第一代 4G 模块后启动 NetXD，无需运行额外安装器。
如果系统已有监听 `127.0.0.1:7575` 的 DJOneHub，NetXD 会复用已有实例。

首次使用前，模块应已处于上网模式。可点击菜单栏 NetXD 图标，再选择
“打开 DJOneHub…”进行检查。

## Wi‑Fi 权限

macOS 要求定位权限才能列出附近 Wi‑Fi 名称。首次打开 NetXD 的 Wi‑Fi 子菜单时
选择允许。之后可在“系统设置 → 隐私与安全性 → 定位服务”中修改。

从源码反复重新编译会改变临时签名。开发者可以设置
`NETXD_CODE_SIGN_IDENTITY`，使用自己稳定的代码签名身份构建：

```sh
NETXD_CODE_SIGN_IDENTITY="Apple Development: Your Name" ./build-app.sh
```

## 卸载

退出 NetXD，然后将 `/Applications/NetXD.app` 移到废纸篓。配置与日志位于：

```text
~/Library/Logs/NetXD/
```
