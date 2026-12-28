#!/usr/bin/env python3
"""Qiaoba DockCat sprite builder from Google Flow videos.

Converts Google Flow raw videos (assets/flow_raw/*.mp4) into uniform,
clean, seamless-loop RGBA sprite sequences ready for QiaobaDockCat on
Apple Silicon macOS.

Pipeline:
  A. Dense frame extraction via ffmpeg
  B. Native macOS Vision matting (+ Python-side halo polish)
  C. Intelligent seamless loop slicing (zero ping-pong)
  D. Global cross-action scale calibration + baseline alignment
  E. Output frames, build_report.json, manifest_preview.json, optional install
"""

from __future__ import annotations

import argparse
import json
import math
import os
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass, asdict, field
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

import numpy as np
import cv2
from PIL import Image


# ---------------------------------------------------------------------------
# Project paths
# ---------------------------------------------------------------------------

SCRIPT_DIR = Path(__file__).resolve().parent
PROJECT_ROOT = SCRIPT_DIR.parent
DEFAULT_INPUT_DIR = PROJECT_ROOT / "assets" / "flow_raw"
DEFAULT_OUTPUT_DIR = PROJECT_ROOT / "assets" / "flow_sprites"
DEFAULT_CAT_DIR = PROJECT_ROOT / "DockCatApp" / "DockCat" / "Resources" / "DefaultCat"
VISION_SWIFT = SCRIPT_DIR / "vision_matte.swift"
VISION_BIN_DIR = SCRIPT_DIR / ".bin"
VISION_BIN = VISION_BIN_DIR / "vision_matte"


# ---------------------------------------------------------------------------
# Action configuration
# ---------------------------------------------------------------------------

@dataclass
class ActionConfig:
    looping: bool
    grounded: bool
    target_frames: int
    fps: float
    min_cycle_sec: Optional[float] = None
    max_cycle_sec: Optional[float] = None


ACTIONS: Dict[str, ActionConfig] = {
    "walk":          ActionConfig(True,  True,  14, 12.0, 0.65, 2.4),
    "idle":          ActionConfig(True,  True,  16,  8.0, 1.50, 8.0),
    "rest_loaf":     ActionConfig(True,  True,  12,  7.0, 1.20, 4.0),
    "curled_sleep":  ActionConfig(True,  True,  14,  7.5, 1.40, 4.5),
    "belly_lounge":  ActionConfig(True,  True,  14,  7.5, 1.20, 4.0),
    "stretch":       ActionConfig(False, True,  18, 10.0),
    "yawn":          ActionConfig(False, True,  18, 10.0),
    "held":          ActionConfig(True, False,  14,  9.0, 0.80, 3.0),
    "groom_paw":     ActionConfig(True,  True,  14,  9.0, 1.00, 3.5),
    "pounce_crouch": ActionConfig(True,  True,  14, 10.0, 0.80, 3.0),
    "play_bat":      ActionConfig(True,  True,  14, 10.0, 0.90, 3.5),
    "hunt_stalk":    ActionConfig(True,  True,  14, 10.0, 0.90, 3.5),
    "thinking":      ActionConfig(True,  True,  14,  7.5, 1.20, 4.0),
    "tail_swish":    ActionConfig(True,  True,  14,  9.0, 1.00, 3.5),
    "nose_lick":     ActionConfig(True,  True,  14,  9.0, 1.00, 3.5),
}

# Canonical display reference ratios
IDLE_HEIGHT_RATIO = 0.60      # idle occupies ~60% of canvas height when calibrated standalone
WALK_WIDTH_RATIO = 0.84       # walk occupies ~84% of canvas width (~538px on 640px canvas)
MARGIN_RATIO = 0.06           # 6% margin on all sides
BASELINE_RATIO = 0.88         # matches manifest default_anchor.y

# Expected opaque silhouette area ratio relative to walk (=1.00) when drawn at identical cat scale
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

DEPRECATED_ACTIONS = ("happy_bop",)

# Optical flow config
FLOW_CONFIG = dict(
    pyr_scale=0.5, levels=3, winsize=15, iterations=3,
    poly_n=5, poly_sigma=1.2, flags=0,
)
ANALYSIS_SIZE = 128


# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------

def log(msg: str) -> None:
    sys.stderr.write(f"[{time.strftime('%H:%M:%S')}] {msg}\n")
    sys.stderr.flush()


def log_table(rows: List[List[str]], headers: List[str]) -> None:
    widths: List[int] = []
    for ci, h in enumerate(headers):
        w = len(h)
        for r in rows:
            w = max(w, len(r[ci]) if ci < len(r) else 0)
        widths.append(w)
    sep = "+-" + "-+-".join("-" * w for w in widths) + "-+"
    sys.stderr.write(sep + "\n")
    sys.stderr.write("| " + " | ".join(h.ljust(widths[i]) for i, h in enumerate(headers)) + " |\n")
    sys.stderr.write(sep + "\n")
    for r in rows:
        cells = [(r[i] if i < len(r) else "").ljust(widths[i]) for i in range(len(headers))]
        sys.stderr.write("| " + " | ".join(cells) + " |\n")
    sys.stderr.write(sep + "\n")
    sys.stderr.flush()


# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------

