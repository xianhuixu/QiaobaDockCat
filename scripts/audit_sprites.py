#!/usr/bin/env python3
"""QiaobaDockCat Sprite Pack QA & Dual-Background Visual Audit Tool.

Generates side-by-side Dark (#1E1E1E) + Light (#F5F5F5) animated preview GIFs,
a static multi-action contact sheet PNG, and a structured quantitative QA report
verifying all acceptance criteria:
  - Frame count & target FPS (walk >= 12 frames @ 12 fps)
  - Canvas consistency (identical WxH RGBA across all frames)
  - Grounded foot/paw baseline botY jitter <= 2.0 px
  - Cross-action cat scale/proportion consistency error <= 8.0%
  - Edge neutral-grey / chroma-key spill ratio < 0.5%
  - Loop seam continuity (for looping actions)

Dependencies: Python 3 stdlib + numpy + Pillow (PIL).
"""

from __future__ import annotations

import argparse
import json
import math
import re
import sys
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

import numpy as np
from PIL import Image, ImageDraw, ImageFont

# ---------------------------------------------------------------------------
# Action Defaults & Canonical Geometry Factors
# ---------------------------------------------------------------------------

DEFAULT_FPS: Dict[str, float] = {
    "walk": 12.0,
    "idle": 8.0,
    "rest_loaf": 7.0,
    "curled_sleep": 7.5,
    "belly_lounge": 7.5,
    "stretch": 10.0,
    "yawn": 10.0,
    "held": 9.0,
    "groom_paw": 9.0,
    "pounce_crouch": 10.0,
    "play_bat": 10.0,
    "hunt_stalk": 10.0,
    "thinking": 7.5,
    "tail_swish": 9.0,
    "nose_lick": 9.0,
}

LOOPING_ACTIONS = {
    "walk", "idle", "rest_loaf", "curled_sleep", "belly_lounge",
    "held", "groom_paw", "pounce_crouch", "play_bat", "hunt_stalk",
    "thinking", "tail_swish", "nose_lick",
}
NON_GROUNDED_ACTIONS = {"held"}

# Expected opaque silhouette area ratio relative to walk (=1.00) when cat is drawn
# at identical real-world anatomical scale.
POSE_AREA_FACTORS: Dict[str, float] = {
    "walk": 1.00,
    "idle": 0.96,
    "rest_loaf": 0.92,
    "curled_sleep": 0.78,
    "belly_lounge": 0.94,
    "stretch": 1.06,
    "yawn": 0.98,
    "held": 0.70,
    "groom_paw": 0.94,
    "pounce_crouch": 0.92,
    "play_bat": 0.94,
    "hunt_stalk": 0.95,
    "thinking": 0.98,
    "tail_swish": 0.96,
    "nose_lick": 0.96,
}

# Acceptance thresholds
MAX_BOT_Y_JITTER_PX = 2.0
MAX_EDGE_SPILL_PCT = 0.50
MAX_SCALE_ERROR_PCT = 8.0
WARN_SEAM_RATIO = 2.5

DARK_BG_RGB = (0x1E, 0x1E, 0x1E)
LIGHT_BG_RGB = (0xF5, 0xF5, 0xF5)
HEADER_BG_RGB = (0x14, 0x14, 0x16)


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def natural_sort_key(path: Path) -> List[Any]:
    return [
        int(tok) if tok.isdigit() else tok.lower()
        for tok in re.split(r"(\d+)", path.name)
    ]


def parse_hex_rgb(hex_str: str) -> Tuple[int, int, int]:
    cleaned = hex_str.strip().lstrip("#")
    if len(cleaned) != 6:
        raise ValueError(f"Expected 6-digit hex color, got: {hex_str!r}")
    return (int(cleaned[0:2], 16), int(cleaned[2:4], 16), int(cleaned[4:6], 16))


