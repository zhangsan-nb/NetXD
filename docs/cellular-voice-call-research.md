# NetXD 蜂窝语音通话与录音技术调研报告

> 调研对象：大疆第一代 4G 增强图传模块（Quectel `EG25G-QDC507` / 高通 MDM9607，USB `2ca3:4006`）在 macOS 13+（Apple Silicon）原生应用中的双向语音通话与双声道录音方案。  
> 调研依据：对照本地开源参考项目 `MaVo`、`CellDock` 及社区项目 `EC25Toolbox`、`CellBridge-mac` 的实际源码与协议实现。

---

## 1. 核心结论

1. **技术可行，但属于重型子系统**：在大疆 4G 模块上实现 macOS 端拨号、接听、双向语音、DTMF 按键与双声道 M4A 录音完全可行，但代码复杂度高（预计 4,000–6,000 行 Swift/C 及嵌入式交叉编译链路）。
2. **大疆 `QDC507` 定制固件的最大门槛**：
   - 标准移远 `EG25-G` 固件原生支持 `AT+QPCMV=1,0`（通过 USB Interface 1 直接收发 8 kHz 原始 PCM 语音流）或 `AT+QPCMV=1,2`（USB UAC 声卡）。
   - **大疆定制 `QDC507` 固件裁剪/禁用了标准 `AT+QPCMV` 语音通路**。因此 `MaVo` 与 `CellDock` 在检测到固件标识包含 `QDC507` 时，均放弃 `AT+QPCMV`，改走 **「ADB 临时注入模块端 ARM 内核音频驱动 + 用户态 PCM 桥接进程 → `/dev/ttyGS0`（USB Interface 1）→ Mac `AVAudioEngine`」** 路径。
3. **开源许可隔离（极重要）**：NetXD 主源码采用 **MIT License**；参考项目 `CellDock` 为非商业许可、`EC25Toolbox` 为 AGPL-3.0。若未来在 NetXD 中自研语音模块，必须采用独立洁净实现，不能直接拷贝上述项目的代码或预编译二进制。

---

## 2. 端到端系统架构

```mermaid
flowchart LR
    subgraph Modem["大疆 4G 模块 (EG25G-QDC507 / MDM9607 Linux)"]
        DSP["高通 VoLTE / CS 语音 DSP"]
        ALSA["ALSA AFE / Q6Voice 混音器\n(hw:0,0 / hw:0,4 · 8kHz S16_LE)"]
        Bridge["ARM 用户态 PCM 桥接进程\n(libql_lib_audio.so.1)"]
        TTY["/dev/ttyGS0\n(USB Interface 1 Bulk IN/OUT)"]
        ATD["调制解调器 AT 引擎\n(USB Interface 2 Bulk IN/OUT)"]
        DSP <--> ALSA <--> Bridge <--> TTY
    end

    subgraph Mac["macOS · NetXD"]
        URC["AT 通道 + 常驻 URC 监听\n(RING / +CLIP / +CLCC / ATD / ATA / ATH / +VTS)"]
        USBAudio["USB Interface 1 音频传输线程\n(ioQueue · 4096B IN / 1600B OUT)"]
        Cond["麦克风调理与重采样\n(80Hz HPF + 3.4kHz LPF → 8kHz)"]
        Engine["AVAudioEngine + VoiceProcessingIO\n(系统硬件回声消除 AEC)"]
        Rec["双声道旁路录制队列\n(uplink.pcm + downlink.pcm → M4A)"]
        UI["来电通知 / 置顶浮窗 / 通话控制条 / 录音库"]
    end

    ATD <--> URC
    TTY <--> USBAudio
    USBAudio --> Engine
    Engine --> Cond --> USBAudio
    USBAudio -.-> Rec
    URC <--> UI
    Rec --> UI
```

---

## 3. 五大核心子系统技术细节

### 3.1 信令控制平面（USB Interface 2 · AT 通道）

