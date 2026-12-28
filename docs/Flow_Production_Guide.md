# QiaobaDockCat · Google Flow Production Guide / 乔巴桌宠 Google Flow 生产指南

> **Pipeline Overview / 流水线总览**
> Google Flow（Nano Banana / Imagen 关键帧 + Veo Frames-to-Video / Ingredients-to-Video）
> → 本地 Mac（`scripts/build_sprites_from_flow.py` + 原生 macOS Vision matting）
> → `scripts/audit_sprites.py` 双背景 GIF 质检。
> **Colab 已彻底废弃，全流程不再使用任何 Colab 节点。**

---

## Section 1 · 全局风格与角色 Ingredient 锁定（必做第 0 步）

### 1.1 视觉风格基线锁（Style Baseline Lock）

所有关键帧与视频必须严格锁定在现有 `curled_sleep.png` 与 `belly_lounge_01.png` 的柔和绘本水彩质感上。每条提示词都必须包含以下风格锁语句（一字不改）：

> `delicate fine warm-taupe pencil and watercolor illustration, soft natural feathery fur silhouette, subtle warm cream shading, delicate translucent white whiskers, NO thick black/brown outline, NO warm espresso outlines, NO sticker border, NO cel-shading, NO heavy dark lineart`

**风格基线中文说明：** 细腻暖灰褐色铅笔 + 水彩插画；羽毛般柔软自然的毛发轮廓；暖奶油色柔和阴影；半透明白色细胡须；严禁粗黑/棕色描边、严禁暖咖啡色勾线、严禁贴纸描边、严禁赛璐璐式平涂上色、严禁重黑线稿。

### 1.2 乔巴精确花纹锁（CRITICAL · Qiaoba Exact Markings Lock）

乔巴是一只**纯乳白色短毛家猫**，配以下精确特征：

| 特征 / Feature | 精确描述 / Exact Description |
|---|---|
| 毛色 / Coat | Pure creamy-white domestic shorthair cat 纯乳白色短毛 |
| 耳内 / Inner ears | Soft pink inner ears 柔和粉色耳内 |
| 鼻子 / Nose | Tiny black triangle nose 小巧黑色三角鼻 |
| 眼睛 / Eyes | Pale sage-green almond eyes 淡鼠尾草绿杏仁眼 |
| 尾巴 / Tail | Fluffy ringed ginger-orange & dark-charcoal tail with a solid charcoal-black tip 蓬松环纹姜橙 + 深炭灰尾巴，尾尖纯炭黑 |

**⚠️ 额头斑块方向锁（区分"观众视角"与"解剖学左右"——防止 Veo/Flow 在 3/4 视角与侧面视角之间镜像花纹）：**

- **面向观众时（正面或 3/4 视角 / front or 3/4 view）：**
  - 暖姜橙色虎斑斑块位于 **观众视角的左额头 = 猫自己的右太阳穴（cat's right temple）**；
  - 深炭黑色椭圆斑块位于 **观众视角的右额头 = 猫自己的左太阳穴（cat's left temple）**。
  - 提示词写法：*"warm ginger-orange tabby patch on the viewer's LEFT forehead (cat's anatomical right temple); dark charcoal-black oval patch on the viewer's RIGHT forehead (cat's anatomical left temple)"*。

- **右向全侧面行走（`walk` / right-facing full side profile）时：**
  - 猫 **面向右行走**（与现有 `walk_01.png` 方向一致，保证 DockCat 水平翻转自然生效）；
  - 暖姜橙斑块在**近侧右太阳穴/额头**清晰可见，深炭黑椭圆斑块沿**远侧头顶（左冠）**微微露出。
  - 提示词写法：*"facing and walking to the RIGHT; warm ginger-orange patch prominently visible on the near right temple/forehead; dark charcoal-black oval patch subtly peeking along the far left crown"*。

> **黄金法则 / Golden Rule：** 花纹锚定猫的**解剖学侧别**（anatomical side），文字描述时始终同时标注"观众视角"与"解剖学侧"，禁止只写 "left / right"。这样无论 3/4 还是全侧面，Veo 都不会把花纹镜像。

### 1.3 统一摄影棚背景锁（Unified Studio Background Lock）

所有关键帧与视频必须包含以下背景锁语句（一字不改）：

> `pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor, zero ground contact shadow, zero vignette, zero gradient, strictly locked static camera, no camera pan, no zoom, no dolly`

