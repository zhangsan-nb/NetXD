# 安装 NetXD

## 使用 DMG

1. 下载 `NetXD-macOS-arm64.dmg` 及对应的 `.sha256` 文件。
2. 在终端执行 `shasum -a 256 -c NetXD-macOS-arm64.dmg.sha256` 核对摘要。
3. 打开 DMG，将 NetXD 拖入“应用程序”。
4. 在“应用程序”中右键 NetXD，选择“打开”。

NetXD 当前使用临时签名，未经 Apple Developer ID 公证。如果系统仍提示无法打开，
请仅在确认下载来源并核对 SHA‑256 后执行：

```sh
xattr -dr com.apple.quarantine /Applications/NetXD.app
open /Applications/NetXD.app
```

## 4G 模块

NetXD 2.0 已内置纯原生 IOKit USB 直连引擎，不再依赖 DJOneHub 或 libusb。直接插入大疆第一代 4G 模块即可自动识别。

- 首次使用前，模块应处于 ECM 上网模式；如果尚未切换，可在 NetXD 面板展开 **DJI 4G** 后点击 **「切 ECM 上网」** 一键完成。
- 为避免合盖休眠后 macOS 拦截 USB 重新握手，建议在「系统设置 → 隐私与安全性 → 允许配件连接」中选择 **「始终」**。

## 权限说明

- **定位权限**：macOS 要求定位权限才能列出附近 Wi‑Fi 名称。首次打开 Wi‑Fi 列表时选择允许，之后可在「系统设置 → 隐私与安全性 → 定位服务」中修改。
- **通知权限**（可选）：用于后台收到新短信时推送系统横幅与快捷复制验证码。

从源码反复重新编译会改变临时签名。开发者可以设置 `NETXD_CODE_SIGN_IDENTITY`，使用自己稳定的代码签名身份构建：

```sh
NETXD_CODE_SIGN_IDENTITY="Apple Development: Your Name" ./build-app.sh
```

## 卸载

退出 NetXD，然后将 `/Applications/NetXD.app` 移到废纸篓。如需彻底清除本地短信缓存、流量统计与旧日志，可删除：

```text
~/Library/Application Support/NetXD/
~/Library/Logs/NetXD/
```
