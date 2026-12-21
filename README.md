<p align="center">
  <img src="Resources/NetXD-AppIcon-Master.png" width="128" alt="NetXD icon">
</p>

<h1 align="center">NetXD</h1>

<p align="center">
  原生、轻巧的 macOS 菜单栏工具，将 Wi‑Fi 与大疆第一代 4G 蜂窝模块统一融入系统体验。
</p>

<p align="center">
  <a href="https://github.com/Trouwlikesnow/NetXD/releases/latest">下载</a> ·
  <a href="docs/INSTALL.md">安装说明</a> ·
  <a href="#从源码构建">从源码构建</a>
</p>

## 为什么做 NetXD

大疆第一代 4G 模块（`EG25G-QDC507`）可以让 Apple Silicon Mac 拥有随身蜂窝上网能力，但 macOS 原生菜单栏只关注 Wi‑Fi，查看蜂窝信号、收发短信、切换默认路由和排查休眠断网往往要来回切换多个工具。

NetXD 2.0 采用 **纯原生 Swift + IOKit USB 直连**，**不再依赖 DJOneHub 或 libusb**，把 **Wi‑Fi 与 LTE 状态、默认路由切换、实时网速、短信收发、持久化流量统计、双网分流代理与休眠自愈** 统一放进一个轻量菜单栏入口。

> LTE 功能适配大疆第一代 4G 模块（`2ca3:4006`）。没有该设备时，NetXD 仍可作为 Wi‑Fi 状态、实时网速与网络切换工具使用。

## 核心功能

### 一眼识别当前网络 & 双模式状态栏图标

NetXD 读取 macOS 默认路由，展示的是系统 **当前实际承载流量** 的网络：

| 当前网络 | 经典图标 |
| --- | --- |
| Wi‑Fi | macOS 原生 Wi‑Fi 图标，随 RSSI 改变 |
| LTE | 蜂窝信号图标与 LTE，随模块信号改变 |
| 无可用网络 | 飞行模式图标 |

在设置中可切换为 **Duo 三合一图标**：
- 外圈圆弧显示 Mac 剩余电量，充电时变绿并显示顶部闪电（无内置电池自动隐藏）。
- 中间显示当前主网络的 Wi‑Fi 信号、LTE 字样或离线图标。
- 底部四个圆点实时显示大疆 4G 模块蜂窝信号，即使用 Wi‑Fi 上网也能一眼看到。

![菜单栏经典图标与 Duo 三合一图标](docs/images/menubar-icons.png)

### Wi‑Fi、默认路由切换与实时网速

- **一键切换默认路由**：面板顶部直接切换系统主出口为 **Wi‑Fi** 或 **LTE**（通过 macOS 原生 SystemConfiguration 授权）。
- **实时网速 + Top 5 应用速率排行**：面板展开时实时采样上下行速率；点击「实时网速」可按需展开当前活跃应用 Top 5 实时速率排行。
- **内置 Wi‑Fi 选择器**：按需扫描附近网络并支持搜索过滤、一键切网及未知网络密码输入，打开面板不触发无谓射频扫描。

![NetXD 网络主面板（深色与浅色）](docs/images/network-panel.png)

### 大疆 4G 模块原生直连与休眠自愈

- **零外部依赖**：纯 IOKit 直连 USB Interface 2 AT 通道，显示运营商、LTE 制式、信号 dBm、注册状态、USB 上网模式，支持一键切换 ECM 上网模式与重启模块。
- **全场景 `AppleUserECM` 僵死自动自愈**：覆盖系统睡眠唤醒（含睡前使用 Wi‑Fi）、息屏唤醒、USB 波动热插拔与手动切换 LTE 兜底；网卡缺失时面板主动显示琥珀色预警并提供一键「恢复网卡」。
- **SIM 卡完整信息与 PIN 解锁**：设置页可查看并复制 `IMEI`、`IMSI`、`ICCID` 与 `SIM PIN` 状态；若 SIM 处于 PIN 锁定态，支持在面板内直接输入 PIN 码解锁。
- **按需基站定位**：支持通过 `AT+QENG="servingcell"` 按需查询基站坐标并解析中文地名、一键跳转 Apple 地图。

### 完整短信收发与验证码管理

- **后台自动收信 + macOS 系统通知**：收到新短信自动推送系统横幅，含验证码时附带 **「复制验证码」** 快捷按钮，不打开面板也能直接复制。
- **发送与回复**：支持发送中文短信与长短信（自动 UCS-2 / GSM 7-bit PDU 编解码），支持单条回复、全文复制与关键词搜索。
- **清理与号码管理**：支持单条删除、清空本地缓存（带已删屏蔽表防回流）、**验证码已读 30 分钟自动删除**，以及按 ICCID 自动记忆自定义本机号码。

![NetXD 短信收发、后台通知与隐私模式](docs/images/sms-panel.png)

### 持久化流量统计 & 双网代理分流

- **本次 / 今日 / 本月 4G 流量统计**：跨重启与休眠持久化累计，按零点与月初自动滚动归零，支持按维度清零。
- **内置双网 SOCKS5 代理 + 独立 App 分流窗口**：
  - 本地同时提供物理网卡硬绑定出口：**4G（`:1080` → `enX`）** 与 **Wi‑Fi（`:1081` → `en0`）**，绕过 TUN 虚拟网卡防回环。
  - 独立弹窗自动扫描全部已安装应用（自动提取主进程与 Helper 进程名），为每个 App 自由指定 **默认 / 4G / Wi‑Fi**，一键复制/导出 **纯增量 Clash Verge Merge YAML**（不覆盖原订阅）或 **Quantumult X 双网节点**。