**背景统一说明：**
- 无地面、无接触阴影、无暗角、无渐变；相机严格锁定，禁止推拉升移。
- **为何用 `#808080` 中灰而非蓝/绿幕：**
  1. 白毛与白胡须对中灰有干净的高对比度，抠像边缘无彩色残留；
  2. 姜橙斑块与炭黑斑块在中灰上对比清晰，不会被背景色污染；
  3. 鼠尾草绿眼睛在中灰上不会被绿幕的青色/绿色溢色（spill）染脏；
  4. 中灰是蓝幕/绿幕的"零溢色"替代方案——Vision matting 对它表现最稳定。

### 1.4 Flow Ingredients 准备步骤

1. 打开 Google Flow → **Ingredients** 面板。
2. 上传两张风格锚图作为 **Style Reference**：
   - `DockCatApp/DockCat/Resources/DefaultCat/poses/resting/curled_sleep.png`
   - `DockCatApp/DockCat/Resources/DefaultCat/animations/belly_lounge/belly_lounge_01.png`
3. （可选但强烈推荐）上传 `../cat photoes/` 中的真实照片作为 **Character Reference**，用于校准额头斑块方向、尾环纹与尾尖、粉色耳内等精确花纹。
4. 将下方 1.5 的 Master Turnaround 提示词作为第一个 Ingredient 生成，确认后再进入批次生成。

### 1.5 Master Character Sheet / Turnaround Ingredient Prompt（直接复制）

**用途：** 在 `#808080` 中灰上生成干净的 1:1 角色 Ingredient 锚点图，使全部 6 组动画共享完全一致的身材比例、头身比与水彩铅笔质感。

```
delicate fine warm-taupe pencil and watercolor illustration, soft natural feathery fur silhouette, subtle warm cream shading, delicate translucent white whiskers, NO thick black/brown outline, NO warm espresso outlines, NO sticker border, NO cel-shading, NO heavy dark lineart.

Character reference sheet of a single pure creamy-white domestic shorthair cat named Qiaoba, shown in a clean 1:1 turnaround: one row of four full-body views — front view, three-quarter view facing right, full side profile facing RIGHT, back view. Consistent identical character, identical head-to-body ratio, identical fluffy ringed ginger-orange & dark-charcoal tail with a solid charcoal-black tip across all four views.

Markings orientation (viewer perspective explicitly labeled): warm ginger-orange tabby patch on the viewer's LEFT forehead (cat's anatomical right temple); dark charcoal-black oval patch on the viewer's RIGHT forehead (cat's anatomical left temple) — maintained consistently in front and three-quarter views; in the side profile view the ginger-orange patch is visible on the near right temple and the charcoal patch peeks subtly along the far left crown.

Soft pink inner ears, tiny black triangle nose, pale sage-green almond eyes, translucent white whiskers. Standing neutral relaxed pose, all four paws visible, tail fully visible with at least 15% margin on all four sides of every view. Pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor, zero ground contact shadow, zero vignette, zero gradient, strictly locked static camera, no camera pan, no zoom, no dolly.
```

**中文意图说明：** 生成一张 1:1 四视角（正面 / 3/4 右向 / 全侧面右向 / 背面）角色设定锚点图，全部四视角共享同一身材比例与尾巴花纹，并显式锁定额头斑块在观众视角与解剖学两侧的对应关系。

---

## Section 2 · Step 1 首批验收动作（优先生成 `walk.mp4` + `idle.mp4`）

> **执行规则 / Rule：** 首批只生成 2 支循环动作并本地验收通过后再进入 Section 3。循环类片段一律 **Start Frame = End Frame**（同一张关键帧同时作为首尾帧上传），保证无缝循环。
>
> **画幅说明：** Google Flow / Veo 原生 **16:9 宽屏** 与 **1:1 方图** 均完全兼容——本地 `build_sprites_from_flow.py` 会自动按猫体比例居中并归一化到统一的 `640×640` 透明画布。若已备好种子图（如已归档的 `assets/flow_raw/seeds/walk_seed.jpg` 与 `idle_seed.jpg`），可直接跳过关键帧生图，直接上传到 Veo `Frames to Video` 同时作为 Start Frame 和 End Frame！

### 2.1 `walk.mp4` — 侧面全视角四拍漫步（Start Frame = End Frame）

**用途：** 桌面水平移动的行走循环；方向朝右，与现有 `walk_01.png` 一致，DockCat 水平翻转自然生效。