def load_font(size: int) -> ImageFont.ImageFont:
    candidates = [
        "/System/Library/Fonts/Supplemental/Menlo.ttc",
        "/System/Library/Fonts/Menlo.ttc",
        "/System/Library/Fonts/SFNSMono.ttf",
        "/System/Library/Fonts/Helvetica.ttc",
    ]
    for path in candidates:
        if Path(path).exists():
            try:
                return ImageFont.truetype(path, size=size)
            except Exception:
                continue
    return ImageFont.load_default()


def discover_action_dirs(sprites_dir: Path, requested_actions: Optional[Sequence[str]]) -> Dict[str, Path]:
    anim_root = sprites_dir / "animations"
    search_root = anim_root if anim_root.is_dir() else sprites_dir

    found: Dict[str, Path] = {}
    if not search_root.is_dir():
        return found

    for child in sorted(search_root.iterdir(), key=lambda p: p.name):
        if not child.is_dir() or child.name.startswith("_") or child.name.startswith("."):
            continue
        pngs = [p for p in child.iterdir() if p.is_file() and p.suffix.lower() == ".png"]
        if pngs:
            found[child.name] = child

    if requested_actions:
        ordered: Dict[str, Path] = {}
        for act in requested_actions:
            if act in found:
                ordered[act] = found[act]
        return ordered

    # Canonical order first, then any extra actions alphabetically
    canonical = [
        "walk", "idle", "thinking", "rest_loaf", "curled_sleep", "belly_lounge",
        "stretch", "yawn", "held", "groom_paw", "pounce_crouch",
        "play_bat", "hunt_stalk", "tail_swish", "nose_lick",
    ]
    ordered = {}
    for act in canonical:
        if act in found:
            ordered[act] = found[act]
    for act in sorted(found.keys()):
        if act not in ordered:
            ordered[act] = found[act]
    return ordered


def load_metadata(sprites_dir: Path) -> Tuple[Dict[str, Any], Dict[str, float]]:
    """Read build_report.json and/or manifest*.json for FPS & scale metadata."""
    build_meta: Dict[str, Any] = {}
    fps_map: Dict[str, float] = dict(DEFAULT_FPS)

    for manifest_name in ("manifest_preview.json", "manifest.json"):
        mp = sprites_dir / manifest_name
        if mp.is_file():
            try:
                data = json.loads(mp.read_text(encoding="utf-8"))
                anims = data.get("animations", {})
                if isinstance(anims, dict):
                    for k, v in anims.items():
                        if isinstance(v, dict) and isinstance(v.get("fps"), (int, float)):
                            fps_map[k] = float(v["fps"])
            except Exception:
                pass

    br = sprites_dir / "build_report.json"
    if br.is_file():
        try:
            data = json.loads(br.read_text(encoding="utf-8"))
            actions_block = data.get("actions", data)
            if isinstance(actions_block, dict):
                for k, v in actions_block.items():
                    if isinstance(v, dict):
                        build_meta[k] = v
                        if isinstance(v.get("fps"), (int, float)):
                            fps_map[k] = float(v["fps"])
        except Exception:
            pass

    return build_meta, fps_map


# ---------------------------------------------------------------------------
# Per-Frame Quantitative Analysis
# ---------------------------------------------------------------------------

@dataclass
class FrameStats:
    filename: str
    width: int
    height: int
    mode: str
    opaque_pixels: int
    fg_pixels: int
    bot_y_995: Optional[float]
    bot_y_max: Optional[float]
    centroid_x: Optional[float]
    bbox_w: int
    bbox_h: int
    boundary_pixels: int
    spilled_pixels: int
    grey_spill_pixels: int
    chroma_spill_pixels: int
    edge_spill_pct: float
    boundary_spill_pct: float


@dataclass
class ActionAuditResult:
    action: str
    frame_count: int
    fps: float
    looping: bool
    grounded: bool
    canvas_size: Tuple[int, int]
    canvas_consistent: bool
    canvas_mismatches: int
    bot_y_jitter_px: Optional[float]
    bot_y_max_dev_px: Optional[float]
    target_baseline_y: float
    edge_spill_pct_mean: float
    edge_spill_pct_max: float
    boundary_spill_pct_mean: float
    equiv_scale: float
    scale_error_pct: float
    seam_ratio: Optional[float]
    status: str
    issues: List[str] = field(default_factory=list)
    warnings: List[str] = field(default_factory=list)
    gif_path: Optional[str] = None
    frames: List[FrameStats] = field(default_factory=list)