![NetXD 双网代理与 App 分流窗口](docs/images/split-routing-window.png)

### 系统体验与隐私

- **演示隐私模式**：顶栏眼睛图标一键开启，自动打码隐藏手机号、发件人、短信正文、验证码、通知内容、基站位置及 `IMEI`/`IMSI`/`ICCID`。
- **登录时自动启动**：基于 macOS 原生 `SMAppService`。
- **外观与应用内更新**：支持浅色 / 深色 / 跟随系统主题，内置 GitHub Releases 更新检查。

## 原生、轻量、低占用

NetXD 使用 **原生 Swift + C（IOKit）** 编写，没有 Electron、WebView、libusb 或外挂守护进程：

- 主二进制仅约 **3.2 MB**，空闲约占 **13–15 MB 内存，CPU 0.0%**
- 面板关闭后自动延迟释放视图内存，不常驻窗口、不显示 Dock 图标
- 默认路由与 USB 插拔均由系统事件驱动；息屏或拔出模块时自动停止轮询定时器

## 快速安装

1. 从 [Releases](https://github.com/Trouwlikesnow/NetXD/releases/latest) 下载 `NetXD-macOS-arm64.dmg`。
2. 打开 DMG，将 NetXD 拖入“应用程序”。
3. 首次运行请右键 NetXD，选择“打开”。
4. 如需 LTE，直接插入大疆第一代 4G 模块即可使用，无需额外驱动或伴随软件。
5. 首次打开 Wi‑Fi 列表时允许定位权限，以便 macOS 返回附近 Wi‑Fi 名称。

当前发行版使用临时签名，未经 Apple 公证。完整步骤见 [安装说明](docs/INSTALL.md)。

## 系统要求

- Apple Silicon Mac
- macOS 13 Ventura 或更高版本
- LTE 功能：大疆第一代 4G 模块（`EG25G-QDC507`）

## 从源码构建

先安装 Xcode Command Line Tools：

```sh
xcode-select --install
```

然后克隆并构建：

```sh
git clone https://github.com/Trouwlikesnow/NetXD.git
cd NetXD
chmod +x build-app.sh build-dmg.sh
./build-app.sh
open dist/NetXD.app
```

生成可分发 DMG：

```sh
./build-dmg.sh
```

产物位于 `dist/`。

## 隐私

- 所有网络状态、短信缓存（`~/Library/Application Support/NetXD/`）与流量记录均仅保存在本机，不上传任何云端服务器
- 本地双网 SOCKS5 代理仅监听 `127.0.0.1`
- `IMEI`、`IMSI`、`ICCID` 仅在设置页本地展示并支持演示隐私模式一键打码
- 定位权限仅用于 CoreWLAN 扫描附近 Wi‑Fi 名称与按需逆地理编码
- 仅在用户主动触发「基站定位」或「检查更新」时发起对应外部网络请求

## 已知限制

- 当前发行包仅支持 Apple Silicon
- LTE 能力仅适配大疆第一代 4G 模块
- Wi‑Fi 发射热点时通常无法同时作为普通 Wi‑Fi 客户端
- 未经 Apple Developer ID 公证，首次运行需要右键打开

## 许可证

NetXD 2.0 发行包完全由原生自研代码构建，采用 [MIT License](LICENSE)。历史第三方说明见 [第三方声明](THIRD_PARTY_NOTICES.md)。

## 致谢

- [ZenGeekLabs/DJOneHub](https://github.com/ZenGeekLabs/DJOneHub)

## 我的其他项目

<table>
<tr>
<td width="50%" valign="top" align="center">

<img src="others/便便历险记图标.jpg" width="96" alt="便便历险记图标">

<h3>便便历险记</h3>
<p><strong>鸿蒙 App</strong></p>

<div align="left">
<ol>
<li>轻松便捷的排便计时，设置时长提醒，避免久坐。</li>
<li>记录健康相关的便便指标，结合月视图实现数据回溯。</li>
<li>融合抽卡玩法，让排便记录更有趣。</li>
<li>便便健康小知识轻科普，每日打卡，养成健康的排便习惯。</li>
</ol>
</div>

<img src="others/便便历险记二维码.png" width="140" alt="便便历险记二维码">
<p>扫码体验</p>

</td>
<td width="50%" valign="top" align="center">

<img src="others/picksy图标.png" width="96" alt="Picksy 图标">

<h3>Picksy 做决定</h3>
<p><strong>小程序 / 鸿蒙 App</strong></p>

<div align="left">
<ol>
<li>选择工具百宝箱，包含骰子、扭蛋、转盘、掷杯等多种玩法。</li>
<li>鸿蒙 App：3D 模型结合物理感应，动作配合震感，体验更真实。</li>
<li>小程序：3D 模型结合触感引擎，动作配合震感，体验更真实。</li>
</ol>
</div>

<table>
<tr>
<td align="center" valign="top">
<img src="others/Picksy%20小程序二维码/gh_538ce485f628_860.jpg" width="140" alt="Picksy 小程序二维码">
<br><strong>小程序</strong><br>扫码体验
</td>
<td align="center" valign="top">
<img src="others/picksy%20二维码.png" width="140" alt="Picksy 鸿蒙 App 二维码">
<br><strong>鸿蒙 App</strong><br>扫码体验
</td>
</tr>
</table>

</td>
</tr>
</table>