**① Start/End 共享关键帧图像提示词（Nano Banana / Imagen，1:1）：**

```
delicate fine warm-taupe pencil and watercolor illustration, soft natural feathery fur silhouette, subtle warm cream shading, delicate translucent white whiskers, NO thick black/brown outline, NO warm espresso outlines, NO sticker border, NO cel-shading, NO heavy dark lineart.

A pure creamy-white domestic shorthair cat in full side profile, facing and standing to the RIGHT, in a natural mid-stride neutral contact pose: one front paw and the opposite hind paw in soft ground contact, the other front paw lifted slightly, spine in a gentle natural level line, head level with a calm expression, fluffy ringed ginger-orange & dark-charcoal tail with a solid charcoal-black tip extending straight back in relaxed horizontal balance.

Markings: warm ginger-orange tabby patch prominently visible on the near right temple/forehead; dark charcoal-black oval patch subtly peeking along the far left crown of the head. Soft pink inner ears, tiny black triangle nose, pale sage-green almond eye visible in profile, translucent white whiskers.

Full body plus the FULL tail comfortably inside the frame with at least 15% clear margin on all four sides — no ear, paw, or tail tip touching the canvas edge. Pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor, zero ground contact shadow, zero vignette, zero gradient, strictly locked static camera, no camera pan, no zoom, no dolly.
```

**中文意图说明：** 1:1 全侧面朝右、中性触地中间步态；全身 + 整条尾巴完整入画、四边各留 ≥15% 余量；中灰背景零阴影。

**② Veo `Frames to Video` 运动提示词（同一张图同时上传为 Start Frame 和 End Frame）：**

```
Authentic natural feline four-beat walking gait in place, like walking on a treadmill, continuously facing RIGHT. Alternating shoulder-blade rise and fall, gentle supple spine undulation traveling along the back, subtle rhythmic head bob, natural counterbalancing sway of the fluffy ringed tail, soft natural paw lifts and contacts. The cat stays centered in frame, walking in place without drifting left, right, toward, or away from camera.

STRICTLY locked static camera, no pan, no zoom, no dolly. Zero shadows, zero floor, zero ground contact shadow. Soft watercolor-pencil fur texture preserved throughout; markings and colors never change.

FORBIDDEN: stiff rigid torso with only the legs moving; drifting off-frame or walking across the frame; camera movement of any kind; any shadow or ground plane; mirroring or swapping the forehead patches; thick dark outlines.
```

**中文意图说明：** 原地四拍猫步（跑步机式），肩胛交替起伏、脊柱柔韧波动、轻微头部节奏性点头、尾巴自然配平摆动；严禁躯干僵直只有腿动、严禁出画、严禁相机移动、严禁阴影、严禁花纹镜像。

### 2.2 `idle.mp4` — 自然 3/4 侧面坐姿呼吸待机（Start Frame = End Frame）

**① Start/End 共享关键帧图像提示词（Nano Banana / Imagen，1:1）：**

```
delicate fine warm-taupe pencil and watercolor illustration, soft natural feathery fur silhouette, subtle warm cream shading, delicate translucent white whiskers, NO thick black/brown outline, NO warm espresso outlines, NO sticker border, NO cel-shading, NO heavy dark lineart.

A pure creamy-white domestic shorthair cat in a relaxed natural three-quarter side-angle sitting pose, facing toward the right-front — a soft candid three-quarter sit, absolutely NOT a stiff flat front-facing mugshot. Front paws neatly tucked together, hindquarters settled to one side, fluffy ringed ginger-orange & dark-charcoal tail with a solid charcoal-black tip curled gracefully beside the hip. Soft pink inner ears, tiny black triangle nose, gentle pale sage-green almond eyes gazing softly forward, translucent white whiskers.

Markings orientation (viewer perspective explicitly labeled): warm ginger-orange tabby patch on the viewer's LEFT forehead (cat's anatomical right temple); dark charcoal-black oval patch on the viewer's RIGHT forehead (cat's anatomical left temple).

Full body plus the FULL curled tail comfortably inside the frame with at least 15% clear margin on all four sides. Pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor, zero ground contact shadow, zero vignette, zero gradient, strictly locked static camera, no camera pan, no zoom, no dolly.
```

**中文意图说明：** 1:1 自然 3/4 侧坐、朝右前方——明确**不是**僵硬正面证件照；前爪整齐收拢、尾巴优雅绕于臀侧；四边 ≥15% 余量。