def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(
        description="Build Qiaoba DockCat sprites from Google Flow videos.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    p.add_argument("--actions", nargs="*", default=None,
                   help="Subset of action names to process (default: all discovered videos).")
    p.add_argument("--canvas-size", type=int, default=640,
                   help="Output square canvas size (px).")
    p.add_argument("--extract-fps", type=float, default=None,
                   help="FPS used for frame extraction (default: 24, auto-capped).")
    p.add_argument("--input-dir", type=Path, default=DEFAULT_INPUT_DIR)
    p.add_argument("--output-dir", type=Path, default=DEFAULT_OUTPUT_DIR)
    p.add_argument("--bg-hex", type=str, default="808080",
                   help="Background hex color hint for Vision matting.")
    p.add_argument("--install-default-cat", action="store_true",
                   help="Copy built animations into DefaultCat and update manifest.json.")
    p.add_argument("--prune-deprecated", action="store_true",
                   help="Remove deprecated actions (happy_bop/pounce_crouch) from DefaultCat manifest.")
    p.add_argument("--force-recalibrate", action="store_true",
                   help="Ignore saved calibration and recompute from scratch.")
    p.add_argument("--backend", choices=["vision", "rembg"], default="vision",
                   help="Matting backend. 'vision' uses native macOS Vision (default). 'rembg' is optional.")
    return p.parse_args()


# ---------------------------------------------------------------------------
# Video discovery + extraction
# ---------------------------------------------------------------------------

def find_video(input_dir: Path, action: str) -> Optional[Path]:
    for ext in (".mp4", ".mov", ".MP4", ".MOV"):
        cand = input_dir / f"{action}{ext}"
        if cand.exists():
            return cand
    return None


def find_ffmpeg() -> str:
    for cand in ("/opt/homebrew/bin/ffmpeg", "ffmpeg"):
        try:
            r = subprocess.run([cand, "-version"], capture_output=True, text=True)
            if r.returncode == 0:
                return cand
        except Exception:
            continue
    raise RuntimeError("ffmpeg not found on PATH or /opt/homebrew/bin/ffmpeg")


def probe_duration(video_path: Path, ffmpeg_path: str) -> float:
    ffprobe = ffmpeg_path.replace("ffmpeg", "ffprobe")
    try:
        r = subprocess.run(
            [ffprobe, "-v", "error",
             "-show_entries", "format=duration",
             "-of", "default=noprint_wrappers=1:nokey=1", str(video_path)],
            capture_output=True, text=True, check=True,
        )
        return float(r.stdout.strip())
    except Exception:
        return 0.0


def extract_frames(video_path: Path, out_dir: Path, user_fps: Optional[float],
                   frame_cap: int = 180) -> Tuple[List[Path], float]:
    """Extract dense frames via ffmpeg, honoring user fps or auto-capping."""
    out_dir.mkdir(parents=True, exist_ok=True)
    for old in out_dir.glob("frame_*.png"):
        old.unlink()

    ffmpeg = find_ffmpeg()
    duration = probe_duration(video_path, ffmpeg)

    fps = float(user_fps) if user_fps is not None else 24.0

    if duration > 0 and fps * duration > frame_cap:
        new_fps = max(4.0, frame_cap / duration)
        log(f"  [warn] capping extract fps {fps:.2f} -> {new_fps:.2f} "
            f"(video {duration:.2f}s, cap {frame_cap})")
        fps = new_fps

    pattern = str(out_dir / "frame_%04d.png")
    cmd = [ffmpeg, "-y", "-i", str(video_path),
           "-vf", f"fps={fps:.6f}",
           "-hide_banner", "-loglevel", "error",
           pattern]
    subprocess.run(cmd, check=True)
    frames = sorted(out_dir.glob("frame_*.png"))
    log(f"  extracted {len(frames)} frames @ {fps:.2f}fps")
    return frames, fps


# ---------------------------------------------------------------------------
# Native macOS Vision matting
# ---------------------------------------------------------------------------

def ensure_vision_binary() -> Path:
    """Compile vision_matte.swift if missing or stale."""
    if not VISION_SWIFT.exists():
        raise RuntimeError(f"vision_matte.swift not found: {VISION_SWIFT}")
    need = (not VISION_BIN.exists()) or (
        VISION_SWIFT.stat().st_mtime > VISION_BIN.stat().st_mtime
    )
    if need:
        VISION_BIN_DIR.mkdir(parents=True, exist_ok=True)
        log(f"  compiling vision_matte.swift -> {VISION_BIN}")
        cmd = [
            "swiftc", "-O",
            "-target", "arm64-apple-macosx14.0",
            "-swift-version", "6",
            "-framework", "Vision",
            "-framework", "CoreImage",
            "-framework", "AppKit",
            "-framework", "CoreVideo",
            "-framework", "ImageIO",
            str(VISION_SWIFT),
            "-o", str(VISION_BIN),
        ]
        subprocess.run(cmd, check=True)
        log("  vision_matte compiled successfully")
    return VISION_BIN


def run_vision_matte(raw_dir: Path, matte_dir: Path, bg_hex: str) -> List[Path]:
    matte_dir.mkdir(parents=True, exist_ok=True)
    for old in matte_dir.glob("*.png"):
        old.unlink()
    binary = ensure_vision_binary()
    cmd = [
        str(binary),
        "--input-dir", str(raw_dir),
        "--output-dir", str(matte_dir),
        "--bg-hex", bg_hex.lstrip("#"),
        "--decontaminate",
        "--refine-whiskers",
    ]
    subprocess.run(cmd, check=True)
    outputs = sorted(matte_dir.glob("*.png"))
    log(f"  vision_matte produced {len(outputs)} RGBA frames")
    return outputs