def compute_boundary_mask(alpha: np.ndarray) -> Tuple[np.ndarray, np.ndarray]:
    """Return (semi_transparent_mask, boundary_band_mask) purely with NumPy."""
    semi = (alpha >= 15) & (alpha <= 240)
    bg_like = alpha < 15

    # 4-connected dilation of bg_like to find 1px inner border adjacent to transparent
    adj_bg = np.zeros_like(bg_like, dtype=bool)
    adj_bg[1:, :] |= bg_like[:-1, :]
    adj_bg[:-1, :] |= bg_like[1:, :]
    adj_bg[:, 1:] |= bg_like[:, :-1]
    adj_bg[:, :-1] |= bg_like[:, 1:]

    inner_border = (alpha > 240) & adj_bg
    boundary_band = semi | inner_border
    return semi, boundary_band


def analyze_frame(path: Path, bg_rgb: Tuple[int, int, int]) -> Tuple[Image.Image, np.ndarray, FrameStats]:
    with Image.open(path) as im:
        orig_mode = im.mode
        rgba_im = im.convert("RGBA")
        rgba_im.load()
    arr = np.asarray(rgba_im, dtype=np.uint8)
    h, w = arr.shape[:2]

    rgb = arr[:, :, :3].astype(np.int16)
    alpha = arr[:, :, 3]

    fg_mask = alpha >= 15
    solid_mask = alpha >= 180
    fg_pixels = int(fg_mask.sum())
    opaque_pixels = int(solid_mask.sum())

    if opaque_pixels > 0:
        ys, xs = np.nonzero(solid_mask)
        bot_y_995 = float(np.percentile(ys, 99.5))
        bot_y_max = float(ys.max())
        weights = alpha[ys, xs].astype(np.float64)
        centroid_x = float(np.average(xs, weights=weights))
        bbox_w = int(xs.max() - xs.min() + 1)
        bbox_h = int(ys.max() - ys.min() + 1)
    else:
        bot_y_995 = None
        bot_y_max = None
        centroid_x = None
        bbox_w = 0
        bbox_h = 0

    semi_mask, boundary_mask = compute_boundary_mask(alpha)
    boundary_pixels = int(boundary_mask.sum())

    if boundary_pixels > 0:
        r = rgb[:, :, 0]
        g = rgb[:, :, 1]
        b = rgb[:, :, 2]

        bg_r, bg_g, bg_b = bg_rgb
        dist_bg = np.sqrt(
            (r - bg_r).astype(np.float32) ** 2
            + (g - bg_g).astype(np.float32) ** 2
            + (b - bg_b).astype(np.float32) ** 2
        )
        sat = np.maximum(np.maximum(r, g), b) - np.minimum(np.minimum(r, g), b)

        # 1. Neutral mid-grey spill on semi-transparent fringe
        grey_spill = semi_mask & (alpha < 180) & (dist_bg < 26.0) & (sat < 14)

        # 2. Cyan/blue or green chroma-key spill on boundary band
        chroma_spill = boundary_mask & (((b - r) > 22) | ((g - np.maximum(r, b)) > 22))

        spilled = grey_spill | chroma_spill
        grey_spill_count = int(grey_spill.sum())
        chroma_spill_count = int(chroma_spill.sum())
        spilled_count = int(spilled.sum())
    else:
        grey_spill_count = 0
        chroma_spill_count = 0
        spilled_count = 0

    edge_spill_pct = (spilled_count / max(fg_pixels, 1)) * 100.0
    boundary_spill_pct = (spilled_count / max(boundary_pixels, 1)) * 100.0

    stats = FrameStats(
        filename=path.name,
        width=w,
        height=h,
        mode=orig_mode,
        opaque_pixels=opaque_pixels,
        fg_pixels=fg_pixels,
        bot_y_995=bot_y_995,
        bot_y_max=bot_y_max,
        centroid_x=centroid_x,
        bbox_w=bbox_w,
        bbox_h=bbox_h,
        boundary_pixels=boundary_pixels,
        spilled_pixels=spilled_count,
        grey_spill_pixels=grey_spill_count,
        chroma_spill_pixels=chroma_spill_count,
        edge_spill_pct=edge_spill_pct,
        boundary_spill_pct=boundary_spill_pct,
    )
    return rgba_im, arr, stats