**② Veo `Frames to Video` 运动提示词（同一张图同时上传为 Start Frame 和 End Frame）：**

```
A calm, relaxed sitting cat breathing gently: soft slow chest and belly breathing expansion and release, exactly one natural slow blink midway through the clip, one subtle single-ear twitch, and a slow graceful small arc curl of the tail tip. Minimal, soothing, loop-friendly motion; the body stays settled and does not shift position.

STRICTLY locked static camera, no pan, no zoom, no dolly. Zero shadows, zero floor. Soft watercolor-pencil fur texture preserved; markings, eye color and pose remain constant and consistent.

FORBIDDEN: walking or repositioning; camera movement; any shadow; exaggerated cartoonish motion; mirroring the forehead patches; thick dark outlines appearing.
```

**中文意图说明：** 柔和胸腹呼吸起伏 + 中段一次自然慢眨眼 + 单次耳朵微颤 + 尾尖轻缓小弧度摆动；位置不动、相机锁定、零阴影、花纹不镜像。

### 2.3 Step 1 本地验收命令（首批 2 支通过后立即执行）

```bash
# 1) 将 Flow 导出的视频保存到：
#    QiaobaDockCat/assets/flow_raw/walk.mp4
#    QiaobaDockCat/assets/flow_raw/idle.mp4

# 2) 本地构建精灵帧（macOS 原生 Vision matting 抠像）
python3 scripts/build_sprites_from_flow.py

# 3) 双背景 GIF 质检
python3 scripts/audit_sprites.py

# 4) 打开质检 GIF 目检：
#    assets/flow_sprites/_audit/   ← 深底 + 浅底双背景 GIF
```

**验收通过标准（全部满足才进入 Section 3）：**
- 双背景下白毛边缘无中灰残留、无绿色/青色溢色；
- 行走方向朝右且四拍步态自然，躯干无僵直；
- 额头斑块方向在所有帧中一致、无镜像；
- 无相机漂移、无阴影、无出画裁切；
- 循环点无跳变（Start = End 生效）。

---

## Section 3 · Step 2 剩余核心动作（首批验收通过后批量生成）

> **废弃声明 / Deprecation Notice：** 填充动作 `happy_bop` 与变形动作 `pounce_crouch` 已 **retired / deprecated（正式废弃）**，不再生成、不再纳入桌宠动画集。核心动作集共 7 支：`walk` `idle` `rest_loaf` `curled_sleep` `stretch` `yawn` `held`。

### 3.3 `rest_loaf.mp4` — 揣手面包蹲（Start Frame = End Frame）

**① Start/End 共享关键帧图像提示词（1:1）：**

```
delicate fine warm-taupe pencil and watercolor illustration, soft natural feathery fur silhouette, subtle warm cream shading, delicate translucent white whiskers, NO thick black/brown outline, NO warm espresso outlines, NO sticker border, NO cel-shading, NO heavy dark lineart.

A pure creamy-white domestic shorthair cat in a cozy tucked-paw loaf posture: all four paws tucked completely underneath the rounded compact body, back forming a smooth gentle dome, head upright and serene with softly half-lidded pale sage-green almond eyes, fluffy ringed ginger-orange & dark-charcoal tail with a solid charcoal-black tip wrapped snugly around the right side of the loaf. Soft pink inner ears, tiny black triangle nose, translucent white whiskers.

Markings orientation (viewer perspective explicitly labeled): warm ginger-orange tabby patch on the viewer's LEFT forehead (cat's anatomical right temple); dark charcoal-black oval patch on the viewer's RIGHT forehead (cat's anatomical left temple).

Full loaf body plus the FULL wrapped tail inside the frame with at least 15% clear margin on all four sides. Pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor, zero ground contact shadow, zero vignette, zero gradient, strictly locked static camera, no camera pan, no zoom, no dolly.
```

**② Veo 运动提示词（Start Frame = End Frame）：**

```
A peaceful resting loaf cat: slow gentle rhythmic breathing rise and fall of the rounded body, an occasional delicate micro-twitch of one ear, and a soft slow gentle curl-and-release of the tail tip. The loaf posture stays perfectly settled; motion is minimal, calm and loop-friendly.

STRICTLY locked static camera, no pan, no zoom, no dolly. Zero shadows, zero floor. Watercolor-pencil fur texture preserved; markings, colors and pose constant.

FORBIDDEN: standing up or shifting posture; camera movement; any shadow; mirroring the forehead patches; thick dark outlines appearing.
```

