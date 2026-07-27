<p align="center">
  <img src="Resources/NetX-AppIcon-Master.png" width="128" alt="NetX icon">
</p>

<h1 align="center">NetX</h1>

<p align="center">
  原生 macOS 菜单栏网络状态工具，在 Wi‑Fi 与蜂窝网络之间保持清晰可见。
</p>

<p align="center">
  <a href="https://github.com/Trouwlikesnow/NetX/releases/latest">下载</a> ·
  <a href="docs/INSTALL.md">安装说明</a> ·
  <a href="#从源码构建">从源码构建</a>
</p>

## 功能

- 按系统默认路由显示当前实际使用的 Wi‑Fi、LTE 或离线状态
- Wi‑Fi 与 LTE 图标随信号强度变化
- 显示当前 Wi‑Fi 名称和实时上下行速度
- 原生风格 Wi‑Fi 列表、网络切换和密码输入
- 查看运营商、蜂窝信号、注册状态、模式与会话流量
- 自动启动安装包内置的 DJOneHub，无需单独安装
- 仅驻留菜单栏，不显示 Dock 图标

## 快速安装

1. 从 [Releases](https://github.com/Trouwlikesnow/NetX/releases/latest) 下载
   `NetX-macOS-arm64.dmg`。
2. 打开 DMG，将 NetX 拖入“应用程序”。
3. 首次运行请右键 NetX，选择“打开”。
4. 插入大疆第一代 4G 模块；NetX 会自动启动内置 DJOneHub。
5. 首次打开 Wi‑Fi 列表时，允许定位权限以读取附近网络名称。

当前发行版未经 Apple 公证，完整排障步骤见 [安装说明](docs/INSTALL.md)。

## 系统要求

- Apple Silicon Mac
- macOS 13 Ventura 或更高版本
- 大疆第一代 4G 模块（蜂窝功能）

不连接 4G 模块时，Wi‑Fi 状态、测速和网络选择功能仍可正常使用。

## 从源码构建

安装 Xcode Command Line Tools：

```sh
xcode-select --install
```

克隆并构建：

```sh
git clone https://github.com/Trouwlikesnow/NetX.git
cd NetX
chmod +x build-app.sh build-dmg.sh
./build-app.sh
open dist/NetX.app
```

生成 DMG：

```sh
./build-dmg.sh
```

产物位于 `dist/`。仓库中的 `Vendor/DJOneHub` 会自动嵌入 App。

## 工作方式

NetX 使用 Network 与 SystemConfiguration 监听默认路由，以 CoreWLAN 读取 Wi‑Fi
状态。只有 LTE 是主网络时才每 10 秒读取一次蜂窝信号；完整 DJOneHub 信息只在
打开菜单时请求。实时网速仅在菜单打开期间采样，关闭后立即停止。

如果 `127.0.0.1:7575` 已有 DJOneHub 实例，NetX 会直接复用；否则启动 App 内置
实例。NetX 正常退出时只停止由自己启动的实例。

## 隐私

- 所有状态均在本机处理
- DJOneHub API 仅监听 `127.0.0.1`
- NetX 不收集、上传或显示 IMEI、IMSI、ICCID
- 定位权限仅用于 CoreWLAN 返回附近 Wi‑Fi 名称

## 许可证

NetX 源码采用 [MIT License](LICENSE)。

内置 DJOneHub 采用 **PolyForm Noncommercial 1.0.0**，仅允许非商业用途，
不属于 MIT 授权范围。详情见 [第三方声明](THIRD_PARTY_NOTICES.md)。

## 致谢

- [ZenGeekLabs/DJOneHub](https://github.com/ZenGeekLabs/DJOneHub)
- Apple AppKit、Network、SystemConfiguration 与 CoreWLAN
