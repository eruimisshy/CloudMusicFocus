# 网易云音频焦点（CloudMusicFocus）

> 看视频时自动暂停网易云音乐 · Auto-pause NetEase Cloud Music when other apps play audio

macOS 菜单栏小工具：当**除网易云音乐以外**的应用开始出声（比如浏览器里看抖音、B 站、YouTube，或微信语音），自动**暂停网易云**；那个声音停下来后再**自动恢复**播放。只有由本工具暂停的播放才会被自动恢复，你手动停的不会被乱动。

再也不用一边看视频一边听见背景音乐串味，也不用每次手动去点暂停/播放。

- 其他声音**持续约 1.2 秒** → 暂停网易云（消息提示音、截图声这类短促音效会被忽略，不会误暂停）
- 其他声音**安静满约 3 秒** → 恢复网易云（够久，能跨过视频里说话的自然停顿，不会一闪一闪）
- CPU 占用约 **0.1%**，能耗几乎为零

**English**: A macOS menu-bar utility that automatically pauses **NetEase Cloud Music (网易云音乐)** whenever another app starts playing sound — e.g. watching short videos (Douyin / TikTok / Bilibili / YouTube) in a browser — and resumes it once that sound stops. Short transients like notification dings and the screenshot shutter are ignored. Only playback it paused itself is auto-resumed.

**关键词 / keywords**: 网易云音乐 自动暂停 · 看视频暂停音乐 · netease cloud music auto pause · pause music when playing video · macOS menu bar · audio ducking · 音频焦点

## 系统要求

- macOS **14.4** 及以上（在 macOS 26 上开发、验证）
- 网易云音乐 Mac 版（bundle id `com.netease.163music`）

## 权限（首次启动需要授权两项）

1. **辅助功能（Accessibility）**：用于读取并点击网易云的「控制 → 暂停/播放」菜单项。
2. **屏幕与系统录音（Screen & System Audio Recording）**：用于"听"除网易云外是否有其他应用在出声（只在实时回调里计算音量，不录音频内容、不落盘、不联网）。

菜单栏图标里也有「打开辅助功能权限设置 / 打开系统音频录制设置」的快捷入口。

## 使用

从菜单栏的波形图标进入：

- **启用自动暂停** —— 总开关
- **开机自启** —— 登录时自动启动（用系统 `SMAppService`，会出现在"系统设置 → 通用 → 登录项"）
- **重新启动监听** —— 授权后或异常时重建监听
- **诊断信息 / 导出网易云控件诊断** —— 排障用

命令行调试参数：`--diagnose`、`--pause`、`--resume`、`--dump-ax`、`--enable-login`、`--disable-login`、`--login-status`。

## 构建

```sh
./build.sh
```

产物在 `dist/网易云音频焦点.app`。

> **关于签名与"每次都要重新授权"**：`build.sh` 默认用 ad-hoc 签名，它每次重编译指纹都会变，于是 macOS 会把它当成新 App、**反复要求重新授予"系统音频录音"权限**（没授权时采集到的是一片静音，表现为"从不暂停"）。如果你会经常重建，建议用一张固定的自签证书签名，授权一次即可长期保留：
>
> ```sh
> export CMF_SIGN_IDENTITY="你的代码签名身份"
> export CMF_SIGN_KEYCHAIN="$HOME/Library/Keychains/xxx.keychain-db"   # 可选
> ./build.sh
> ```
>
> 自签证书**不需要被信任**——TCC 只要求签名在多次构建间保持一致。

## 工作原理

网易云音乐 3.x 是 CEF/Chromium 套壳应用：**不支持 AppleScript**，静态菜单 nib 里也没有播放控制项。但它在**运行时**会往菜单栏动态挂一个「控制」菜单（暂停/播放/上一首/下一首…，action 为 `controlItemTriggered:`）。本工具的做法：

- **检测**：用 CoreAudio 的进程 Tap（`AudioHardwareCreateProcessTap`，`stereoGlobalTapButExcludeProcesses` 排除网易云自身）做一个私有聚合设备，在实时回调里算 RMS 音量，超过阈值即认为"有其他声音"。计时用单调时钟，保证配置的秒数在任何设备上都是真实秒数。
- **控制**：通过辅助功能定位网易云那个动态「控制」菜单里的「暂停/播放」项并 `AXPress`。关键点：必须先给网易云的 App 元素设置 `AXManualAccessibility` + `AXEnhancedUserInterface`，否则未展开的菜单子项读不到。

### 为什么不用系统"正在播放（Now Playing）"信息？

控制中心的"正在播放"确实知道每个 App 的播放状态，但 **macOS 15.4 起苹果锁死了 MediaRemote 私有接口**，第三方进程读 Now Playing 一律返回空。按进程查 `kAudioProcessPropertyIsRunningOutput` 又是粘性的、区分不了播放/暂停。因此"录系统音频测音量"是目前唯一能真实反映"此刻有没有声音"的可用信号。

## 参考与许可

- Core Audio Tap 架构参考 BSD-2-Clause 项目 [insidegui/AudioCap](https://github.com/insidegui/AudioCap)。
- 网易云菜单控制思路参考 GPL-2.0-or-later 项目 [kyleneideck/BackgroundMusic PR #853](https://github.com/kyleneideck/BackgroundMusic/pull/853)。

本项目按 **GPL-2.0-or-later** 提供，见 [LICENSE](LICENSE)。