**中文意图说明：** 揣手面包蹲 + 缓慢平和呼吸起伏 + 偶尔耳朵微颤 + 尾尖轻缓卷曲回弹；姿态保持不动、循环友好。

### 3.4 `curled_sleep.mp4` — 蜷缩熟睡球（Start Frame = End Frame）

**① Start/End 共享关键帧图像提示词（1:1）：**

```
delicate fine warm-taupe pencil and watercolor illustration, soft natural feathery fur silhouette, subtle warm cream shading, delicate translucent white whiskers, NO thick black/brown outline, NO warm espresso outlines, NO sticker border, NO cel-shading, NO heavy dark lineart.

A pure creamy-white domestic shorthair cat curled tightly into a serene sleeping ball, nose tucked toward the chest, eyes fully closed in deep peaceful sleep, forepaws tucked in, fluffy ringed ginger-orange & dark-charcoal tail with a solid charcoal-black tip draped over the front paws and wrapped snugly around the curled body. Matching the calm serenity of a classic curled-sleep pose. Soft pink inner ears relaxed, tiny black triangle nose, translucent white whiskers resting still.

Markings orientation (viewer perspective explicitly labeled): warm ginger-orange tabby patch on the viewer's LEFT forehead (cat's anatomical right temple); dark charcoal-black oval patch on the viewer's RIGHT forehead (cat's anatomical left temple).

The full curled ball plus the FULL draped tail inside the frame with at least 15% clear margin on all four sides. Pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor, zero ground contact shadow, zero vignette, zero gradient, strictly locked static camera, no camera pan, no zoom, no dolly.
```

**② Veo 运动提示词（Start Frame = End Frame）：**

```
A deeply sleeping curled cat: slow deep rhythmic breathing with gentle chest and flank undulation, an occasional tiny delicate ear twitch, and a subtle soft tuck adjustment of the tail tip pulling slightly closer then relaxing. The curled ball stays perfectly still and settled; motion is extremely subtle, tranquil and seamlessly loopable.

STRICTLY locked static camera, no pan, no zoom, no dolly. Zero shadows, zero floor. Watercolor-pencil fur texture preserved; markings, colors and sleeping pose constant.

FORBIDDEN: waking up, stretching, or repositioning; camera movement; any shadow; mirroring the forehead patches; thick dark outlines appearing.
```

**中文意图说明：** 紧蜷熟睡球 + 深缓呼吸的胸腹波动 + 偶尔耳朵轻颤 + 尾尖细微收拢回松；蜷姿完全不动、极致细微、无缝循环。

### 3.5 `stretch.mp4` — 一次性全身伸展弧（单段 Start → End）

> 一次性动作（One-shot），**不使用** Start = End。可选做法 A：单独生成 Peak 参考帧作为中段参考；做法 B（推荐）：仅一条 Start → End 运动提示词覆盖完整弧线。

**① Start Frame 图像提示词（1:1）：**

```
delicate fine warm-taupe pencil and watercolor illustration, soft natural feathery fur silhouette, subtle warm cream shading, delicate translucent white whiskers, NO thick black/brown outline, NO warm espresso outlines, NO sticker border, NO cel-shading, NO heavy dark lineart.

A pure creamy-white domestic shorthair cat in a relaxed natural three-quarter standing-to-sitting posture, facing toward the right-front, weight even, head level and calm, fluffy ringed ginger-orange & dark-charcoal tail with a solid charcoal-black tip resting relaxed behind the body. Soft pink inner ears, tiny black triangle nose, pale sage-green almond eyes, translucent white whiskers.

Markings orientation (viewer perspective explicitly labeled): warm ginger-orange tabby patch on the viewer's LEFT forehead (cat's anatomical right temple); dark charcoal-black oval patch on the viewer's RIGHT forehead (cat's anatomical left temple).

Full body plus the FULL tail inside the frame with at least 15% clear margin on all four sides. Pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor, zero ground contact shadow, zero vignette, zero gradient, strictly locked static camera, no camera pan, no zoom, no dolly.
```

**② 可选 Peak 参考帧（做法 A，1:1）：**