def run_rembg_matte(raw_dir: Path, matte_dir: Path, bg_hex: str) -> List[Path]:
    """Optional rembg fallback (only used if explicitly requested + installed)."""
    try:
        from rembg import remove  # type: ignore
    except ImportError:
        raise RuntimeError("rembg backend requested but rembg is not installed.")
    matte_dir.mkdir(parents=True, exist_ok=True)
    for old in matte_dir.glob("*.png"):
        old.unlink()
    outputs = []
    for src in sorted(raw_dir.glob("*.png")):
        img = Image.open(src).convert("RGB")
        out = remove(img)
        dst = matte_dir / src.name
        out.save(dst)
        outputs.append(dst)
    log(f"  rembg produced {len(outputs)} RGBA frames")
    return outputs


# ---------------------------------------------------------------------------
# Halo polish (secondary fringe decontamination)
# ---------------------------------------------------------------------------

def polish_halo(rgba: np.ndarray) -> np.ndarray:
    """Gentle polish for semi-transparent fringe: pull gray/cyan toward nearest opaque RGB."""
    if rgba.shape[2] != 4:
        return rgba
    a = rgba[..., 3]
    solid = (a >= 200).astype(np.uint8)
    if not solid.any():
        return rgba

    # Build target: nearest opaque RGB via dilation
    solid_rgb = np.where(solid[..., None] > 0, rgba[..., :3], 0).astype(np.uint8)
    kernel = np.ones((5, 5), np.uint8)
    target_rgb = cv2.dilate(solid_rgb, kernel)

    # Fringe: semi-transparent AND within a few px of solid
    kernel_near = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (7, 7))
    near_solid = cv2.dilate(solid, kernel_near) > 0

    fringe = (a > 0) & (a < 200) & near_solid
    if not fringe.any():
        return rgba

    out = rgba.copy()
    fr_rgb = rgba[fringe, :3].astype(np.float32)
    tgt_rgb = target_rgb[fringe].astype(np.float32)

    r, g, b = fr_rgb[:, 0], fr_rgb[:, 1], fr_rgb[:, 2]
    mean_c = (r + g + b) / 3.0
    mx = np.maximum(np.maximum(r, g), b)
    mn = np.minimum(np.minimum(r, g), b)
    sat = (mx - mn) / (mx + 1.0)

    gray_ish = (sat < 0.15) & (mean_c > 50) & (mean_c < 230)
    cyan_kill = (g > r + 18) & (b > r + 8)
    kill = gray_ish | cyan_kill

    if kill.any():
        blended = fr_rgb.copy()
        blended[kill] = 0.35 * fr_rgb[kill] + 0.65 * tgt_rgb[kill]
        out[fringe, :3] = np.clip(blended, 0, 255).astype(np.uint8)

    return out


# ---------------------------------------------------------------------------
# Optical flow + loop search
# ---------------------------------------------------------------------------

def _prep_small(frames: List[np.ndarray]) -> Tuple[np.ndarray, np.ndarray, np.ndarray]:
    smalls = [cv2.resize(f, (ANALYSIS_SIZE, ANALYSIS_SIZE), interpolation=cv2.INTER_AREA)
              for f in frames]
    smalls = np.stack(smalls)
    grays = []
    masks = []
    for f in smalls:
        a = f[..., 3:4].astype(np.float32) / 255.0
        rgb = f[..., :3].astype(np.float32)
        comp = np.clip(rgb * a, 0, 255).astype(np.uint8)
        grays.append(cv2.cvtColor(comp, cv2.COLOR_RGB2GRAY))
        masks.append(f[..., 3] > 100)
    return smalls, np.stack(grays), np.stack(masks)


def _compute_flows(grays: np.ndarray, masks: np.ndarray) -> np.ndarray:
    n = grays.shape[0]
    flows = np.zeros((n, ANALYSIS_SIZE, ANALYSIS_SIZE, 2), dtype=np.float32)
    for t in range(1, n):
        fg = ((masks[t - 1]) | (masks[t])).astype(np.uint8)
        flow = cv2.calcOpticalFlowFarneback(grays[t - 1], grays[t], None, **FLOW_CONFIG)
        if fg.any():
            flow = flow * fg[..., None]
        flows[t] = flow
    return flows