| 功能 | AT 指令 / URC | 说明与避坑 |
| :--- | :--- | :--- |
| 来电号码显示 | `AT+CLIP=1` | 开启后随 `RING` 上报 `+CLIP: "<number>",...` |
| 查询通话权威状态 | `AT+CLCC` | 返回每路通话的方向（呼出/呼入）、状态（激活/保持/拨号/振铃/来电）、是否语音模式（`mode == 0`）和号码，最可靠的状态真源 |
| 发起语音呼叫 | `ATD<number>;` | **末尾必须带分号 `;`**，否则会被当成数据呼叫而非语音呼叫 |
| 接听 / 挂断 | `ATA` / `ATH`（或 `AT+CHUP`） | 拒接来电与挂断均使用 `ATH` / `AT+CHUP` |
| 通话中按键（DTMF） | `AT+VTS="1"` | 支持 `0–9`、`*`、`#`，用于客服语音导航 |
| 异步事件（URC） | `RING`、`+CRING:`、`+CLIP:`、`MO CONNECTED`、`NO CARRIER`、`BUSY`、`NO ANSWER` | 需通过行定界器（Framer）处理 USB 分包粘包 |

**对 NetXD 现有架构的改造要求**：
- NetXD 当前 [NetXDModemUSB.c](file:///Users/wangzeyao/project/DJI4G/NetXD/Sources/USBResetSupport/NetXDModemUSB.c) 采用“发一条 AT 等 `OK`”的半双工同步模型，平时不持续读 Interface 2。
- 要实现来电实时响铃，需把 Interface 2 升级为 **常驻异步读取循环（Reader Loop）+ 指令串口复用器**：空闲时挂起阻塞读 URC，有命令时加锁串行发送并把非目标回包继续派发给 URC 处理器，防止短信轮询与来电振铃互相吞包。

---

### 3.2 模块侧语音媒体桥接（QDC507 核心难点）

#### 路径 A：QDC507 定制固件（ADB 临时运行时注入）
1. **ADB 临时解锁**：
   - 通过 AT 指令 `AT+QADBKEY?` 获取 8 位数字质询码（Challenge），使用移远 MDM9x07 公开算法（MD5-Crypt，口令 `"SH_adb_quectel"`）计算 15 字符应答并写回解锁。
   - **安全原则**：所有文件仅推送到模块内存文件系统 `/tmp/`，不写入持久化分区，模块重启后自动完全还原。
2. **内核版本校验与声卡驱动加载**：
   - 先通过 ADB 检查 `uname -r`，必须与预编译的 ARM 音频内核模块（`.ko`）完全一致，否则拒绝加载以防内核 Panic。
   - 加载驱动并配置 ALSA UCM 路由，确保 `/dev/snd/` 音频设备节点就绪。
3. **ARM 侧 PCM 桥接进程（~1100 行 C）**：
   - 运行在模块内置 Linux 中，通过 `dlopen` 加载固件自带的 `libql_lib_audio.so.1`。
   - 打通高通 VoLTE / 语音混音通路：
     - 常见混音器：`AFE_PCM_RX_Voice Mixer VoLTE`、`VoLTE_Tx Mixer AFE_PCM_TX_VoLTE`（或旧版 `SEC_AUX_PCM_*` / `Incall_Music Audio Mixer MultiMedia1`、`MultiMedia1 Mixer VOC_REC_DL`）。
   - 打开 `hw:0,0` / `hw:0,4`（**8000 Hz、单声道 Mono、16-bit Signed Little-Endian**），全双工读写并与 `/dev/ttyGS0` 对接。
   - **端口冲突检查**：`/dev/ttyGS0` 映射到 Mac 端 **USB Interface 1**，该接口同时也是 GNSS NMEA 输出口，启用通话前必须检查 `AT+QGPS?` 确保 GNSS 处于关闭状态。

#### 路径 B：标准移远固件（`AT+QPCMV` / USB UAC）
- 若用户使用的是标准移远固件的 EG25-G/EC25：
  - `AT+QPCMV=?` 返回支持选项 `0` 时，可直接下发 `AT+QPCMV=1,0`，免去 ADB 注入，直接在 Mac 端 USB Interface 1 收发 8 kHz 原始 PCM。
  - 若开启 UAC 模式（`AT+QPCMV=1,2`），模块枚举为 macOS CoreAudio 设备，但需通过 C 语言 `CoreAudio` IOProc 桥接，并特别处理**通话中拔出 USB 导致 `AudioDeviceStop` 永久返回 `kAudioHardwareBadDeviceError` 的回调内存安全回收问题**。

---

### 3.3 macOS 侧双向实时音频引擎

参考 `MaVo` / `CellDock` 的 `VoiceAudioService` 与 `VoiceSignalProcessor`，Mac 端必须严格遵循实时音频工程规范：

1. **三队列隔离（杜绝 CoreAudio 线程阻塞）**：
   - `ioQueue`（`.userInteractive`）：独占 USB Interface 1 Bulk IN/OUT 循环；USB 接收缓冲使用 **4096 B**（防止主机短暂调度延迟触发 `g_serial` 合并突发包导致 `kIOReturnOverrun`），拆成 **640 B（40 ms @ 8 kHz）** 喂给播放队列。
   - `captureQueue`：处理麦克风采集、滤波、降采样与上行缓冲（上限 6400 B，防积压）。
   - `playbackQueue`：向 `AVAudioPlayerNode` 排程播放帧。
2. **回声消除（AEC）**：
   - 使用 `AVAudioEngine` 开启系统级 Voice Processing IO（`inputNode.setVoiceProcessingEnabled(true)`），解决 Mac 外放声音回灌内置麦克风导致对方听到严重回声的问题。
3. **麦克风抗混叠调理（48 kHz → 8 kHz）**：
   - 直接抽样降频会产生严重高频混叠杂音，必须先经过：
     - **80 Hz 一阶高通滤波器**（消除直流偏置与桌面低频震动）；
     - **双级 3400 Hz 低通滤波器**（满足 8 kHz 采样率的 4 kHz 奈奎斯特上限，贴合电话语音频带 300–3400 Hz）；
     - 线性插值重采样并限幅输出 `Int16` 小端 PCM。
4. **时钟漂移防护**：
   - 模块基带 8 kHz 时钟与 Mac 声卡 48 kHz 时钟存在 ppm 级漂移，长时间通话会造成播放队列缓慢膨胀或欠载；需将播放排队帧数硬限制在 **3200 帧（约 400 ms）** 内，超限丢弃最旧帧以保低延迟。

---

### 3.4 双声道通话录音与回放管线

参考 `CellDock` 的 `CallRecordingStore` / `CallRecordingCapture`，最稳健的录音架构采用 **「通话中零编码直写双临时流 + 挂断后异步对齐封装 M4A」**：

1. **通话期间（低开销、零阻塞）**：
   - 在 `VoiceAudioService` 的上行（本端已降采样 8 kHz PCM）和下行（远端 USB 收到 8 kHz PCM）各插入一个只读旁路回调。
   - 投递到低优先级串行队列 `.utility`，分别顺序追加写入临时目录的 `uplink.pcm` 和 `downlink.pcm`。
   - 设置 **2 MB 内存背压上限**（`maximumPendingBytes`）：若磁盘瞬时卡顿，宁可标记录音 `isIncomplete = true` 丢弃录音帧，也**绝不反压卡死实时通话音频线程**。
   - 记录 `firstUplinkAt` 与 `firstDownlinkAt` 时间戳，用于解决接通瞬间上下行声道起始时间差。
2. **挂断收尾（混音与 AAC 压缩）**：
   - 挂断后在后台队列读取两个原始 8 kHz PCM 文件，按首帧时间差补齐静音偏移，合成为 **双声道（左声道本端 / 右声道远端）或单声道混合**，经 `ExtAudioFile` / `AVAssetWriter` 编码为 **M4A（AAC）** 保存至 `~/Library/Application Support/NetXD/Recordings/`。
   - 8 kHz 语音编码为 AAC 体积极小（约 **150–250 KB/分钟**），兼顾清晰度与磁盘占用。
3. **录音库与波形播放**：
   - 元数据存 `recordings.json`（号码、呼入/呼出、开始时间、时长、自定义标题）。
   - 使用 `AVAudioPlayer` 支持倍速（1.0x / 1.25x / 1.5x / 2.0x）、进度拖拽、音量调节、重命名、导出与在 Finder 中显示；波形峰值可按需解码一次后缓存为少量归一化浮点数组。
4. **合规要求**：
   - 自动录音默认关闭；首次启用手动/自动录音时，应在界面明确提示用户遵守所在地通话录音法规并事先征得通话各方同意。

---

### 3.5 macOS 权限、交互与资源影响

- **新增系统权限**：
  - `Info.plist` 增加 `NSMicrophoneUsageDescription`（通话时按需向系统申请麦克风权限）。
  - 复用现有 `UNUserNotificationCenter` 增加来电通知分类（带「接听」「拒接」按钮）。
  - 可选：`NSContactsUsageDescription`（读取系统通讯录匹配来电/短信姓名）。
- **UI 交互形态**：
  - 来电时弹出非抢焦置顶 `NSPanel` 浮窗（即使 NetXD Popover 未打开也能立刻接听/拒接），同步播放自定义铃声。
  - 通话中在 NetXD 面板或浮窗展示：通话计时、静音、切换音频输入/输出设备、DTMF 拨号盘、录音按钮与红点计时、挂断按钮。
- **体积与内存影响评估**：
  - App 体积增加约 **1.5–3.0 MB**（主要来自模块端 ARM 驱动/桥接组件及铃声资源）。
  - **待机内存几乎不涨**（仅多一个极轻的 URC 读线程，仍可维持 ~15–18 MB）；**仅在实际通话期间**拉起 `AVAudioEngine` 和 Voice Processing IO，临时增加约 25–40 MB，挂断后立即释放。

---

## 4. 风险矩阵与前置检查

| 风险项 | 级别 | 说明与缓解策略 |
| :--- | :--- | :--- |
| **QDC507 固件/内核版本碎片化** | 高 | 不同批次大疆 4G 模块的 Linux 内核版本可能不同，预编译 `.ko` 需严格核对 `uname -r`，不匹配时优雅降级提示而非强行加载 |
| **运营商 VoLTE 与退网兼容性** | 中 | 国内 2G/3G 已大面积退网，SIM 卡必须开通 VoLTE 且模块 IMS 注册成功才能接打电话（需检测 `AT+QMBNCFG` / IMS 注册状态） |
| **热插拔与睡眠唤醒音频资源泄漏** | 中 | 通话中拔掉 USB 或合盖休眠时，必须先安全停止 `AVAudioEngine` 与录音收尾，防止 CoreAudio 回调野指针崩溃 |
| **法律与隐私合规（录音）** | 中 | 录音功能必须默认关闭并提供明确合规告知，录音文件仅存本地不上传 |
| **许可证清洁性** | 高 | 若正式开发，NetXD 保持 MIT 协议，须从零独立编写 C/Swift 桥接与音频代码 |

---

## 5. 若未来立项的推荐分阶段路线

若后续决定在 NetXD 中落地蜂窝语音能力，建议严格按以下 4 阶段渐进交付，避免一次性引入过大风险：

- **Phase 0 · 真机能力探针（1 天，零侵入）**  
  编写独立命令行探针，在你的实机 QDC507 上验证：`ATI` 固件版本、`AT+QPCMV=?`、`AT+CLCC`、IMS/VoLTE 注册状态及 `uname -r`，确认音频通路前提。
- **Phase 1 · 来电提醒与快捷拒接（2–3 天，低风险）**  
  将 USB Interface 2 升级为常驻 URC 监听，实现「来电系统通知 + 浮窗显示号码 + 一键挂断/拒接」（不涉及语音音频流，改动可控且对保号用户极实用）。
- **Phase 2 · 全双工语音通话 + DTMF（1–2 周，高难度）**  
  实现模块端 PCM 桥接与 Mac 端 `AVAudioEngine`（含 AEC 与抗混叠滤波），打通拨号、接听、静音、通话中按键。
- **Phase 3 · 双声道 M4A 录音与录音库（3–5 天，中难度）**  
  接入双流异步旁路录制、挂断混音转 M4A 及简易回放/导出管理。