```
[同上一段风格锁语句全文] A pure creamy-white domestic shorthair cat captured at the PEAK of a full-body feline stretch, facing toward the right-front: front paws slid far forward pressing the chest and chin low toward the ground, spine elongated, rump raised HIGH in a deep arch, fluffy ringed ginger-orange & dark-charcoal tail with a solid charcoal-black tip raised and curved upward. Markings orientation (viewer perspective explicitly labeled): warm ginger-orange tabby patch on the viewer's LEFT forehead (cat's anatomical right temple); dark charcoal-black oval patch on the viewer's RIGHT forehead (cat's anatomical left temple). Full stretched body plus the FULL raised tail inside the frame with at least 15% clear margin on all four sides. Pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor, zero ground contact shadow, zero vignette, zero gradient, strictly locked static camera, no camera pan, no zoom, no dolly.
```

**③ Veo 运动提示词（Start → End；做法 B 不带 Peak，做法 A 带 Peak 参考帧）：**

```
One smooth continuous full-body feline stretch, played once from start to finish: the cat slides its front paws slowly forward, pressing the chest and chin lower and lower toward the ground, spine elongating, rump rising HIGH into a deep elegant arch while the fluffy ringed tail lifts and curves upward to its peak — then the cat smoothly and comfortably releases, drawing the paws back and settling into a relaxed neutral sitting posture. The motion is fluid, supple and graceful, exactly one full arc with a clear beginning, peak and end.

STRICTLY locked static camera, no pan, no zoom, no dolly. Zero shadows, zero floor. The cat stays centered and never drifts off-frame. Watercolor-pencil fur texture preserved; markings and colors constant throughout the entire stretch.

FORBIDDEN: jerky or segmented motion; looping back to the start; camera movement; any shadow; mirroring the forehead patches; thick dark outlines appearing.
```

**中文意图说明：** 单段完整弧线——前爪前滑、胸压低 → 弓背举臀、尾巴上翘至峰值 → 平滑舒适回到中性坐姿；一次起承转合、不循环。

### 3.6 `yawn.mp4` — 一次性打哈欠弧（单段 Start → End）

**① Start Frame 图像提示词（1:1，比例与 `idle` 一致）：**

```
delicate fine warm-taupe pencil and watercolor illustration, soft natural feathery fur silhouette, subtle warm cream shading, delicate translucent white whiskers, NO thick black/brown outline, NO warm espresso outlines, NO sticker border, NO cel-shading, NO heavy dark lineart.

A pure creamy-white domestic shorthair cat in a natural relaxed three-quarter sitting pose facing toward the right-front, matching the calm proportions of a gentle idle sit: front paws neatly tucked together, fluffy ringed ginger-orange & dark-charcoal tail with a solid charcoal-black tip curled gracefully beside the hip. Soft pink inner ears, tiny black triangle nose, gentle pale sage-green almond eyes, translucent white whiskers.

Markings orientation (viewer perspective explicitly labeled): warm ginger-orange tabby patch on the viewer's LEFT forehead (cat's anatomical right temple); dark charcoal-black oval patch on the viewer's RIGHT forehead (cat's anatomical left temple).

Full body plus the FULL curled tail inside the frame with at least 15% clear margin on all four sides. Pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor, zero ground contact shadow, zero vignette, zero gradient, strictly locked static camera, no camera pan, no zoom, no dolly.
```

**② Veo 运动提示词（Start → End）：**

```
One natural relaxed yawn, played once from start to finish: the cat tilts its head gently upward, opens the mouth into a wide soft relaxed yawn revealing a soft pink tongue while the eyes close contentedly — then the jaw closes smoothly, followed by one quick delicate pink-tongue lick across the tiny black nose — and the cat returns to a calm neutral sitting expression with soft sage-green eyes half-open. Exactly one complete arc: yawn, lick, settle.

STRICTLY locked static camera, no pan, no zoom, no dolly. Zero shadows, zero floor. The body stays seated and settled. Watercolor-pencil fur texture preserved; markings and colors constant throughout.

FORBIDDEN: repeating the yawn in a loop; exaggerated cartoonish mouth distortion; camera movement; any shadow; mirroring the forehead patches; thick dark outlines appearing.
```

**中文意图说明：** 单段完整打哈欠——仰头 → 张口露粉色舌头、闭眼 → 平滑闭口 + 快速粉色舌头舔鼻 → 回归平静半睁眼坐姿；不循环、不卡通化变形。

### 3.7 `held.mp4` — 悬空被抱蹬腿（Start Frame = End Frame）

