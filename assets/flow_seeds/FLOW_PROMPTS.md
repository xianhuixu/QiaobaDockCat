# 乔巴桌宠 · Google Flow (Frames to Video) 完整提示词手册

所有定妆图均位于本目录 `assets/flow_seeds/`，在 Google Flow 中选择 **Frames to Video** 模式，按以下首尾帧组合与 Prompt 导出 MP4，并保存到 `assets/flow_raw/` 目录。

---

## 1. `walk.mp4`（漫步循环）
- **Start Frame**: `walk_seed.jpg`
- **End Frame**: `walk_seed.jpg`
```text
Delicate 2D hand-drawn colored-pencil and soft watercolor animation matching the exact input illustration style, thin warm-taupe fur edges, no thick dark outline. Strictly locked static camera, zero camera movement, pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor. The white cat walks smoothly in place in a natural, graceful four-beat feline walking cycle toward the right: supple spine gently undulating, shoulders rising and dropping naturally with each step, head bobbing softly in rhythm, and its fluffy orange-and-black-ringed tail swaying smoothly for balance. Seamless continuous loop.
```

## 2. `idle.mp4`（端坐呼吸循环）
- **Start Frame**: `idle_seed.jpg`
- **End Frame**: `idle_seed.jpg`
```text
Delicate 2D hand-drawn colored-pencil and soft watercolor animation matching the exact input illustration style, thin warm-taupe fur edges, no thick dark outline. Strictly locked static camera, zero camera movement, pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor. The sitting white cat breathes gently with a soft chest rise and fall, blinks its pale sage-green eyes slowly and naturally once, twitches one ear lightly, and smoothly swishes the tip of its curled striped tail in a relaxed curve. Seamless continuous loop.
```

## 3. `stretch.mp4`（伸懒腰单次动作）
- **Start Frame**: `walk_seed.jpg`（或留空 End Frame 只用 `stretch_peak.jpg` 做柔缓伸展）
- **End Frame**: `stretch_peak.jpg`
*(若想一次生成完整伸展+回位，也可 Start = `walk_seed.jpg`, End = `walk_seed.jpg`，并在 Prompt 中描述深伸懒腰后站直)*
```text
Delicate 2D hand-drawn colored-pencil and soft watercolor animation matching the exact input illustration style, thin warm-taupe fur edges, no thick dark outline. Strictly locked static camera, zero camera movement, pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor. The white cat smoothly leans forward into a deep, elastic, blissful feline bow stretch: front paws sliding forward, chest lowering smoothly, spine arching gracefully concave, hind legs tall, fluffy striped tail curving high upward, eyes closing softly in comfort. Smooth natural motion.
```

## 4. `yawn.mp4`（打哈欠单次动作）
- **Start Frame**: `idle_seed.jpg`
- **End Frame**: `idle_seed.jpg`（把 `yawn_peak.jpg` 作为参考 Ingredient，或分段 `idle_seed -> yawn_peak`）
```text
Delicate 2D hand-drawn colored-pencil and soft watercolor animation matching the exact input illustration style, thin warm-taupe fur edges, no thick dark outline. Strictly locked static camera, zero camera movement, pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor. The sitting white cat tilts its head slightly back, closes its eyes into happy curved arcs, opens its mouth wide in a big adorable feline yawn showing its curled pink tongue, then gently closes its mouth, blinks softly, and settles back into a calm sitting pose while its tail tip lightly curls.
```

## 5. `rest_loaf.mp4`（农民揣安睡循环）
- **Start Frame**: `rest_loaf.jpg`
- **End Frame**: `rest_loaf.jpg`
```text
Delicate 2D hand-drawn colored-pencil and soft watercolor animation matching the exact input illustration style, thin warm-taupe fur edges, no thick dark outline. Strictly locked static camera, zero camera movement, pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor. The cozy loafing white cat sleeps peacefully with slow, gentle chest and back breathing rises and falls, eyes serenely closed, one ear giving a tiny relaxed twitch, and the black tip of its tucked striped tail gently breathing in place. Seamless continuous loop.
```

## 6. `held.mp4`（被拎起悬空循环）
- **Start Frame**: `held_seed.jpg`
- **End Frame**: `held_seed.jpg`
```text
Delicate 2D hand-drawn colored-pencil and soft watercolor animation matching the exact input illustration style, thin warm-taupe fur edges, no thick dark outline. Strictly locked static camera, zero camera movement, pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor, no hands visible. The suspended white cat gently dangles in mid-air with soft limp weight, its hind paws paddling lightly and alternating softly, front paws swaying subtly, eyes blinking with mild curiosity, and its hanging striped tail swinging smoothly like a soft pendulum. Seamless continuous loop.
```

## 7. `groom_paw.mp4`（舔爪洗脸循环）
- **Start Frame**: `groom_paw.jpg`
- **End Frame**: `groom_paw.jpg`
```text
Delicate 2D hand-drawn colored-pencil and soft watercolor animation matching the exact input illustration style, thin warm-taupe fur edges, no thick dark outline. Strictly locked static camera, zero camera movement, pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor. The sitting white cat keeps its eyes blissfully closed and gently licks its raised front paw in two smooth, rhythmic feline grooming motions, lowering and raising the paw softly against its pink tongue while its curled striped tail tip rests gently. Seamless continuous loop.
```

## 8. `pounce_crouch.mp4`（伏击蓄力循环）
- **Start Frame**: `pounce_crouch.jpg`
- **End Frame**: `pounce_crouch.jpg`
```text
Delicate 2D hand-drawn colored-pencil and soft watercolor animation matching the exact input illustration style, thin warm-taupe fur edges, no thick dark outline. Strictly locked static camera, zero camera movement, pure flat uniform neutral mid-grey #808080 studio background, zero shadows, zero floor. The crouched white cat stays poised low in an alert playful hunter stance facing right, ears perked forward, wide sage-green eyes intently focused ahead, giving a subtle tiny playful rear-end wiggle as it shifts weight on its coiled hind paws while the tip of its low striped tail flicks crisply side to side. Seamless continuous loop.
```
