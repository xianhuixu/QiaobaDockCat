<div align="center">
  <img src="DockCatApp/DockCat/Resources/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" alt="乔巴桌宠图标" width="112" />
  <h1>乔巴桌宠 · QiaobaDockCat</h1>
  <p>一只住在 macOS 程序坞上的手绘水彩风桌面陪伴小猫 —— 集成 <strong>Kimi Code 对话与自然语言指挥</strong>、<strong>健康提醒/番茄钟</strong>、<strong>快捷效率工具</strong> 与 <strong>深度低功耗 Swift 6 原生动画引擎</strong>。</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-12%2B%20(Liquid%20Glass%2026%2B)-0071e3?style=flat-square" alt="macOS 12+" />
    <img src="https://img.shields.io/badge/Swift-6%20(Zero%20Deps)-F05138?style=flat-square" alt="Swift 6" />
    <img src="https://img.shields.io/badge/Architecture-Apple%20Silicon-333333?style=flat-square" alt="Apple Silicon" />
    <img src="https://img.shields.io/badge/License-PolyForm%20Noncommercial%201.0.0-4c1?style=flat-square" alt="License" />
  </p>
</div>

---

> [!IMPORTANT]
> ### 二次开发声明、原作者致谢与非商业用途声明
> - **原项目来源与致谢**：本项目基于开源项目 **[Auwuua/DockCat](https://github.com/Auwuua/DockCat)**（基于 `v0.7.0`，commit `2ffea13`）进行**二次开发与深度定制**。衷心感谢原作者 **Auwuua** 创造了优雅、安静、充满温度的 macOS DockCat 桌面陪伴小猫构思与基础架构！
> - **个人自用 & 非商业声明**：本仓库仅为本人**个人日常自用、技术学习与兴趣实践**而定制开发，**绝不用于任何商业用途**（不销售、不收费分发、不捆绑商业产品）。
> - **开源协议**：本项目完整保留并严格遵守原项目的 **[PolyForm Noncommercial License 1.0.0](LICENSE.txt)**，下文详细记录了相对原版 DockCat 的全部修改与新增内容。
>
> *Notice (English): This repository is a personal, non-commercial derivative project built upon **[Auwuua/DockCat](https://github.com/Auwuua/DockCat)** (v0.7.0, commit `2ffea13`). Sincere thanks to **Auwuua** for the original DockCat design and foundation. This fork is strictly for personal use only and is not intended for any commercial purpose, in full compliance with the [PolyForm Noncommercial License 1.0.0](LICENSE.txt).*

---

## 乔巴形象预览

以自家小猫「乔巴」为原型定制的柔和手绘水彩画风（13 套统一 `640×640` 透明序列帧，精细保留自然绒毛与胡须边缘，无粗黑贴纸描边）：

<table>
  <tr>
    <td align="center"><img src="assets/flow_seeds/walk_seed.jpg" alt="乔巴漫步" width="260" /></td>
    <td align="center"><img src="assets/flow_seeds/idle_seed.jpg" alt="乔巴端坐" width="260" /></td>
    <td align="center"><img src="assets/flow_seeds/stretch_peak.jpg" alt="乔巴伸懒腰" width="260" /></td>
  </tr>
  <tr>
    <td align="center"><b>漫步巡逻（walk）</b></td>
    <td align="center"><b>自然端坐（idle）</b></td>
    <td align="center"><b>舒展伸懒腰（stretch）</b></td>
  </tr>
</table>

---

## 相对原版 DockCat 的核心改造与特色

本项目在保留原版 DockCat「程序坞陪伴、拖拽抱起、外出带回收藏品、自定义资源包与本地数据备份」的基础上，进行了全面重构与功能扩展：

### 1. Kimi Code CLI 对话 + 自然语言指挥乔巴
- **原生内嵌 Kimi Code 对话窗口**（`UI/KimiChat/`）：直接对接本机 `kimi` CLI（兼容 Kimi Code CLI `2.11+`），支持 `stream-json` 实时流式回复、多轮会话续接（`-S`）、一键「在终端中接力」、工作目录切换，以及「安全问答（只读护栏）」与「自动执行（允许工具读写/终端接力附带 `--yolo`）」双权限模式。
- **自然语言 & 快捷指令控猫引擎**（`QiaobaCommandEngine.swift`）：
  - 支持直接用自然语言指挥乔巴（如「伸个懒腰，然后帮我开个番茄钟」「去屏幕边缘溜达一圈」），Kimi 回复中的 `[[QIAOBA:...]]` 结构化指令会被无感剥离并自动执行，气泡下方回显已执行徽章；
  - 支持 `/cat`、`/乔巴` 零延迟本地直控命令；
  - 输入框内置 **12 个一键快捷指挥芯片**，涵盖 **动作表演 / 状态切换 / 番茄钟与健康面板 / 备忘录与软件启动** 4 大能力。

### 2. 桌面效率协同工具套件
- **5 键液态玻璃快捷中枢（`UI/QuickHub/`）**：单击乔巴弹出半透明悬浮条（Kimi 对话 / 写备忘录 / 快捷软件 / 健康提醒 / 撸一下），在 macOS 26+ 上采用原生 `NSGlassEffectView` Liquid Glass 材质，低版本自动降级毛玻璃。
- **健康提醒中心 & 番茄钟（`Core/Health/` & `UI/Health/`）**：整合喝水、起身走动、护眼远眺、颈椎放松、自定义提醒、免打扰时段、今日打卡记录与番茄钟专注倒计时，并联动顶部状态栏（`UI/StatusBar/`）。
- **快捷备忘录（`UI/QuickNote/`） & 快捷软件启动器（`UI/AppLauncher/`）**：随时随地随手记录并支持同步至系统「备忘录」，或一键唤起常用 App。
- **屏幕四边巡逻 & 气泡防裁切**：支持仅在 Dock 上沿活动或沿屏幕四边自由爬行；脚掌精确贴合 Dock 边缘，提醒气泡自动按屏幕可视区防裁切并紧贴乔巴上方。

### 3. 专属 13 套动画与全本地化资产管线
- **13 套统一规范精灵动画**（`Resources/DefaultCat/animations/`）：涵盖 `walk`、`idle`、`rest_loaf`、`curled_sleep`、`belly_lounge`、`stretch`、`yawn`、`held`、`pounce_crouch`、`groom_paw`、`nose_lick`、`tail_swish`、`thinking`，全部统一至 `640×640` 画布、脚底基线对齐、比例一致，切状态无跳变。
- **纯本地 Apple Silicon 后处理与质检工具**（`scripts/` & `docs/Flow_Production_Guide.md`）：
  - `scripts/vision_matte.swift`：直接调用 macOS 原生 `Vision.framework`（`VNGenerateForegroundInstanceMaskRequest`）神经引擎高速抠图；
  - `scripts/build_sprites_from_flow.py`：自动循环切片、边缘去溢色、跨动作比例与基线校准；
  - `scripts/audit_sprites.py`：自动生成深浅双背景验收 GIF 与抖动/溢色量化报告。

### 4. 深度低功耗与 Swift 6 原生架构重构
- **纯 Swift 6 + AppKit / CoreAnimation，零第三方依赖**，单命令 `swiftc -O -swift-version 6` 零警告直出二进制。
- **单定时器统一行走引擎（`CatMotionController`）**：将物理位移与精灵切帧合入单一 `DispatchSourceTimer`（常规 24 Hz / 低电量模式 20 Hz），配合 `backingScaleFactor` 像素对齐与 `setMirrored` 脏检查，消除冗余重绘。
- **零分配帧调度与 Burst-then-Sleep（`SpriteAnimator`）**：复用单个 `DispatchSourceTimer`，静息/睡眠动作播完一轮完整呼吸后自动静置 `3.5~6.5s`（低电量模式加倍，静置期 **0 唤醒**）；状态切换保留 `0.12s` 柔和 Cross-Fade 过渡，非循环动作播完自动回切不僵死。
- **全屏遮挡自动休眠**：监听 `NSWindow.didChangeOcclusionStateNotification`，窗口被全屏遮挡时同步暂停精灵定时器、行走定时器及 `CALayer` 无限循环动画，CPU 与 WindowServer 合成降至近 0。
- **零拷贝 `CGImage` 热路径与低内存占用**：`PoseRenderer` 按屏幕缩放桶进行 8-bit BGRA 降采样解码，热路径直传 `CGImage` 跳过重复布局；所有辅助面板隐藏时主动卸载内容视图释放 `TimelineView` 与毛玻璃资源。实测常驻静息 CPU `< 0.5%`、`IDLEW = 0`，稳态物理内存约 `40–55 MB`。

---

## 目录结构

```text
QiaobaDockCat/
├── build_qiaoba_app.sh              # 一键 Swift 6 编译、打包并本地签名脚本
├── DockCatApp/DockCat/
│   ├── App/                         # 应用入口与协调器（主应用、外出礼物、快捷面板协同、菜单）
│   ├── Animation/                   # SpriteAnimator、PoseRenderer、CatMotionController
│   ├── Core/                        # 状态机、健康中心、备忘录、外出事件、资源包加载、备份与设置
│   ├── UI/                          # CatWindow、QuickHub、KimiChat、Health、QuickNote、AppLauncher、StatusBar
│   ├── Support/                     # 文案、日志、几何工具与运行时诊断
│   └── Resources/                   # DefaultCat（乔巴 13 套动画与静态姿）、Outing（29 个收藏品）、AppIcon
├── assets/                          # Flow 原始视频（flow_raw）与定妆图/提示词（flow_seeds）
├── scripts/                         # macOS Vision 本地抠图、序列帧构建与双背景质检脚本
├── docs/Flow_Production_Guide.md    # 乔巴角色风格锁定与 Google Flow 制作手册
└── LICENSE.txt                      # PolyForm Noncommercial License 1.0.0
```

---

## 本地构建与运行

### 环境要求
- macOS 12.0 及以上（Apple Silicon，macOS 26/27 自动启用原生 Liquid Glass 效果）
- Xcode Command Line Tools（内置 `swiftc`）
- （可选）如需使用内嵌的 Kimi 对话功能，请先在本地安装并登录 [Kimi Code CLI](https://moonshotai.github.io/kimi-code/)（默认自动检测 `~/.kimi-code/bin/kimi`）

### 一键编译安装

```bash
git clone https://github.com/xianhuixu/QiaobaDockCat.git
cd QiaobaDockCat

# 编译并生成 build/乔巴桌宠.app（Swift 6，零第三方依赖）
./build_qiaoba_app.sh

# 安装到「应用程序」并启动
rm -rf "/Applications/乔巴桌宠.app"
ditto build/乔巴桌宠.app "/Applications/乔巴桌宠.app"
open "/Applications/乔巴桌宠.app"
```

---

## 隐私与本地数据

- 除你主动在 Kimi 对话窗口发送消息（调用你本机已登录的 Kimi Code CLI）外，应用本身**不采集任何遥测、不含广告、无自有后台服务器**。
- 设置项、健康打卡记录、外出收藏品与快捷备忘录均仅存储在你的 Mac 本地，支持在设置中一键导出/恢复备份。

---

## 许可证与致谢

- 再次诚挚感谢 **[Auwuua/DockCat](https://github.com/Auwuua/DockCat)** 及其作者，让桌面陪伴小猫有了如此温暖的设计起点。
- 本项目沿用原项目的 **[PolyForm Noncommercial License 1.0.0](LICENSE.txt)**，**仅限个人非商业使用与学习交流，严禁任何形式的商业用途**。