**① Start/End 共享关键帧图像提示词（1:1）：**

```
delicate fine warm-taupe pencil and watercolor illustration, soft natural feathery fur silhouette, subtle warm cream shading, delicate translucent white whiskers, NO thick black/brown outline, NO warm espresso outlines, NO sticker border, NO cel-shading, NO heavy dark lineart.

A pure creamy-white domestic shorthair cat suspended naturally in mid-air, NO human hands, NO fingers, NO arms anywhere in frame: the body is softly elongated and relaxed in a plush vertical pose, as if gently supported from underneath the chest, front paws hanging loose and relaxed, hind legs drawn slightly up, fluffy ringed ginger-orange & dark-charcoal tail with a solid charcoal-black tip dangling downward in a soft relaxed curve. Soft pink inner ears, tiny black triangle nose, calm pale sage-green almond eyes gazing forward, translucent white whiskers.

Markings orientation (viewer perspective explicitly labeled): warm ginger-orange tabby patch on the viewer's LEFT forehead (cat's anatomical right temple); dark charcoal-black oval patch on the viewer's RIGHT forehead (cat's anatomical left temple).

The full suspended body plus the FULL dangling tail inside the frame with at least 15% clear margin on all four sides, comfortable headroom above the ears. Pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor, zero ground contact shadow, zero vignette, zero gradient, strictly locked static camera, no camera pan, no zoom, no dolly.
```

**② Veo 运动提示词（Start Frame = End Frame）：**

```
A relaxed cat held gently in mid-air: the plush vertical body sways almost imperceptibly as if cradled, the hind paws paddle and kick softly in a slow gentle alternating rhythm, the front paws dangle relaxed with tiny occasional flexes, and the fluffy ringed tail sways slowly left and right in a soft pendulum motion. The cat remains in the same suspended position throughout; motion is calm, plush and seamlessly loopable.

STRICTLY locked static camera, no pan, no zoom, no dolly. Zero shadows, zero floor. NO human hands, NO fingers, NO arms ever enter the frame. Watercolor-pencil fur texture preserved; markings and colors constant.

FORBIDDEN: any human body parts; the cat falling, jumping, or drifting off-frame; camera movement; any shadow; mirroring the forehead patches; thick dark outlines appearing.
```

**中文意图说明：** 无任何人手/手指/手臂入镜；猫如被托胸般自然悬垂于空中，柔软后爪缓慢交替蹬动、前爪松弛下垂、尾巴左右轻摆；位置不变、循环友好。

### 3.8 Step 2 本地验收命令

```bash
# 1) 保存全部剩余视频到：
#    QiaobaDockCat/assets/flow_raw/rest_loaf.mp4
#    QiaobaDockCat/assets/flow_raw/curled_sleep.mp4
#    QiaobaDockCat/assets/flow_raw/stretch.mp4
#    QiaobaDockCat/assets/flow_raw/yawn.mp4
#    QiaobaDockCat/assets/flow_raw/held.mp4

# 2) 构建 + 质检
python3 scripts/build_sprites_from_flow.py
python3 scripts/audit_sprites.py

# 3) 目检 assets/flow_sprites/_audit/ 双背景 GIF
```

---

## Section 4 · Flow 实操参数与防翻车质检清单

### 4.1 Flow 参数设置表（所有片段统一）

| 参数 / Parameter | 设定值 / Setting |
|---|---|
| 关键帧生成模型 / Keyframe model | Nano Banana (Imagen)，引用 Section 1.4 的 Ingredients |
| 视频生成模式 / Video mode | **Veo `Frames to Video`**（Ingredients-to-Video 仅辅助校准） |
| 画幅 / Aspect ratio | **16:9**（Veo 原生宽屏，与已归档 `seeds/*.jpg` 一致）或 **1:1** 均可；同一批次保持统一，本地脚本自动归一化为 `640×640` 透明方图 |
| 循环规则 / Loop rule | 循环片段（walk / idle / rest_loaf / curled_sleep / held）：**同一张图同时上传为 Start Frame 和 End Frame**；一次性片段（stretch / yawn）：Start → End 不同帧 |
| 构图余量 / Framing margin | 四边各 **≥15%** 留白，耳朵、爪子、尾巴尖永不触碰画布边缘 |
| 角色尺度 / Character scale | 所有片段使用**相同焦距感与相同猫体占比**，以 Section 1.5 的 Turnaround Ingredient 为比例锚 |
| 背景 / Background | 每条提示词必须含完整 `#808080` 背景锁语句 |
| 风格 / Style | 每条提示词必须含完整风格锁语句与额头斑块方向锁语句 |
| 分辨率 / Resolution | 优先最高可用档；关键帧先于低清试错，满意后再高清重跑 |
| 导出 / Export | 原分辨率 MP4 → 直接存入 `assets/flow_raw/`，文件名严格小写下划线 |