def compute_loop_seam_ratio(arrays: Sequence[np.ndarray]) -> Optional[float]:
    if len(arrays) < 3:
        return None
    shapes = {arr.shape[:2] for arr in arrays}
    if len(shapes) != 1:
        return None
    # Downsample to ~160x160 premultiplied RGBA floats for fast perceptual diff
    smalls: List[np.ndarray] = []
    for arr in arrays:
        h, w = arr.shape[:2]
        step = max(1, min(h, w) // 160)
        sub = arr[::step, ::step, :].astype(np.float32) / 255.0
        premul = np.empty_like(sub)
        premul[:, :, :3] = sub[:, :, :3] * sub[:, :, 3:4]
        premul[:, :, 3] = sub[:, :, 3]
        smalls.append(premul)

    def fg_weighted_diff(a: np.ndarray, b: np.ndarray) -> float:
        union = (a[:, :, 3] > 0.05) | (b[:, :, 3] > 0.05)
        if not np.any(union):
            return 0.0
        return float(np.mean(np.abs(a[union] - b[union])))

    adj_diffs: List[float] = []
    for idx in range(len(smalls) - 1):
        adj_diffs.append(fg_weighted_diff(smalls[idx + 1], smalls[idx]))
    seam_diff = fg_weighted_diff(smalls[0], smalls[-1])
    med_adj = float(np.median(adj_diffs)) if adj_diffs else 0.0
    if med_adj < 1e-5:
        return 1.0 if seam_diff < 1e-4 else 99.0
    return seam_diff / med_adj


# ---------------------------------------------------------------------------
# Visual Dual-Background GIF & Contact Sheet Rendering
# ---------------------------------------------------------------------------

def composite_panel(
    rgba_im: Image.Image,
    bg_rgb: Tuple[int, int, int],
    panel_size: int,
    grounded: bool,
    baseline_ratio: float,
    draw_guides: bool,
) -> Image.Image:
    w, h = rgba_im.size
    bg = Image.new("RGBA", (w, h), (*bg_rgb, 255))
    comp = Image.alpha_composite(bg, rgba_im)

    scale = min(panel_size / max(w, 1), panel_size / max(h, 1))
    rw = max(1, int(round(w * scale)))
    rh = max(1, int(round(h * scale)))
    if (rw, rh) != (w, h):
        comp = comp.resize((rw, rh), Image.Resampling.LANCZOS)

    panel = Image.new("RGBA", (panel_size, panel_size), (*bg_rgb, 255))
    ox = (panel_size - rw) // 2
    oy = (panel_size - rh) // 2
    panel.paste(comp, (ox, oy))

    if draw_guides:
        overlay = Image.new("RGBA", (panel_size, panel_size), (0, 0, 0, 0))
        d = ImageDraw.Draw(overlay)
        is_dark = sum(bg_rgb) < 380
        line_rgba = (80, 210, 160, 110) if is_dark else (30, 150, 110, 110)
        tick_rgba = (160, 160, 170, 95) if is_dark else (100, 100, 115, 95)

        cx = panel_size // 2
        d.line([(cx, panel_size - 16), (cx, panel_size - 2)], fill=tick_rgba, width=1)
        if grounded:
            by = oy + int(round(rh * baseline_ratio))
            d.line([(0, by), (panel_size - 1, by)], fill=line_rgba, width=1)
        panel = Image.alpha_composite(panel, overlay)

    return panel.convert("RGB")


def render_dual_bg_gif(
    action: str,
    images: Sequence[Image.Image],
    fps: float,
    grounded: bool,
    baseline_ratio: float,
    draw_guides: bool,
    out_gif: Path,
    panel_size: int = 360,
) -> None:
    header_h = 36
    total_w = panel_size * 2
    total_h = panel_size + header_h
    font = load_font(13)
    src_w, src_h = images[0].size
    total_n = len(images)

    raw_rgb_frames: List[Image.Image] = []
    for idx, im in enumerate(images, start=1):
        canvas = Image.new("RGB", (total_w, total_h), HEADER_BG_RGB)
        left = composite_panel(im, DARK_BG_RGB, panel_size, grounded, baseline_ratio, draw_guides)
        right = composite_panel(im, LIGHT_BG_RGB, panel_size, grounded, baseline_ratio, draw_guides)

        canvas.paste(left, (0, header_h))
        canvas.paste(right, (panel_size, header_h))

        draw = ImageDraw.Draw(canvas)
        # Subtle divider between dark and light panels
        draw.line([(panel_size, header_h), (panel_size, total_h)], fill=(90, 90, 98), width=1)

        title = (
            f"{action} | Frame {idx:02d}/{total_n:02d} | {fps:.1f} fps | "
            f"{src_w}x{src_h} | Dark #1E1E1E vs Light #F5F5F5"
        )
        draw.text((12, 10), title, fill=(242, 244, 248), font=font)
        raw_rgb_frames.append(canvas)

    # Shared palette from frame 0 with no background dithering prevents flat-BG shimmer
    ref_palette = raw_rgb_frames[0].quantize(
        colors=256, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE
    )
    gif_frames: List[Image.Image] = [ref_palette] + [
        fr.quantize(palette=ref_palette, dither=Image.Dither.NONE)
        for fr in raw_rgb_frames[1:]
    ]

    duration_ms = max(20, int(round(1000.0 / max(fps, 1.0))))
    out_gif.parent.mkdir(parents=True, exist_ok=True)
    gif_frames[0].save(
        out_gif,
        save_all=True,
        append_images=gif_frames[1:],
        duration=duration_ms,
        loop=0,
        disposal=2,
        optimize=False,
    )


def render_contact_sheet(
    action_samples: Sequence[Tuple[str, List[Image.Image], bool, str]],
    baseline_ratio: float,
    draw_guides: bool,
    out_png: Path,
    tile_size: int = 220,
) -> None:
    if not action_samples:
        return

    row_header_h = 28
    cols = 6  # 3 keyframes (start/mid/end) x 2 backgrounds (dark/light)
    sheet_w = cols * tile_size
    row_h = row_header_h + tile_size
    sheet_h = len(action_samples) * row_h

    sheet = Image.new("RGB", (sheet_w, sheet_h), HEADER_BG_RGB)
    draw = ImageDraw.Draw(sheet)
    font = load_font(13)

    for row_idx, (action, imgs, grounded, status_label) in enumerate(action_samples):
        y0 = row_idx * row_h
        draw.rectangle([(0, y0), (sheet_w, y0 + row_header_h)], fill=(24, 25, 29))
        draw.text(
            (10, y0 + 6),
            f"{action} [{status_label}] — Start / Mid / End (Dark #1E1E1E | Light #F5F5F5)",
            fill=(238, 240, 245),
            font=font,
        )

        n = len(imgs)
        pick_indices = [0, n // 2, n - 1]
        col = 0
        for fi in pick_indices:
            im = imgs[fi]
            for bg_rgb in (DARK_BG_RGB, LIGHT_BG_RGB):
                tile = composite_panel(im, bg_rgb, tile_size, grounded, baseline_ratio, draw_guides)
                sheet.paste(tile, (col * tile_size, y0 + row_header_h))
                col += 1

    out_png.parent.mkdir(parents=True, exist_ok=True)
    sheet.save(out_png)


# ---------------------------------------------------------------------------
# Main Audit Driver
# ---------------------------------------------------------------------------

def run_audit(args: argparse.Namespace) -> int:
    sprites_dir = Path(args.sprites_dir).resolve()
    out_dir = Path(args.output_dir).resolve() if args.output_dir else (sprites_dir / "_audit")
    bg_rgb = parse_hex_rgb(args.bg_hex)
    draw_guides = not args.no_guides

    action_dirs = discover_action_dirs(sprites_dir, args.actions)
    if not action_dirs:
        print(f"[ERROR] No action sprite folders found under: {sprites_dir}", file=sys.stderr)
        return 1

    build_meta, fps_map = load_metadata(sprites_dir)

    raw_results: List[Tuple[ActionAuditResult, List[Image.Image]]] = []
    scale_by_action: Dict[str, float] = {}

    for action, act_dir in action_dirs.items():
        frame_paths = sorted(
            [p for p in act_dir.iterdir() if p.is_file() and p.suffix.lower() == ".png"],
            key=natural_sort_key,
        )
        if not frame_paths:
            continue

        images: List[Image.Image] = []
        arrays: List[np.ndarray] = []
        frame_stats: List[FrameStats] = []

        for fp in frame_paths:
            im, arr, st = analyze_frame(fp, bg_rgb)
            images.append(im)
            arrays.append(arr)
            frame_stats.append(st)

        base_size = (frame_stats[0].width, frame_stats[0].height)
        mismatches = sum(
            1 for fs in frame_stats
            if (fs.width, fs.height) != base_size or fs.mode != "RGBA"
        )
        canvas_consistent = mismatches == 0

        fps = float(fps_map.get(action, DEFAULT_FPS.get(action, 10.0)))
        looping = action in LOOPING_ACTIONS
        grounded = action not in NON_GROUNDED_ACTIONS
        target_baseline_y = base_size[1] * args.baseline_ratio

        bot_ys = [fs.bot_y_995 for fs in frame_stats if fs.bot_y_995 is not None]
        if grounded and bot_ys:
            bot_y_jitter = float(max(bot_ys) - min(bot_ys))
            bot_y_max_dev = float(max(abs(y - target_baseline_y) for y in bot_ys))
        else:
            bot_y_jitter = None
            bot_y_max_dev = None

        spill_vals = [fs.edge_spill_pct for fs in frame_stats]
        b_spill_vals = [fs.boundary_spill_pct for fs in frame_stats]
        edge_spill_mean = float(np.mean(spill_vals)) if spill_vals else 0.0
        edge_spill_max = float(np.max(spill_vals)) if spill_vals else 0.0
        boundary_spill_mean = float(np.mean(b_spill_vals)) if b_spill_vals else 0.0

        # Independent geometry-based cross-action equivalent cat scale
        opaque_areas = [fs.opaque_pixels for fs in frame_stats if fs.opaque_pixels > 0]
        med_area = float(np.median(opaque_areas)) if opaque_areas else 0.0
        pose_factor = POSE_AREA_FACTORS.get(action, 1.0)
        equiv_scale = math.sqrt(med_area / max(pose_factor, 0.1)) if med_area > 0 else 0.0
        scale_by_action[action] = equiv_scale

        seam_ratio = compute_loop_seam_ratio(arrays) if looping else None

        gif_path = out_dir / f"{action}_dual_bg_audit.gif"
        render_dual_bg_gif(
            action=action,
            images=images,
            fps=fps,
            grounded=grounded,
            baseline_ratio=args.baseline_ratio,
            draw_guides=draw_guides,
            out_gif=gif_path,
        )

        res = ActionAuditResult(
            action=action,
            frame_count=len(frame_stats),
            fps=fps,
            looping=looping,
            grounded=grounded,
            canvas_size=base_size,
            canvas_consistent=canvas_consistent,
            canvas_mismatches=mismatches,
            bot_y_jitter_px=bot_y_jitter,
            bot_y_max_dev_px=bot_y_max_dev,
            target_baseline_y=target_baseline_y,
            edge_spill_pct_mean=edge_spill_mean,
            edge_spill_pct_max=edge_spill_max,
            boundary_spill_pct_mean=boundary_spill_mean,
            equiv_scale=equiv_scale,
            scale_error_pct=0.0,
            seam_ratio=seam_ratio,
            status="PASS",
            gif_path=str(gif_path),
            frames=frame_stats,
        )
        raw_results.append((res, images))

    # Cross-action scale reference: walk > idle > first action
    if "walk" in scale_by_action and scale_by_action["walk"] > 0:
        ref_action = "walk"
    elif "idle" in scale_by_action and scale_by_action["idle"] > 0:
        ref_action = "idle"
    else:
        ref_action = raw_results[0][0].action
    ref_scale = max(scale_by_action.get(ref_action, 1.0), 1e-6)

    # Evaluate acceptance criteria
    global_canvas = raw_results[0][0].canvas_size
    any_fail = False
    contact_samples: List[Tuple[str, List[Image.Image], bool, str]] = []

    for res, images in raw_results:
        res.scale_error_pct = abs(res.equiv_scale - ref_scale) / ref_scale * 100.0

        # 1. Frame count & FPS
        if res.action == "walk":
            if res.frame_count < 12:
                res.issues.append(f"walk frame_count={res.frame_count} (< 12)")
            if res.fps < 12.0:
                res.issues.append(f"walk fps={res.fps:.1f} (< 12.0)")
        else:
            if res.frame_count < 10:
                res.issues.append(f"frame_count={res.frame_count} (< 10)")

        # 2. Canvas consistency (both intra-action and cross-action)
        if not res.canvas_consistent:
            res.issues.append(f"canvas/mode mismatches={res.canvas_mismatches}")
        if res.canvas_size != global_canvas:
            res.issues.append(
                f"canvas {res.canvas_size[0]}x{res.canvas_size[1]} != pack {global_canvas[0]}x{global_canvas[1]}"
            )

        # 3. Grounded botY jitter & baseline alignment
        if res.grounded:
            if res.bot_y_jitter_px is None:
                res.issues.append("empty foreground (no opaque pixels)")
            else:
                if res.bot_y_jitter_px > MAX_BOT_Y_JITTER_PX:
                    res.issues.append(f"botY jitter={res.bot_y_jitter_px:.2f}px (> {MAX_BOT_Y_JITTER_PX}px)")
                if res.bot_y_max_dev_px is not None and res.bot_y_max_dev_px > 4.0:
                    res.issues.append(f"botY baseline deviation={res.bot_y_max_dev_px:.2f}px (> 4.0px)")

        # 4. Edge color spill (mean < 0.5%, warn if any single frame >= 0.75%)
        if res.edge_spill_pct_mean >= MAX_EDGE_SPILL_PCT:
            res.issues.append(f"edge_spill_mean={res.edge_spill_pct_mean:.3f}% (>= {MAX_EDGE_SPILL_PCT}%)")
        elif res.edge_spill_pct_max >= 0.75:
            res.warnings.append(f"edge_spill_max={res.edge_spill_pct_max:.3f}% (>= 0.75% on worst frame)")

        # 5. Cross-action proportion consistency
        if len(raw_results) > 1 and res.scale_error_pct > MAX_SCALE_ERROR_PCT:
            res.issues.append(f"scale_err={res.scale_error_pct:.2f}% (> {MAX_SCALE_ERROR_PCT}%)")

        # 6. Loop seam continuity (warning)
        if res.seam_ratio is not None and res.seam_ratio > WARN_SEAM_RATIO:
            res.warnings.append(f"loop_seam_ratio={res.seam_ratio:.2f} (> {WARN_SEAM_RATIO})")

        if res.issues:
            res.status = "FAIL"
            any_fail = True
        elif res.warnings:
            res.status = "WARN"
        else:
            res.status = "PASS"

        contact_samples.append((res.action, images, res.grounded, res.status))

    contact_sheet_path = out_dir / "summary_contact_sheet.png"
    render_contact_sheet(contact_samples, args.baseline_ratio, draw_guides, contact_sheet_path)

    # Print crisp terminal summary table
    print("\n=== QiaobaDockCat Sprite Pack Audit Report ===")
    print(f"Sprites dir : {sprites_dir}")
    print(f"Output dir  : {out_dir}")
    print(f"Scale ref   : {ref_action} (scale={ref_scale:.2f})")
    print()

    header = (
        f"{'Action':<14} {'Frames':>6} {'FPS':>5} {'Canvas':>10} "
        f"{'botY Jitter':>12} {'Scale Err':>10} {'Edge Spill':>11} {'Seam':>7} {'Status':>7}"
    )
    print(header)
    print("-" * len(header))
    for res, _ in raw_results:
        canvas_str = f"{res.canvas_size[0]}x{res.canvas_size[1]}"
        jitter_str = f"{res.bot_y_jitter_px:.2f}px" if res.bot_y_jitter_px is not None else "n/a"
        scale_str = f"{res.scale_error_pct:.2f}%"
        spill_str = f"{res.edge_spill_pct_mean:.3f}%"
        seam_str = f"{res.seam_ratio:.2f}x" if res.seam_ratio is not None else "-"
        print(
            f"{res.action:<14} {res.frame_count:>6} {res.fps:>5.1f} {canvas_str:>10} "
            f"{jitter_str:>12} {scale_str:>10} {spill_str:>11} {seam_str:>7} {res.status:>7}"
        )
        for msg in res.issues:
            print(f"    [FAIL] {msg}")
        for msg in res.warnings:
            print(f"    [WARN] {msg}")

    overall = "FAIL" if any_fail else ("WARN" if any(r.status == "WARN" for r, _ in raw_results) else "PASS")
    print("-" * len(header))
    print(f"Overall Verdict : {overall}")
    print(f"Contact Sheet   : {contact_sheet_path}")
    for res, _ in raw_results:
        print(f"Dual-BG GIF     : {res.gif_path}")

    # Persist structured JSON report
    report_payload = {
        "sprites_dir": str(sprites_dir),
        "output_dir": str(out_dir),
        "reference_action": ref_action,
        "reference_scale": ref_scale,
        "thresholds": {
            "max_bot_y_jitter_px": MAX_BOT_Y_JITTER_PX,
            "max_edge_spill_pct": MAX_EDGE_SPILL_PCT,
            "max_scale_error_pct": MAX_SCALE_ERROR_PCT,
            "warn_seam_ratio": WARN_SEAM_RATIO,
        },
        "overall_status": overall,
        "contact_sheet": str(contact_sheet_path),
        "actions": {res.action: asdict(res) for res, _ in raw_results},
    }
    report_path = out_dir / "audit_report.json"
    report_path.parent.mkdir(parents=True, exist_ok=True)
    report_path.write_text(json.dumps(report_payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"JSON Report     : {report_path}\n")

    if args.strict and any_fail:
        return 1
    return 0


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        description="QiaobaDockCat dual-background GIF visual & quantitative sprite pack auditor."
    )
    p.add_argument(
        "--sprites-dir",
        default=str(Path(__file__).resolve().parent.parent / "assets" / "flow_sprites"),
        help="Path to processed sprite pack root (default: assets/flow_sprites).",
    )
    p.add_argument(
        "--actions",
        nargs="+",
        default=None,
        help="Specific actions to audit (default: auto-discover all).",
    )
    p.add_argument(
        "--output-dir",
        default=None,
        help="Directory for dual-BG GIFs, contact sheet, and audit_report.json (default: <sprites-dir>/_audit).",
    )
    p.add_argument(
        "--baseline-ratio",
        type=float,
        default=0.88,
        help="Target grounded baseline Y ratio (default: 0.88).",
    )
    p.add_argument(
        "--bg-hex",
        default="808080",
        help="Expected Flow source background hex color for neutral spill detection (default: 808080).",
    )
    p.add_argument(
        "--no-guides",
        action="store_true",
        help="Disable baseline/center crosshair guide overlay in preview GIFs.",
    )
    p.add_argument(
        "--strict",
        action="store_true",
        help="Return exit code 1 if any action fails an acceptance criterion.",
    )
    return p


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    return run_audit(args)


if __name__ == "__main__":
    sys.exit(main())