def find_loop_window(frames: List[np.ndarray], cfg: ActionConfig,
                     extract_fps: float) -> Tuple[int, int, float]:
    """Search optimal (i, j) loop window [i, j) minimizing seam cost."""
    n = len(frames)
    if n < 4:
        return 0, n, 0.0

    smalls, grays, masks = _prep_small(frames)
    flows = _compute_flows(grays, masks)

    # Per-frame motion energy (used to discourage frozen segments)
    motion_energy = np.zeros(n, dtype=np.float32)
    for t in range(1, n):
        fg = ((masks[t - 1]) | (masks[t]))
        if fg.any():
            mag = np.linalg.norm(flows[t], axis=-1)
            motion_energy[t] = float(mag[fg].mean())
    peak_energy = float(motion_energy.max()) if n > 0 else 0.0

    min_len = max(2, int(round((cfg.min_cycle_sec or 0.5) * extract_fps)))
    max_len = max(min_len + 1, int(round((cfg.max_cycle_sec or 4.0) * extract_fps)))
    max_len = min(max_len, n - 1)
    min_len = min(min_len, max(2, n - 2))
    if min_len >= max_len:
        min_len = max(2, n // 4)
        max_len = max(min_len + 1, n - 1)

    best_cost = float("inf")
    best_pair = (0, n)
    best_terms = (0.0, 0.0, 0.0)

    rgb = smalls[..., :3].astype(np.float32)

    for i in range(0, n - min_len):
        j_hi = min(i + max_len, n - 1)
        for j in range(i + min_len, j_hi + 1):
            mi = masks[i]
            mj = masks[j]
            mu = mi | mj
            if not mu.any():
                continue

            # 1) Appearance MSE inside foreground union
            diff = rgb[i][mu] - rgb[j][mu]
            mse = float((diff * diff).mean()) / (255.0 * 255.0)

            # 2) Silhouette IoU distance
            inter = int((mi & mj).sum())
            union = int((mi | mj).sum())
            iou = inter / max(union, 1)
            iou_dist = 1.0 - iou

            # 3) Motion continuity: flow into j should resemble flow into i
            fi = flows[i] if i > 0 else (flows[1] if n > 1 else flows[0])
            mdist_field = np.linalg.norm(flows[j] - fi, axis=-1)
            motion_dist = float(mdist_field[mu].mean()) / 5.0 if mu.any() else 0.0

            cost = 0.45 * mse + 0.30 * iou_dist + 0.25 * motion_dist

            # Penalty for frozen / near-static segments
            if peak_energy > 1e-4:
                seg_e = float(motion_energy[i:j].mean()) if j > i else 0.0
                er = seg_e / peak_energy
                if er < 0.15:
                    cost += 0.5 * (0.15 - er) / 0.15

            if cost < best_cost:
                best_cost = cost
                best_pair = (i, j)
                best_terms = (mse, iou_dist, motion_dist)

    log(f"  loop seam: cost={best_cost:.4f} "
        f"(mse={best_terms[0]:.3f}, iou_d={best_terms[1]:.3f}, motion_d={best_terms[2]:.3f})")
    return best_pair[0], best_pair[1], best_cost


def sample_loop(frames: List[np.ndarray], i: int, j: int,
                target_frames: int) -> List[np.ndarray]:
    """Sample target_frames uniformly across [i, j) half-open (no ping-pong)."""
    n = len(frames)
    i = max(0, min(i, n - 1))
    j = max(i + 1, min(j, n))
    length = j - i
    if length <= 0:
        return [frames[i]] * target_frames
    out = []
    for k in range(target_frames):
        idx = i + int(round(k * (length - 1) / max(target_frames - 1, 1)))
        idx = min(idx, j - 1)
        out.append(frames[idx])
    return out


def sample_oneshot(frames: List[np.ndarray],
                   target_frames: int) -> Tuple[List[np.ndarray], int, int]:
    """Trim static head/tail padding, then sample uniformly across [start, end]."""
    n = len(frames)
    if n < 4:
        return [frames[k % n] for k in range(target_frames)], 0, n

    _, grays, masks = _prep_small(frames)

    energy = np.zeros(n, dtype=np.float32)
    for t in range(1, n):
        fg = ((masks[t - 1]) | (masks[t])).astype(np.uint8)
        flow = cv2.calcOpticalFlowFarneback(grays[t - 1], grays[t], None, **FLOW_CONFIG)
        if fg.any():
            mag = np.linalg.norm(flow, axis=-1)
            energy[t] = float(mag[fg > 0].mean())

    peak = float(energy.max()) if n > 0 else 0.0
    threshold = peak * 0.10
    active_idx = np.where(energy >= threshold)[0]

    if len(active_idx) == 0:
        start, end = 0, n - 1
    else:
        start = max(0, int(active_idx[0]) - 2)   # 2-frame settle margin
        end = min(n - 1, int(active_idx[-1]) + 2)

    if end <= start:
        end = min(n - 1, start + 1)

    span = end - start
    out = []
    for k in range(target_frames):
        idx = start if span <= 0 else start + int(round(k * span / max(target_frames - 1, 1)))
        idx = min(max(idx, 0), n - 1)
        out.append(frames[idx])
    log(f"  one-shot trim: [{start}, {end}] (of {n})")
    return out, start, end


# ---------------------------------------------------------------------------
# Solid-body metrics
# ---------------------------------------------------------------------------

def compute_solid_metrics(rgba: np.ndarray) -> Optional[Dict[str, float]]:
    """Compute robust solid-body bounding metrics for a frame."""
    alpha = rgba[..., 3]
    solid = (alpha >= 180).astype(np.uint8)
    n, labels, stats, _ = cv2.connectedComponentsWithStats(solid, connectivity=8)
    if n <= 1:
        return None
    areas = stats[1:, cv2.CC_STAT_AREA]
    largest = int(np.argmax(areas)) + 1
    if areas[largest - 1] < 20:
        return None

    comp = (labels == largest)
    ys, xs = np.where(comp)
    if len(ys) == 0:
        return None

    x0, x1 = int(xs.min()), int(xs.max())
    y0, y1 = int(ys.min()), int(ys.max())
    bot_y = float(np.percentile(ys, 99.5))

    w = alpha[ys, xs].astype(np.float32)
    s = float(w.sum()) if w.sum() > 0 else 1.0
    cx = float((xs.astype(np.float32) * w).sum() / s)
    cy = float((ys.astype(np.float32) * w).sum() / s)

    return {
        "x0": x0, "y0": y0, "x1": x1, "y1": y1,
        "solid_height": float(y1 - y0),
        "solid_width": float(x1 - x0),
        "opaque_area": float(len(ys)),
        "bot_y": bot_y,
        "cx": cx,
        "cy": cy,
    }


def measure_head_scale(rgba: np.ndarray) -> float:
    """Measure head width via largest connected component in top 32% of solid body.

    Using connected components prevents a raised tail tip (as in walk) from
    inflating head width across the entire body span.
    """
    alpha = rgba[..., 3]
    solid = (alpha >= 180).astype(np.uint8)
    n, labels, stats, _ = cv2.connectedComponentsWithStats(solid, 8)
    if n <= 1:
        return 0.0
    areas = stats[1:, cv2.CC_STAT_AREA]
    largest = int(np.argmax(areas)) + 1
    comp = (labels == largest)
    ys, xs = np.where(comp)
    if len(ys) == 0:
        return 0.0
    y0, y1 = int(ys.min()), int(ys.max())
    band = max(4, int((y1 - y0) * 0.32))
    top_band = np.zeros_like(solid)
    top_band[y0:min(y0 + band + 1, solid.shape[0]), :] = comp[y0:min(y0 + band + 1, solid.shape[0]), :].astype(np.uint8)
    tn, _, tstats, _ = cv2.connectedComponentsWithStats(top_band, 8)
    if tn <= 1:
        return 0.0
    t_areas = tstats[1:, cv2.CC_STAT_AREA]
    head_idx = int(np.argmax(t_areas)) + 1
    return float(tstats[head_idx, cv2.CC_STAT_WIDTH])


def analyze_action_dimensions(action: str, frames: List[np.ndarray]) -> Dict[str, float]:
    """Median & max solid width/height and pose-normalized equivalent body scale."""
    ws, hs, areas = [], [], []
    for f in frames:
        m = compute_solid_metrics(f)
        if m is not None:
            ws.append(m["solid_width"])
            hs.append(m["solid_height"])
            areas.append(m["opaque_area"])
    if not ws:
        return {
            "median_w": 1.0, "median_h": 1.0,
            "max_w": 1.0, "max_h": 1.0,
            "median_area": 1.0, "raw_equiv_scale": 1.0,
        }
    med_area = float(np.median(areas))
    pose_factor = POSE_AREA_FACTORS.get(action, 1.0)
    raw_equiv = math.sqrt(med_area / max(pose_factor, 0.1))
    return {
        "median_w": float(np.median(ws)),
        "median_h": float(np.median(hs)),
        "max_w": float(max(ws)),
        "max_h": float(max(hs)),
        "median_area": med_area,
        "raw_equiv_scale": raw_equiv,
    }


# ---------------------------------------------------------------------------
# Premultiplied-alpha-aware resize
# ---------------------------------------------------------------------------

def resize_rgba_premul(rgba: np.ndarray, scale: float) -> np.ndarray:
    """High-quality premultiplied alpha-aware resize using LANCZOS."""
    h, w = rgba.shape[:2]
    new_w = max(1, int(round(w * scale)))
    new_h = max(1, int(round(h * scale)))
    if new_w == w and new_h == h:
        return rgba.copy()

    a_norm = rgba[..., 3:4].astype(np.float32) / 255.0
    rgb_premul = np.clip(rgba[..., :3].astype(np.float32) * a_norm, 0, 255).astype(np.uint8)

    rgb_pil = Image.fromarray(rgb_premul, mode="RGB")
    rgb_out = np.array(rgb_pil.resize((new_w, new_h), Image.Resampling.LANCZOS), dtype=np.float32)

    a_pil = Image.fromarray(rgba[..., 3], mode="L")
    a_out = np.array(a_pil.resize((new_w, new_h), Image.Resampling.LANCZOS), dtype=np.float32)

    a_n = a_out[..., None] / 255.0
    safe = np.where(a_n > 1e-3, a_n, 1.0)
    rgb_final = np.where(a_n > 1e-3, rgb_out / safe, 0.0)
    rgb_final = np.clip(rgb_final, 0, 255).astype(np.uint8)
    a_final = np.clip(a_out, 0, 255).astype(np.uint8)

    return np.dstack([rgb_final, a_final])


# ---------------------------------------------------------------------------
# Scale calibration
# ---------------------------------------------------------------------------

def load_reference_scale(output_dir: Path, canvas_size: int) -> Optional[float]:
    cal_path = output_dir / "calibration.json"
    if not cal_path.exists():
        return None
    try:
        with open(cal_path) as f:
            data = json.load(f)
        ref = data.get("reference_equiv_scale_px")
        if not ref or ref <= 0:
            return None
        old_canvas = int(data.get("canvas_size", canvas_size))
        if old_canvas != canvas_size:
            ref = float(ref) * canvas_size / max(old_canvas, 1)
        return float(ref)
    except Exception:
        return None


def calibrate_reference_scale(canvas_size: int,
                              dims: Dict[str, Dict[str, float]]) -> float:
    """Derive canonical pose-normalized equivalent body scale (px) on output canvas."""
    max_dim = canvas_size * (1.0 - 2.0 * MARGIN_RATIO)
    if "walk" in dims:
        d = dims["walk"]
        walk_scale = min(
            (canvas_size * WALK_WIDTH_RATIO) / max(d["median_w"], 1.0),
            max_dim / max(d["max_w"], d["median_w"], 1.0),
            max_dim / max(d["max_h"], d["median_h"], 1.0),
        )
        return d["raw_equiv_scale"] * walk_scale
    if "idle" in dims:
        d = dims["idle"]
        idle_scale = min(
            (canvas_size * IDLE_HEIGHT_RATIO) / max(d["median_h"], 1.0),
            max_dim / max(d["max_w"], d["median_w"], 1.0),
            max_dim / max(d["max_h"], d["median_h"], 1.0),
        )
        return d["raw_equiv_scale"] * idle_scale
    first = next(iter(dims.values()))
    fallback_scale = min(
        max_dim / max(first["max_w"], first["median_w"], 1.0),
        max_dim / max(first["max_h"], first["median_h"], 1.0),
    ) * 0.85
    return first["raw_equiv_scale"] * fallback_scale


def compute_uniform_action_scale(action: str,
                                 dim_info: Dict[str, float],
                                 canvas_size: int,
                                 reference_equiv_scale: float) -> float:
    """Return one uniform scale factor locking anatomical body size across actions."""
    scale_area = reference_equiv_scale / max(dim_info["raw_equiv_scale"], 1.0)

    max_dim = canvas_size * (1.0 - 2.0 * MARGIN_RATIO)
    scale_mw = max_dim / max(dim_info["max_w"], dim_info["median_w"], 1.0)
    scale_mh = max_dim / max(dim_info["max_h"], dim_info["median_h"], 1.0)

    return max(min(scale_area, scale_mw, scale_mh), 0.05)


# ---------------------------------------------------------------------------
# Alignment & placement
# ---------------------------------------------------------------------------

def paste_shift(canvas: np.ndarray, src: np.ndarray, shift_x: int, shift_y: int) -> None:
    cs = canvas.shape[0]
    h, w = src.shape[:2]
    dst_x0 = max(0, shift_x)
    dst_y0 = max(0, shift_y)
    dst_x1 = min(cs, shift_x + w)
    dst_y1 = min(cs, shift_y + h)
    src_x0 = dst_x0 - shift_x
    src_y0 = dst_y0 - shift_y
    src_x1 = src_x0 + (dst_x1 - dst_x0)
    src_y1 = src_y0 + (dst_y1 - dst_y0)
    if dst_x1 > dst_x0 and dst_y1 > dst_y0:
        canvas[dst_y0:dst_y1, dst_x0:dst_x1] = src[src_y0:src_y1, src_x0:src_x1]


def align_action_frames(sampled_frames: List[np.ndarray],
                        action_cfg: ActionConfig,
                        action_scale: float,
                        canvas_size: int,
                        ) -> Tuple[List[np.ndarray], Dict[str, float]]:
    """Scale + place frames. Returns aligned frames + jitter stats."""
    baseline_y = int(round(canvas_size * BASELINE_RATIO))
    center_x = canvas_size * 0.5
    center_y = canvas_size * 0.5

    # Action-level median (cx, cy) from raw frames (uniform horizontal centering)
    raw_cx, raw_cy = [], []
    for f in sampled_frames:
        m = compute_solid_metrics(f)
        if m is not None:
            raw_cx.append(m["cx"])
            raw_cy.append(m["cy"])

    if not raw_cx:
        blanks = [np.zeros((canvas_size, canvas_size, 4), dtype=np.uint8)
                  for _ in sampled_frames]
        return blanks, {"bot_y_jitter_px": 0.0, "head_scale_px": 0.0}

    median_cx_scaled = float(np.median(raw_cx)) * action_scale
    median_cy_scaled = float(np.median(raw_cy)) * action_scale

    aligned: List[np.ndarray] = []
    bot_ys: List[float] = []
    head_scales: List[float] = []

    for f in sampled_frames:
        resized = resize_rgba_premul(f, action_scale)
        m = compute_solid_metrics(resized)
        if m is None:
            aligned.append(np.zeros((canvas_size, canvas_size, 4), dtype=np.uint8))
            continue

        if action_cfg.grounded:
            # Per-frame botY -> baseline (uniform integer shift => tight jitter)
            shift_y = int(round(baseline_y - m["bot_y"]))
            # Horizontal: uniform shift using action median cx
            shift_x = int(round(center_x - median_cx_scaled))
        else:
            # Suspended: uniform median (cx, cy) -> canvas center
            shift_x = int(round(center_x - median_cx_scaled))
            shift_y = int(round(center_y - median_cy_scaled))

        canvas = np.zeros((canvas_size, canvas_size, 4), dtype=np.uint8)
        paste_shift(canvas, resized, shift_x, shift_y)
        aligned.append(canvas)

        am = compute_solid_metrics(canvas)
        if am is not None:
            bot_ys.append(am["bot_y"])
        hs = measure_head_scale(canvas)
        if hs > 0:
            head_scales.append(hs)

    jitter = float(max(bot_ys) - min(bot_ys)) if len(bot_ys) > 1 else 0.0
    head_scale = float(np.median(head_scales)) if head_scales else 0.0

    return aligned, {
        "bot_y_jitter_px": jitter,
        "head_scale_px": head_scale,
    }


# ---------------------------------------------------------------------------
# Single-action pipeline (extract + matte + slice)
# ---------------------------------------------------------------------------

def process_single_action(action: str,
                          cfg: ActionConfig,
                          video: Path,
                          work_root: Path,
                          bg_hex: str,
                          backend: str,
                          extract_fps: Optional[float]) -> Optional[Dict[str, Any]]:
    work_dir = work_root / action
    raw_dir = work_dir / "raw"
    matte_dir = work_dir / "matte"
    raw_dir.mkdir(parents=True, exist_ok=True)
    matte_dir.mkdir(parents=True, exist_ok=True)

    log(f"[{action}] extracting frames from {video.name}")
    raw_paths, extract_fps_used = extract_frames(video, raw_dir, extract_fps)
    if not raw_paths:
        log(f"[{action}] ERROR: no frames extracted")
        return None

    log(f"[{action}] running matte (backend={backend})")
    if backend == "vision":
        matte_paths = run_vision_matte(raw_dir, matte_dir, bg_hex)
    else:
        matte_paths = run_rembg_matte(raw_dir, matte_dir, bg_hex)
    if not matte_paths:
        log(f"[{action}] ERROR: matte produced no frames")
        return None

    frames: List[np.ndarray] = []
    for p in matte_paths:
        img = Image.open(p).convert("RGBA")
        frames.append(np.array(img))

    # Secondary halo polish
    frames = [polish_halo(f) for f in frames]

    # Slice
    if cfg.looping:
        log(f"[{action}] searching loop window...")
        i, j, seam_cost = find_loop_window(frames, cfg, extract_fps_used)
        sampled = sample_loop(frames, i, j, cfg.target_frames)
        loop_window = [i, j]
    else:
        log(f"[{action}] trimming one-shot...")
        sampled, s_idx, e_idx = sample_oneshot(frames, cfg.target_frames)
        seam_cost = 0.0
        loop_window = [s_idx, e_idx]

    return {
        "action": action,
        "sampled_frames": sampled,
        "extract_fps": extract_fps_used,
        "loop_window": loop_window,
        "seam_score": float(seam_cost),
        "n_raw": len(frames),
    }


# ---------------------------------------------------------------------------
# Output writing & manifest
# ---------------------------------------------------------------------------

def write_action_frames(action: str, frames: List[np.ndarray],
                        output_dir: Path) -> List[str]:
    out_dir = output_dir / "animations" / action
    out_dir.mkdir(parents=True, exist_ok=True)
    for old in out_dir.glob(f"{action}_*.png"):
        old.unlink()
    rel_paths = []
    for idx, frame in enumerate(frames, start=1):
        fname = f"{action}_{idx:02d}.png"
        Image.fromarray(frame, mode="RGBA").save(out_dir / fname)
        rel_paths.append(f"animations/{action}/{fname}")
    return rel_paths


def load_manifest(path: Path) -> Optional[Dict[str, Any]]:
    if not path.exists():
        return None
    try:
        with open(path) as f:
            return json.load(f)
    except Exception:
        return None


def build_manifest(base_manifest: Optional[Dict[str, Any]],
                   canvas_size: int,
                   processed_actions: Dict[str, Dict[str, Any]]) -> Dict[str, Any]:
    if base_manifest is None:
        base_manifest = {
            "id": "default-qiaoba",
            "name": "乔巴",
            "author": "Lion & Antigravity x Model Squad x Google Flow",
            "poses": {
                "resting": "poses/resting",
                "held": "poses/held",
                "dialogue": "poses/dialogue",
                "transition": "poses/transition",
            },
            "app_icons": {
                "sleep": "app_icons/icon_sleep.png",
                "empty": "app_icons/icon_empty.png",
            },
            "animations": {},
        }
    manifest = dict(base_manifest)
    manifest["canvas_width"] = canvas_size
    manifest["canvas_height"] = canvas_size
    manifest["default_anchor"] = {"x": 0.5, "y": BASELINE_RATIO}
    manifest.setdefault("animations", {})
    for action, info in processed_actions.items():
        manifest["animations"][action] = {
            "fps": info["fps"],
            "frames": info["frame_files"],
        }
    return manifest


def install_into_default_cat(output_dir: Path,
                             default_cat_dir: Path,
                             processed_actions: Dict[str, Dict[str, Any]],
                             canvas_size: int,
                             prune_deprecated: bool) -> None:
    if not default_cat_dir.exists():
        default_cat_dir.mkdir(parents=True, exist_ok=True)
    anim_dir = default_cat_dir / "animations"
    anim_dir.mkdir(exist_ok=True)

    for action in processed_actions:
        src_dir = output_dir / "animations" / action
        dst_dir = anim_dir / action
        if dst_dir.exists():
            shutil.rmtree(dst_dir)
        shutil.copytree(src_dir, dst_dir)
        n_png = len(list(dst_dir.glob("*.png")))
        log(f"  installed animations/{action}/ ({n_png} frames)")

    manifest_path = default_cat_dir / "manifest.json"
    base = load_manifest(manifest_path) or {}

    manifest = dict(base)
    manifest["canvas_width"] = canvas_size
    manifest["canvas_height"] = canvas_size
    manifest.setdefault("default_anchor", {})
    manifest["default_anchor"]["x"] = 0.5
    manifest["default_anchor"]["y"] = BASELINE_RATIO

    manifest.setdefault("animations", {})
    for action, info in processed_actions.items():
        manifest["animations"][action] = {
            "fps": info["fps"],
            "frames": info["frame_files"],
        }

    if prune_deprecated:
        for dep in DEPRECATED_ACTIONS:
            if dep in manifest["animations"]:
                del manifest["animations"][dep]
                log(f"  pruned deprecated action: {dep}")
            dep_dir = anim_dir / dep
            if dep_dir.exists():
                shutil.rmtree(dep_dir)

    with open(manifest_path, "w") as f:
        json.dump(manifest, f, indent=2, ensure_ascii=False)
    log(f"  updated {manifest_path}")


# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------

def main() -> int:
    args = parse_args()

    input_dir: Path = args.input_dir
    output_dir: Path = args.output_dir
    canvas_size: int = args.canvas_size
    bg_hex: str = args.bg_hex
    backend: str = args.backend

    if not input_dir.exists():
        log(f"ERROR: input dir not found: {input_dir}")
        return 1

    output_dir.mkdir(parents=True, exist_ok=True)
    (output_dir / "animations").mkdir(exist_ok=True)
    work_root = output_dir / "_work"
    work_root.mkdir(exist_ok=True)

    # Discover available actions (incremental support)
    discovered: List[str] = [a for a in ACTIONS if find_video(input_dir, a) is not None]

    if args.actions:
        requested = []
        for a in args.actions:
            if a not in ACTIONS:
                log(f"WARNING: unknown action '{a}' ignored")
                continue
            if a not in discovered:
                log(f"WARNING: no video found for '{a}' in {input_dir}")
                continue
            requested.append(a)
        discovered = requested

    if not discovered:
        log(f"ERROR: no matching videos in {input_dir}")
        return 1

    log(f"Processing actions: {', '.join(discovered)}")
    log(f"Input dir:  {input_dir}")
    log(f"Output dir: {output_dir}")
    log(f"Canvas:     {canvas_size}x{canvas_size}")
    log(f"Backend:    {backend}")

    # Pass 1 — extract + matte + slice
    raw_results: Dict[str, Dict[str, Any]] = {}
    for action in discovered:
        cfg = ACTIONS[action]
        video = find_video(input_dir, action)
        assert video is not None
        log(f"===== {action} =====")
        try:
            res = process_single_action(
                action, cfg, video, work_root, bg_hex, backend, args.extract_fps,
            )
            if res is not None:
                raw_results[action] = res
        except Exception as e:
            log(f"[{action}] ERROR: {e}")
            continue

    if not raw_results:
        log("ERROR: no actions processed successfully")
        return 1

    # Pass 2 — calibration
    log("===== calibration =====")
    dims: Dict[str, Dict[str, float]] = {}
    for action, res in raw_results.items():
        d = analyze_action_dimensions(action, res["sampled_frames"])
        dims[action] = d
        log(f"  {action}: median w={d['median_w']:.1f} h={d['median_h']:.1f} "
            f"max w={d['max_w']:.1f} h={d['max_h']:.1f} equiv={d['raw_equiv_scale']:.1f}")

    reference_equiv_scale: Optional[float] = None
    if not args.force_recalibrate:
        reference_equiv_scale = load_reference_scale(output_dir, canvas_size)
    if reference_equiv_scale is None:
        reference_equiv_scale = calibrate_reference_scale(canvas_size, dims)
        log(f"  calibrated reference_equiv_scale = {reference_equiv_scale:.1f}px")

    calibration = {
        "canvas_size": canvas_size,
        "reference_equiv_scale_px": reference_equiv_scale,
        "idle_height_ratio": IDLE_HEIGHT_RATIO,
        "walk_width_ratio": WALK_WIDTH_RATIO,
        "baseline_ratio": BASELINE_RATIO,
        "pose_area_factors": POSE_AREA_FACTORS,
        "action_dimensions": dims,
    }
    with open(output_dir / "calibration.json", "w") as f:
        json.dump(calibration, f, indent=2)

    # Pass 3 — align + write
    log("===== aligning & writing =====")
    processed_actions: Dict[str, Dict[str, Any]] = {}
    report_entries: List[Dict[str, Any]] = []

    for action in discovered:
        if action not in raw_results:
            continue
        cfg = ACTIONS[action]
        res = raw_results[action]

        scale = compute_uniform_action_scale(
            action, dims[action], canvas_size, reference_equiv_scale,
        )
        aligned, stats = align_action_frames(
            res["sampled_frames"], cfg, scale, canvas_size,
        )
        frame_files = write_action_frames(action, aligned, output_dir)

        entry = {
            "action": action,
            "fps": cfg.fps,
            "frames": len(aligned),
            "looping": cfg.looping,
            "grounded": cfg.grounded,
            "loop_window": res["loop_window"],
            "seam_score": round(res["seam_score"], 4),
            "scale": round(scale, 4),
            "canvas_size": canvas_size,
            "baseline_y": int(round(canvas_size * BASELINE_RATIO)),
            "bot_y_jitter_px": round(stats["bot_y_jitter_px"], 2),
            "head_scale_px": round(stats["head_scale_px"], 1),
            "frame_files": frame_files,
        }
        report_entries.append(entry)
        processed_actions[action] = entry

        log(f"[{action}] scale={scale:.4f} frames={len(aligned)} "
            f"jitter={stats['bot_y_jitter_px']:.2f}px head={stats['head_scale_px']:.1f}px")

    # Build report (merge with existing report on incremental runs)
    existing_report_path = output_dir / "build_report.json"
    merged_actions: Dict[str, Any] = {}
    if existing_report_path.exists():
        try:
            with open(existing_report_path) as f:
                prev = json.load(f)
            if isinstance(prev.get("actions"), dict):
                merged_actions.update(prev["actions"])
        except Exception:
            pass
    for e in report_entries:
        merged_actions[e["action"]] = {k: v for k, v in e.items() if k != "action"}

    report = {
        "canvas_size": canvas_size,
        "reference_equiv_scale_px": reference_equiv_scale,
        "baseline_y": int(round(canvas_size * BASELINE_RATIO)),
        "actions": merged_actions,
    }
    with open(existing_report_path, "w") as f:
        json.dump(report, f, indent=2)

    # Manifest preview (prefer existing preview for incremental continuity)
    base_manifest = (
        load_manifest(output_dir / "manifest_preview.json")
        or load_manifest(DEFAULT_CAT_DIR / "manifest.json")
    )
    preview = build_manifest(base_manifest, canvas_size, processed_actions)
    with open(output_dir / "manifest_preview.json", "w") as f:
        json.dump(preview, f, indent=2, ensure_ascii=False)

    # Optional install
    if args.install_default_cat:
        log("===== installing into DefaultCat =====")
        install_into_default_cat(
            output_dir, DEFAULT_CAT_DIR, processed_actions,
            canvas_size, args.prune_deprecated,
        )

    # Summary table
    log("")
    rows = []
    for e in report_entries:
        rows.append([
            e["action"], str(e["frames"]), f"{e['fps']:.1f}",
            "yes" if e["looping"] else "no",
            f"{e['scale']:.3f}",
            f"{e['seam_score']:.3f}",
            f"{e['bot_y_jitter_px']:.2f}",
            f"{e['head_scale_px']:.1f}",
        ])
    log_table(
        rows,
        ["action", "frames", "fps", "loop", "scale", "seam", "jitter", "head"],
    )

    log(f"Done. Outputs in {output_dir}")
    return 0


if __name__ == "__main__":
    sys.exit(main())