### 4.2 翻车排查表（Negative / Anti-Drift Troubleshooting）

| 症状 / Symptom | 根因 / Cause | 修复方案 / Fix |
|---|---|---|
| 出现地面或接触阴影（floor / contact shadow） | 背景锁语句缺失或被运动提示词覆盖 | 在**图像关键帧 + 运动提示词两侧**同时补全 `zero shadows, zero floor, zero ground contact shadow`；运动提示词 FORBIDDEN 段加 `any shadow or ground plane` |
| 出现粗黑/咖啡描边（thick / espresso outline） | 模型默认插画描边倾向 | 复查风格锁语句完整逐字存在；尾段追加 `keep edges soft and painterly, no dark contour line` |
| 相机漂移 / 推拉升移（camera drift / pan / zoom / dolly） | Veo 默认镜头运动 | 运动提示词首行即写 `STRICTLY locked static camera, no pan, no zoom, no dolly`；FORBIDDEN 段加 `camera movement of any kind` |
| 额头斑块镜像 / 左右互换 | 仅写 "left/right" 导致视角歧义 | 始终用"观众视角 + 解剖学侧"双标注写法（见 Section 1.2）；关键帧 FORBIDDEN 段加 `mirroring or swapping the forehead patches` |
| 3/4 视角与侧面视角花纹不一致 | 不同镜头间模型自由发挥 | 两个视角的关键帧提示词使用**逐字相同**的斑块锁语句；必要时以 1.5 Turnaround Ingredient 作为 Image Reference 重新生成 |
| 白毛/胡须抠像带灰边 | 背景非纯平 `#808080` 或出现渐变/暗角 | 关键帧加 `zero vignette, zero gradient`；确认源图确为纯 `#808080`；重跑 matting |
| 绿/青色溢色 | 误用了蓝/绿幕背景提示词 | 严禁 blue/green screen 字样，统一 `#808080` 中灰（理由见 Section 1.3） |
| 尾巴/耳朵出画被裁 | 余量不足或运动幅度超框 | 关键帧构图加 `at least 15% clear margin on all four sides`；运动提示词加 `stays centered in frame, never drifts off-frame` |
| 行走像"腿动躯干僵" | 运动提示词只描述了腿部 | 运动提示词必须含 `alternating shoulder-blade rise and fall, gentle supple spine undulation`；FORBIDDEN 段加 `stiff rigid torso with only the legs moving` |
| 循环点跳变 | Start 与 End 用了不同图 | 循环片段严格遵守 Start Frame = End Frame（同一张图上传两次） |
| 花纹/瞳色/尾尖在多帧间漂移 | 模型时序一致性不足 | 缩短单段时长；优先用 Ingredients（Character/Style Reference）；抽检中段帧，必要时降低运动幅度描述 |
| `held` 出现人手 | 语义暗示"被抱"触发人体补全 | 图像关键帧与运动提示词**两侧**都写 `NO human hands, NO fingers, NO arms anywhere in frame`；FORBIDDEN 段加 `any human body parts` |

### 4.3 最终交付检查单（Definition of Done）

- [ ] 7 支核心片段全部生成：`walk` `idle` `rest_loaf` `curled_sleep` `stretch` `yawn` `held`
- [ ] `happy_bop` / `pounce_crouch` 已废弃，未出现在产物中
- [ ] 每支片段首尾帧比例、头身比、尺度一致（以 Turnaround Ingredient 为锚）
- [ ] 所有循环片段 Start = End，无缝循环无跳变
- [ ] 所有片段纯 `#808080` 背景、零阴影、零相机运动
- [ ] 所有片段额头斑块方向锁正确（含观众视角 + 解剖学侧双标注核对）
- [ ] 行走朝右，与 `walk_01.png` 方向一致
- [ ] `python3 scripts/build_sprites_from_flow.py` 无报错
- [ ] `python3 scripts/audit_sprites.py` 通过，`assets/flow_sprites/_audit/` 双背景 GIF 全部目检合格