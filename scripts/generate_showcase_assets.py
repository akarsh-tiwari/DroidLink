#!/usr/bin/env python3
"""
DroidLink v2.5.0 — Automated 20-Feature GitHub Showcase Renderer.

Renders 20 crisp, high-resolution (1280x720) dark-mode UI preview PNGs into
`docs/assets/features/`, each compressed under 300 KB, using the unified
DroidLink Obsidian-Slate design system (#0B0F17 canvas, #131A26 cards,
#1E293B 1px hairlines, #10B981 emerald live status, #38BDF8 sky-blue accents).

Supports Pillow (PIL) for post-processing/compression when installed, and
renders razor-sharp anti-aliased vector UI compositions via SVG + ImageMagick
(`convert`) with zero external Python dependency requirements in CI containers.
"""

from __future__ import annotations

import html
import math
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

try:
    from PIL import Image  # type: ignore
    HAS_PIL = True
except ImportError:
    HAS_PIL = False

WIDTH = 1280
HEIGHT = 720
MAX_BYTES = 300 * 1024

ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = ROOT / "docs" / "assets" / "features"

# Unified DroidLink v2.5.0 Design Tokens
BG = "#0B0F17"
BG_GRAD = "#0E1525"
CARD = "#131A26"
CARD_HI = "#182232"
BORDER = "#1E293B"
BORDER_HI = "#2C3B54"
TEXT = "#F1F5F9"
MUTED = "#94A3B8"
DIM = "#64748B"
EMERALD = "#10B981"
EMERALD_BG = "#0B2923"
SKY = "#38BDF8"
SKY_BG = "#0E2438"
AMBER = "#F59E0B"
AMBER_BG = "#2D210B"
CRIMSON = "#EF4444"
CRIMSON_BG = "#2F131A"
PURPLE = "#A78BFA"
FONT = "DejaVu Sans"
MONO = "DejaVu Sans Mono"


def esc(text: str) -> str:
    return html.escape(str(text), quote=True)


def svg_header(badge: str, title: str, subtitle: str, accent: str = SKY) -> list[str]:
    return [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{WIDTH}" height="{HEIGHT}" viewBox="0 0 {WIDTH} {HEIGHT}">',
        "<defs>",
        '  <linearGradient id="bgGrad" x1="0" y1="0" x2="1" y2="1">',
        f'    <stop offset="0%" stop-color="{BG}"/>',
        f'    <stop offset="60%" stop-color="{BG_GRAD}"/>',
        f'    <stop offset="100%" stop-color="#090D15"/>',
        "  </linearGradient>",
        '  <radialGradient id="glowL" cx="15%" cy="18%" r="48%">',
        f'    <stop offset="0%" stop-color="{accent}" stop-opacity="0.14"/>',
        f'    <stop offset="100%" stop-color="{BG}" stop-opacity="0"/>',
        "  </radialGradient>",
        '  <radialGradient id="glowR" cx="86%" cy="84%" r="46%">',
        f'    <stop offset="0%" stop-color="{EMERALD}" stop-opacity="0.12"/>',
        f'    <stop offset="100%" stop-color="{BG}" stop-opacity="0"/>',
        "  </radialGradient>",
        '  <linearGradient id="barGrad" x1="0" y1="0" x2="1" y2="0">',
        f'    <stop offset="0%" stop-color="{SKY}"/>',
        f'    <stop offset="100%" stop-color="{EMERALD}"/>',
        "  </linearGradient>",
        '  <linearGradient id="camFeed" x1="0" y1="0" x2="1" y2="1">',
        '    <stop offset="0%" stop-color="#17253B"/>',
        '    <stop offset="50%" stop-color="#1E3A5F"/>',
        '    <stop offset="100%" stop-color="#0F293A"/>',
        "  </linearGradient>",
        "</defs>",
        f'<rect width="{WIDTH}" height="{HEIGHT}" fill="url(#bgGrad)"/>',
        f'<rect width="{WIDTH}" height="{HEIGHT}" fill="url(#glowL)"/>',
        f'<rect width="{WIDTH}" height="{HEIGHT}" fill="url(#glowR)"/>',
        # Top subtle header bar
        pill(48, 30, max(178, len(badge) * 8.4 + 38), 30, badge, accent, fill=CARD, stroke=BORDER_HI, dot=True),
        f'<text x="{48 + max(178, len(badge) * 8.4 + 38) + 18:.1f}" y="51" font-family="{FONT}" font-size="20.5" font-weight="bold" fill="{TEXT}">{esc(title)}</text>',
        f'<text x="48" y="84" font-family="{FONT}" font-size="14" fill="{MUTED}">{esc(subtitle)}</text>',
        # Right brand chip
        pill(1018, 32, 214, 28, "DroidLink v2.5.0 • mTLS", EMERALD, fill=CARD, stroke=BORDER, dot=True),
        f'<line x1="48" y1="100" x2="{WIDTH - 48}" y2="100" stroke="{BORDER}" stroke-width="1"/>',
    ]


def svg_footer(parts: list[str], caption: str) -> str:
    parts.append(f'<line x1="48" y1="674" x2="{WIDTH - 48}" y2="674" stroke="{BORDER}" stroke-width="1"/>')
    parts.append(f'<text x="48" y="700" font-family="{FONT}" font-size="12" fill="{DIM}">{esc(caption)}</text>')
    parts.append(f'<text x="{WIDTH - 48}" y="700" text-anchor="end" font-family="{MONO}" font-size="11.5" fill="{DIM}">Protocol v2 • Zero-Cloud • Local LAN / USB</text>')
    parts.append("</svg>")
    return "\n".join(parts)


def rect(x: float, y: float, w: float, h: float, r: float = 16, fill: str = CARD, stroke: str = BORDER, sw: float = 1.0, opacity: float = 1.0) -> str:
    op = f' fill-opacity="{opacity}"' if opacity < 1.0 else ""
    st = f' stroke="{stroke}" stroke-width="{sw}"' if stroke and sw > 0 else ""
    return f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" ry="{r}" fill="{fill}"{op}{st}/>'


def pill(x: float, y: float, w: float, h: float, label: str, fg: str, fill: str = CARD_HI, stroke: str = BORDER, dot: bool = False) -> str:
    r = h / 2
    min_w = len(label) * 7.6 + (38 if dot else 24)
    eff_w = max(w, min_w) if x + max(w, min_w) <= WIDTH - 24 else w
    elems = [rect(x, y, eff_w, h, r=r, fill=fill, stroke=stroke, sw=1)]
    tx = x + eff_w / 2
    anchor = "middle"
    if dot:
        elems.append(f'<circle cx="{x + 15}" cy="{y + h / 2}" r="4" fill="{fg}"/>')
        tx = x + 27
        anchor = "start"
    elems.append(f'<text x="{tx}" y="{y + h / 2 + 4.5}" text-anchor="{anchor}" font-family="{FONT}" font-size="11.5" font-weight="bold" fill="{fg}">{esc(label)}</text>')
    return "\n".join(elems)


def mac_window(x: float, y: float, w: float, h: float, title: str, right_badge: str = "") -> str:
    elems = [
        rect(x, y, w, h, r=18, fill=CARD, stroke=BORDER_HI, sw=1.2),
        # Titlebar
        f'<path d="M {x+18},{y} H {x+w-18} Q {x+w},{y} {x+w},{y+18} V {y+42} H {x} V {y+18} Q {x},{y} {x+18},{y} Z" fill="#162032"/>',
        f'<line x1="{x}" y1="{y+42}" x2="{x+w}" y2="{y+42}" stroke="{BORDER}" stroke-width="1"/>',
        f'<circle cx="{x+20}" cy="{y+21}" r="5.5" fill="#EF4444"/>',
        f'<circle cx="{x+38}" cy="{y+21}" r="5.5" fill="#F59E0B"/>',
        f'<circle cx="{x+56}" cy="{y+21}" r="5.5" fill="#10B981"/>',
        f'<text x="{x+76}" y="{y+26}" font-family="{FONT}" font-size="13" font-weight="bold" fill="{TEXT}">{esc(title)}</text>',
    ]
    if right_badge:
        elems.append(pill(x + w - 156, y + 9, 142, 24, right_badge, EMERALD, fill=EMERALD_BG, stroke=EMERALD, dot=True))
    return "\n".join(elems)


def phone_frame(x: float, y: float, w: float, h: float, title: str = "Pixel 9 Pro") -> str:
    elems = [
        rect(x, y, w, h, r=30, fill="#0D1320", stroke="#334155", sw=2),
        rect(x + 10, y + 10, w - 20, h - 20, r=22, fill=BG, stroke=BORDER, sw=1),
        # Status notch / pill
        rect(x + w / 2 - 36, y + 18, 72, 14, r=7, fill="#1E293B", stroke="none", sw=0),
        f'<text x="{x + 24}" y="{y + 30}" font-family="{MONO}" font-size="10.5" fill="{MUTED}">9:41</text>',
        f'<text x="{x + w - 24}" y="{y + 30}" text-anchor="end" font-family="{MONO}" font-size="10.5" fill="{EMERALD}">5G • 88%</text>',
        f'<text x="{x + 24}" y="{y + 58}" font-family="{FONT}" font-size="14" font-weight="bold" fill="{TEXT}">{esc(title)}</text>',
    ]
    return "\n".join(elems)


def progress_bar(x: float, y: float, w: float, h: float, pct: float, fill: str = SKY) -> str:
    fw = max(h, w * max(0.0, min(1.0, pct)))
    return "\n".join([
        rect(x, y, w, h, r=h / 2, fill="#1E293B", stroke="none", sw=0),
        rect(x, y, fw, h, r=h / 2, fill=fill, stroke="none", sw=0),
    ])


def toggle_switch(x: float, y: float, on: bool) -> str:
    bg = EMERALD if on else "#334155"
    cx = x + 31 if on else x + 13
    return "\n".join([
        rect(x, y, 44, 24, r=12, fill=bg, stroke="none", sw=0),
        f'<circle cx="{cx}" cy="{y + 12}" r="9" fill="#FFFFFF"/>',
    ])


def arc_path(cx: float, cy: float, r: float, start_deg: float, end_deg: float) -> str:
    s = math.radians(start_deg)
    e = math.radians(end_deg)
    x1, y1 = cx + r * math.cos(s), cy + r * math.sin(s)
    x2, y2 = cx + r * math.cos(e), cy + r * math.sin(e)
    large = 1 if abs(end_deg - start_deg) > 180 else 0
    return f"M {x1:.1f} {y1:.1f} A {r:.1f} {r:.1f} 0 {large} 1 {x2:.1f} {y2:.1f}"


# ---------------------------------------------------------------------------
# 20 Feature Showcase Builders
# ---------------------------------------------------------------------------

def render_01_virtual_webcam() -> str:
    p = svg_header("FEATURE 01 • CAMERA", "Native macOS Virtual Webcam (CMIO System Extension)",
                   "Use your Android 1080p hardware H.264 camera directly in Zoom, Meet, Teams & OBS — zero extra drivers.", SKY)
    p.append(mac_window(48, 122, 820, 526, "Video Call — Camera Source Picker", "1080p • 30 fps"))
    # Video feed canvas
    p.append(rect(72, 184, 520, 354, r=14, fill="url(#camFeed)", stroke=BORDER_HI, sw=1))
    # Subtle portrait silhouette & lighting vignette inside live feed
    p.append(f'<circle cx="332" cy="306" r="54" fill="{SKY}" fill-opacity="0.24" stroke="{SKY}" stroke-width="1.5"/>')
    p.append(f'<path d="M 228 480 C 234 404 282 374 332 374 C 382 374 430 404 436 480 Z" fill="{SKY}" fill-opacity="0.18" stroke="{SKY}" stroke-width="1.5"/>')
    p.append(pill(88, 200, 214, 28, "LIVE • DroidLink Virtual Camera", EMERALD, fill=BG, stroke=EMERALD, dot=True))
    p.append(pill(450, 200, 126, 28, "H.264 • 4.8 Mbps", SKY, fill=BG, stroke=BORDER_HI))
    # Video call controls bar
    p.append(rect(166, 482, 332, 42, r=21, fill=BG, stroke=BORDER_HI, sw=1, opacity=0.92))
    for idx, (lbl, col) in enumerate([("Mic On", EMERALD), ("Cam On", SKY), ("Share", MUTED), ("Leave", CRIMSON)]):
        p.append(pill(176 + idx * 80, 490, 72, 26, lbl, col, fill=CARD_HI, stroke=BORDER))

    # Right Camera Dropdown Picker inside macOS window
    p.append(rect(612, 184, 236, 250, r=14, fill=CARD_HI, stroke=SKY, sw=1.2))
    p.append(f'<text x="628" y="212" font-family="{FONT}" font-size="13" font-weight="bold" fill="{TEXT}">Select Camera</text>')
    cams = [
        ("DroidLink Virtual Camera", "CMIO Extension • 1080p", True),
        ("FaceTime HD Camera", "Built-in • 720p", False),
        ("Desk Studio USB Cam", "Disconnected", False),
    ]
    for i, (name, sub, active) in enumerate(cams):
        cy = 228 + i * 64
        p.append(rect(624, cy, 212, 54, r=10, fill=SKY_BG if active else CARD, stroke=SKY if active else BORDER, sw=1))
        p.append(f'<circle cx="642" cy="{cy + 27}" r="6" fill="{EMERALD if active else DIM}"/>')
        p.append(f'<text x="658" y="{cy + 24}" font-family="{FONT}" font-size="12" font-weight="bold" fill="{TEXT}">{esc(name)}</text>')
        p.append(f'<text x="658" y="{cy + 41}" font-family="{FONT}" font-size="10.5" fill="{SKY if active else MUTED}">{esc(sub)}</text>')

    # Hardware Telemetry Box
    p.append(rect(612, 448, 236, 90, r=14, fill=CARD_HI, stroke=BORDER, sw=1))
    p.append(f'<text x="628" y="472" font-family="{FONT}" font-size="12" font-weight="bold" fill="{TEXT}">Zero-Copy Shared IPC</text>')
    p.append(f'<text x="628" y="494" font-family="{MONO}" font-size="11" fill="{EMERALD}">VTDecompressionSession OK</text>')
    p.append(f'<text x="628" y="514" font-family="{MONO}" font-size="11" fill="{MUTED}">Glass-to-glass: 24 ms</text>')

    # Phone controller on right
    p.append(phone_frame(906, 122, 326, 526, "Webcam Controller"))
    p.append(rect(928, 198, 282, 168, r=14, fill="url(#camFeed)", stroke=EMERALD, sw=1.2))
    p.append(pill(942, 212, 120, 24, "REAR • 1080p", EMERALD, fill=BG, stroke=EMERALD, dot=True))
    p.append(f'<text x="1069" y="294" text-anchor="middle" font-family="{MONO}" font-size="13" fill="{TEXT}">CameraX MediaCodec</text>')
    p.append(f'<text x="1069" y="316" text-anchor="middle" font-family="{MONO}" font-size="11" fill="{MUTED}">NV12 -> H.264 Annex-B</text>')
    for i, (k, v, col) in enumerate([("Resolution", "1080p FHD", SKY), ("Orientation", "Landscape 0°", TEXT), ("LED Torch", "Off", MUTED), ("Virtual Mic", "48 kHz Active", EMERALD)]):
        ry = 384 + i * 44
        p.append(rect(928, ry, 282, 36, r=10, fill=CARD, stroke=BORDER, sw=1))
        p.append(f'<text x="942" y="{ry + 23}" font-family="{FONT}" font-size="12" fill="{MUTED}">{k}</text>')
        p.append(f'<text x="1196" y="{ry + 23}" text-anchor="end" font-family="{MONO}" font-size="12" font-weight="bold" fill="{col}">{v}</text>')
    p.append(pill(928, 574, 282, 40, "Stop Streaming to Mac", CRIMSON, fill=CRIMSON_BG, stroke=CRIMSON))
    return svg_footer(p, "CoreMediaIO Camera Extension (com.droidlink.macos.camera-extension) + Android CameraX H.264 encoder")


def render_02_ble_chipkao() -> str:
    p = svg_header("FEATURE 02 • PROXIMITY", "BLE Proximity \"Chipkao-Transfer\" Near-Field Handoff",
                   "Bring your phone within 30 cm of your Mac to pop an instant AirDrop-style 1-tap mTLS Wi-Fi handoff pill.", EMERALD)
    # Main radar canvas card
    p.append(rect(48, 122, 1184, 526, r=20, fill=CARD, stroke=BORDER_HI, sw=1.2))
    # Concentric radar rings centered at 640, 360
    for r, op in [(230, 0.25), (170, 0.42), (112, 0.65), (56, 0.9)]:
        p.append(f'<circle cx="640" cy="348" r="{r}" fill="none" stroke="{EMERALD}" stroke-opacity="{op}" stroke-width="1.5" stroke-dasharray="6 5"/>')
    p.append(f'<circle cx="640" cy="348" r="112" fill="{EMERALD}" fill-opacity="0.07"/>')
    # Signal arc between phone (left) and Mac (right)
    p.append(f'<line x1="398" y1="348" x2="882" y2="348" stroke="url(#barGrad)" stroke-width="3" stroke-dasharray="10 6"/>')

    # Phone card left
    p.append(phone_frame(118, 166, 266, 424, "Pixel 9 Pro"))
    p.append(rect(140, 244, 222, 110, r=14, fill=CARD_HI, stroke=SKY, sw=1))
    p.append(f'<text x="156" y="272" font-family="{FONT}" font-size="13" font-weight="bold" fill="{TEXT}">Selected Payload</text>')
    p.append(f'<text x="156" y="296" font-family="{MONO}" font-size="11.5" fill="{SKY}">IMG_4029_RAW.dng</text>')
    p.append(f'<text x="156" y="318" font-family="{FONT}" font-size="11" fill="{MUTED}">42.8 MB • Ready for Wi-Fi handoff</text>')
    p.append(rect(140, 374, 222, 86, r=14, fill=EMERALD_BG, stroke=EMERALD, sw=1.2))
    p.append(f'<text x="156" y="402" font-family="{FONT}" font-size="13" font-weight="bold" fill="{EMERALD}">Chipkao-Transfer Ready</text>')
    p.append(f'<text x="156" y="424" font-family="{MONO}" font-size="11.5" fill="{TEXT}">RSSI: -46 dBm (0.3m)</text>')
    p.append(pill(156, 434, 190, 20, "1-Tap Send via mTLS Wi-Fi", BG, fill=EMERALD, stroke=EMERALD))

    # Center floating pill card
    p.append(rect(470, 294, 340, 108, r=24, fill="#0D1726", stroke=EMERALD, sw=2))
    p.append(pill(554, 308, 172, 24, "0.3m • -46 dBm Sustained", EMERALD, fill=EMERALD_BG, stroke=EMERALD, dot=True))
    p.append(f'<text x="640" y="357" text-anchor="middle" font-family="{FONT}" font-size="16" font-weight="bold" fill="{TEXT}">Chipkao-Transfer: Ready</text>')
    p.append(f'<text x="640" y="382" text-anchor="middle" font-family="{FONT}" font-size="12.5" fill="{SKY}">Tap to Send • Rotating 15-min HMAC Token</text>')

    # MacBook card right
    p.append(mac_window(896, 178, 296, 398, "Home MacBook Pro", "BLE Active"))
    p.append(rect(916, 244, 256, 130, r=14, fill=CARD_HI, stroke=BORDER_HI, sw=1))
    p.append(f'<text x="932" y="270" font-family="{FONT}" font-size="13" font-weight="bold" fill="{TEXT}">Verified Peer Beacon</text>')
    p.append(f'<text x="932" y="294" font-family="{MONO}" font-size="11" fill="{EMERALD}">HMAC-SHA256 Window Match</text>')
    p.append(f'<text x="932" y="316" font-family="{MONO}" font-size="11" fill="{MUTED}">EMA Filter: α = 0.35</text>')
    p.append(f'<text x="932" y="338" font-family="{MONO}" font-size="11" fill="{MUTED}">Hold: 1.5s &gt; -52 dBm</text>')
    p.append(f'<text x="932" y="360" font-family="{MONO}" font-size="11" fill="{SKY}">Handoff: mTLS TCP :47922</text>')
    p.append(pill(916, 404, 256, 38, "Accept Handoff (42.8 MB)", BG, fill=EMERALD, stroke=EMERALD))
    p.append(pill(916, 456, 256, 34, "Zero-Location BLE • Android 12+", MUTED, fill=CARD, stroke=BORDER))
    return svg_footer(p, "CoreBluetooth + Android BLE Advertiser/Scanner with 15-minute HMAC-SHA256 rotating beacons (no MAC tracking)")


def render_03_parallel_transfer() -> str:
    p = svg_header("FEATURE 03 • TRANSFERS", "6-Stream Parallel Chunked Transfer Engine",
                   "Saturates Wi-Fi 6 / USB-C with 4–6 concurrent mTLS TCP streams, 2–4 MB chunks, per-chunk SHA-256 & instant Resume.", SKY)
    p.append(mac_window(48, 122, 1184, 526, "DroidLink — Parallel Multi-Stream Transfer Engine", "SHA-256 Verified"))
    # Active transfer summary card
    p.append(rect(74, 184, 720, 438, r=16, fill=CARD_HI, stroke=BORDER_HI, sw=1))
    p.append(f'<text x="96" y="218" font-family="{FONT}" font-size="18" font-weight="bold" fill="{TEXT}">Studio_Project_4K_Master.mov</text>')
    p.append(f'<text x="96" y="242" font-family="{MONO}" font-size="12.5" fill="{MUTED}">3.84 GB / 4.80 GB (80%) • 6 Parallel mTLS Streams • 4 MB Chunks</text>')
    p.append(pill(632, 198, 144, 28, "148.6 MB/s • 6s", EMERALD, fill=EMERALD_BG, stroke=EMERALD, dot=True))
    p.append(progress_bar(96, 260, 676, 12, 0.80, "url(#barGrad)"))

    # Individual 6 streams
    streams = [
        ("Stream 1", "Chunk #184 • SHA-256 OK", 0.92, EMERALD, "26.1 MB/s"),
        ("Stream 2", "Chunk #185 • SHA-256 OK", 0.84, SKY, "25.4 MB/s"),
        ("Stream 3", "Chunk #186 • SHA-256 OK", 0.78, EMERALD, "24.8 MB/s"),
        ("Stream 4", "Chunk #187 • Streaming", 0.71, SKY, "23.9 MB/s"),
        ("Stream 5", "Chunk #188 • SHA-256 OK", 0.88, EMERALD, "25.2 MB/s"),
        ("Stream 6", "Chunk #189 • Streaming", 0.66, SKY, "23.2 MB/s"),
    ]
    for i, (sname, cinfo, prog, col, spd) in enumerate(streams):
        sy = 294 + i * 44
        p.append(f'<text x="96" y="{sy + 14}" font-family="{MONO}" font-size="12" font-weight="bold" fill="{TEXT}">{sname}</text>')
        p.append(progress_bar(174, sy + 4, 340, 12, prog, col))
        p.append(f'<text x="528" y="{sy + 14}" font-family="{MONO}" font-size="11" fill="{col}">{cinfo}</text>')
        p.append(f'<text x="772" y="{sy + 14}" text-anchor="end" font-family="{MONO}" font-size="11" fill="{MUTED}">{spd}</text>')

    # Controls row
    p.append(pill(96, 566, 126, 36, "Pause All", AMBER, fill=AMBER_BG, stroke=AMBER))
    p.append(pill(234, 566, 152, 36, "Resume Bitmap", SKY, fill=SKY_BG, stroke=SKY))
    p.append(pill(398, 566, 198, 36, "192 / 240 Chunks Verified", EMERALD, fill=EMERALD_BG, stroke=EMERALD))

    # Right History Panel (SQLite / Room)
    p.append(rect(814, 184, 392, 438, r=16, fill=CARD_HI, stroke=BORDER_HI, sw=1))
    p.append(f'<text x="834" y="216" font-family="{FONT}" font-size="15" font-weight="bold" fill="{TEXT}">Transfer History (SQLite / Room)</text>')
    p.append(rect(834, 232, 352, 34, r=10, fill=BG, stroke=BORDER, sw=1))
    p.append(f'<text x="850" y="254" font-family="{FONT}" font-size="12" fill="{DIM}">Search files, Macs, or status…</text>')
    hist = [
        ("Design_Deck_v2.5.pdf", "48.2 MB • Completed • SHA-256", EMERALD),
        ("RAW_Photos_Trip.zip", "1.92 GB • Completed • 132 MB/s", EMERALD),
        ("Voice_Memo_Mix.wav", "214 MB • Paused at 64% (Resume)", AMBER),
        ("Android_Build_250.apk", "28.4 MB • Completed • USB ADB", SKY),
    ]
    for i, (fn, meta, col) in enumerate(hist):
        hy = 282 + i * 80
        p.append(rect(834, hy, 352, 68, r=12, fill=CARD, stroke=BORDER, sw=1))
        p.append(f'<text x="850" y="{hy + 26}" font-family="{FONT}" font-size="13" font-weight="bold" fill="{TEXT}">{esc(fn)}</text>')
        p.append(f'<text x="850" y="{hy + 48}" font-family="{MONO}" font-size="11" fill="{col}">{esc(meta)}</text>')
    return svg_footer(p, "DroidLinkCore ParallelChunkedTransferClient + macOS SQLite3 / Android Room resumable chunk bitmap store")


def render_04_notification_filter() -> str:
    p = svg_header("FEATURE 04 • NOTIFICATIONS", "Per-App Notification Filter & Allowlist",
                   "Choose exactly which Android apps mirror to macOS — keep WhatsApp, Slack & Telegram, silence promo spam.", SKY)
    p.append(mac_window(120, 122, 1040, 526, "Settings — Per-App Notification Mirroring Filter", "Live Sync"))
    p.append(rect(146, 184, 988, 44, r=12, fill=CARD_HI, stroke=BORDER, sw=1))
    p.append(f'<text x="166" y="211" font-family="{FONT}" font-size="13" fill="{MUTED}">Filter Android apps mirrored over mTLS • Changes sync instantaneously via notification_filter_update</text>')
    apps = [
        ("WhatsApp", "com.whatsapp", "Inline Reply + Mark Read enabled", True, EMERALD),
        ("Slack", "com.Slack", "Workspace alerts + Thread Reply", True, SKY),
        ("Telegram", "org.telegram.messenger", "Direct & Group messages mirrored", True, SKY),
        ("Gmail", "com.google.android.gm", "Archive & Mark as Read actions", True, EMERALD),
        ("PromoMart Deals", "com.promomart.shop", "Blocked from mirroring to Mac", False, CRIMSON),
        ("Game Alerts Hub", "com.arcade.push", "Blocked from mirroring to Mac", False, CRIMSON),
    ]
    for i, (name, pkg, desc, on, col) in enumerate(apps):
        col_idx = i % 2
        row_idx = i // 2
        ax = 146 + col_idx * 504
        ay = 246 + row_idx * 124
        p.append(rect(ax, ay, 484, 108, r=14, fill=CARD_HI, stroke=col if on else BORDER, sw=1))
        p.append(f'<circle cx="{ax + 34}" cy="{ay + 54}" r="20" fill="{col}" fill-opacity="0.18" stroke="{col}" stroke-width="1.2"/>')
        p.append(f'<text x="{ax + 34}" y="{ay + 59}" text-anchor="middle" font-family="{FONT}" font-size="14" font-weight="bold" fill="{col}">{name[0]}</text>')
        p.append(f'<text x="{ax + 68}" y="{ay + 40}" font-family="{FONT}" font-size="15" font-weight="bold" fill="{TEXT}">{esc(name)}</text>')
        p.append(f'<text x="{ax + 68}" y="{ay + 60}" font-family="{MONO}" font-size="11" fill="{DIM}">{esc(pkg)}</text>')
        p.append(f'<text x="{ax + 68}" y="{ay + 82}" font-family="{FONT}" font-size="11.5" fill="{MUTED}">{esc(desc)}</text>')
        p.append(toggle_switch(ax + 422, ay + 40, on))
    return svg_footer(p, "Play-compliant <queries> launcher visibility + bidirectional JSON allowlist persistence")


def render_05_mac_dialer() -> str:
    p = svg_header("FEATURE 05 • CALLING", "macOS T9 Dialer & Paginated Synced Call Log",
                   "Place calls from your Mac through your Android SIM with optional phone confirmation and synced Incoming/Outgoing/Missed history.", EMERALD)
    p.append(mac_window(68, 122, 1144, 526, "DroidLink — Dialer & Call History", "SIM Connected"))
    # Left T9 Dialpad
    p.append(rect(96, 184, 380, 438, r=16, fill=CARD_HI, stroke=BORDER_HI, sw=1))
    p.append(rect(120, 206, 332, 48, r=12, fill=BG, stroke=SKY, sw=1.2))
    p.append(f'<text x="286" y="238" text-anchor="middle" font-family="{MONO}" font-size="22" font-weight="bold" fill="{TEXT}">+1 (415) 890-4210</text>')
    keys = [
        [("1", ""), ("2", "ABC"), ("3", "DEF")],
        [("4", "GHI"), ("5", "JKL"), ("6", "MNO")],
        [("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ")],
        [("*", ""), ("0", "+"), ("#", "")],
    ]
    for r_i, row in enumerate(keys):
        for c_i, (d, sub) in enumerate(row):
            kx = 122 + c_i * 112
            ky = 272 + r_i * 68
            p.append(rect(kx, ky, 100, 56, r=12, fill=CARD, stroke=BORDER_HI, sw=1))
            p.append(f'<text x="{kx + 50}" y="{ky + 29}" text-anchor="middle" font-family="{FONT}" font-size="19" font-weight="bold" fill="{TEXT}">{d}</text>')
            if sub:
                p.append(f'<text x="{kx + 50}" y="{ky + 46}" text-anchor="middle" font-family="{MONO}" font-size="9.5" fill="{MUTED}">{sub}</text>')
    p.append(pill(122, 558, 330, 44, "Call from Pixel 9 Pro", BG, fill=EMERALD, stroke=EMERALD))

    # Right Synced Call Log
    p.append(rect(500, 184, 684, 438, r=16, fill=CARD_HI, stroke=BORDER_HI, sw=1))
    p.append(f'<text x="524" y="218" font-family="{FONT}" font-size="16" font-weight="bold" fill="{TEXT}">Synced Call History</text>')
    p.append(pill(998, 198, 162, 28, "Auto-Synced • 40 rows", SKY, fill=SKY_BG, stroke=SKY))
    calls = [
        ("Aarav Sharma", "+91 98201 44210", "Incoming • 4m 18s", "2 min ago", EMERALD),
        ("Design Studio Desk", "+1 (415) 890-4210", "Outgoing • 12m 04s", "41 min ago", SKY),
        ("Mom", "+91 98110 22019", "Missed Call", "Today, 11:15 AM", CRIMSON),
        ("Priya Nair", "+1 (650) 412-9088", "Incoming • 2m 49s", "Yesterday", EMERALD),
        ("Cloud Ops On-Call", "+1 (800) 555-0194", "Missed Call", "Yesterday", CRIMSON),
    ]
    for i, (who, num, kind, ts, col) in enumerate(calls):
        cy = 244 + i * 72
        p.append(rect(522, cy, 640, 60, r=12, fill=CARD, stroke=BORDER, sw=1))
        p.append(f'<circle cx="550" cy="{cy + 30}" r="14" fill="{col}" fill-opacity="0.18"/>')
        p.append(f'<circle cx="550" cy="{cy + 30}" r="5" fill="{col}"/>')
        p.append(f'<text x="578" y="{cy + 26}" font-family="{FONT}" font-size="14" font-weight="bold" fill="{TEXT}">{esc(who)}</text>')
        p.append(f'<text x="578" y="{cy + 46}" font-family="{MONO}" font-size="11" fill="{MUTED}">{esc(num)}  •  {esc(kind)}</text>')
        p.append(f'<text x="1048" y="{cy + 34}" text-anchor="end" font-family="{FONT}" font-size="11.5" fill="{DIM}">{esc(ts)}</text>')
        p.append(pill(1066, cy + 16, 82, 28, "Call", EMERALD, fill=EMERALD_BG, stroke=EMERALD))
    return svg_footer(p, "macOS MacDialerAndCallHistoryView + Android TelecomManager / CallLog pagination over Protocol v2")


def render_06_wireless_trackpad() -> str:
    p = svg_header("FEATURE 06 • INPUT", "Wireless Precision Trackpad & macOS Keyboard",
                   "Turn your phone into a sub-15ms multi-touch macOS trackpad with pinch-to-zoom, 2-finger scroll & Cmd shortcut bar.", SKY)
    # Landscape Android phone displaying precision trackpad
    p.append(rect(96, 134, 1088, 502, r=36, fill="#0D1422", stroke="#334155", sw=2.2))
    p.append(rect(118, 152, 1044, 466, r=24, fill=BG, stroke=BORDER, sw=1))
    # Top bar inside trackpad
    p.append(f'<text x="144" y="186" font-family="{FONT}" font-size="15" font-weight="bold" fill="{TEXT}">Trackpad -> Home MacBook Pro</text>')
    p.append(pill(430, 166, 154, 26, "Latency: 8.4 ms", EMERALD, fill=EMERALD_BG, stroke=EMERALD, dot=True))
    p.append(pill(1018, 166, 122, 26, "Keyboard", SKY, fill=SKY_BG, stroke=SKY))

    # macOS Shortcut Bar
    shortcuts = ["Cmd+C", "Cmd+V", "Cmd+Tab", "Cmd+Space", "Cmd+W", "Esc", "Vol -", "Vol +"]
    for i, sc in enumerate(shortcuts):
        sx = 144 + i * 124
        col = SKY if i < 3 else TEXT
        p.append(rect(sx, 206, 114, 38, r=10, fill=CARD_HI, stroke=SKY if i < 3 else BORDER_HI, sw=1))
        p.append(f'<text x="{sx + 57}" y="230" text-anchor="middle" font-family="{MONO}" font-size="12.5" font-weight="bold" fill="{col}">{sc}</text>')

    # Precision Touch Surface with subtle grid & touch ripple
    p.append(rect(144, 260, 992, 272, r=18, fill=CARD, stroke=BORDER_HI, sw=1.2))
    for gx in range(200, 1120, 64):
        p.append(f'<line x1="{gx}" y1="260" x2="{gx}" y2="532" stroke="{BORDER}" stroke-width="0.7" stroke-opacity="0.5"/>')
    for gy in range(304, 530, 56):
        p.append(f'<line x1="144" y1="{gy}" x2="1136" y2="{gy}" stroke="{BORDER}" stroke-width="0.7" stroke-opacity="0.5"/>')
    # Dual-finger gesture indicator
    p.append(f'<circle cx="585" cy="396" r="56" fill="{SKY}" fill-opacity="0.10" stroke="{SKY}" stroke-width="1.5"/>')
    p.append(f'<circle cx="585" cy="396" r="18" fill="{SKY}" fill-opacity="0.35"/>')
    p.append(f'<circle cx="668" cy="378" r="44" fill="{EMERALD}" fill-opacity="0.10" stroke="{EMERALD}" stroke-width="1.5"/>')
    p.append(f'<circle cx="668" cy="378" r="16" fill="{EMERALD}" fill-opacity="0.35"/>')
    p.append(f'<text x="640" y="492" text-anchor="middle" font-family="{FONT}" font-size="13" fill="{MUTED}">1-Finger Move / Tap • 2-Finger Scroll &amp; Right-Click • Pinch Zoom • 3-Finger Mission Control</text>')

    # Bottom Left / Right Click Hardware-Style Buttons
    p.append(rect(144, 546, 488, 52, r=12, fill=CARD_HI, stroke=BORDER_HI, sw=1))
    p.append(f'<text x="388" y="577" text-anchor="middle" font-family="{FONT}" font-size="13.5" font-weight="bold" fill="{TEXT}">Left Click</text>')
    p.append(rect(648, 546, 488, 52, r=12, fill=CARD_HI, stroke=BORDER_HI, sw=1))
    p.append(f'<text x="892" y="577" text-anchor="middle" font-family="{FONT}" font-size="13.5" font-weight="bold" fill="{TEXT}">Right Click</text>')
    return svg_footer(p, "60 Hz coalesced pointer batches + macOS CGEventPost Accessibility cursor & keyboard injector")


def render_07_android_widget() -> str:
    p = svg_header("FEATURE 07 • WIDGET", "Android Material You Home-Screen Glance Widget",
                   "1-tap Send File, Push Clipboard, Find My Mac & live Mac battery status right on your Android home screen.", EMERALD)
    # Phone Home Screen centered + feature callouts on left & right
    p.append(phone_frame(448, 118, 384, 536, "Home Screen"))
    # Android clock & date
    p.append(f'<text x="640" y="218" text-anchor="middle" font-family="{FONT}" font-size="42" font-weight="bold" fill="{TEXT}">09:41</text>')
    p.append(f'<text x="640" y="242" text-anchor="middle" font-family="{FONT}" font-size="13" fill="{MUTED}">Sun, Dec 13 • 22°C Clear</text>')
    # DroidLink Glance Widget Card (4x2)
    p.append(rect(476, 268, 328, 196, r=24, fill=CARD, stroke=SKY, sw=1.6))
    p.append(f'<circle cx="502" cy="298" r="5.5" fill="{EMERALD}"/>')
    p.append(f'<text x="516" y="303" font-family="{FONT}" font-size="14" font-weight="bold" fill="{TEXT}">Home MacBook Pro</text>')
    p.append(pill(694, 285, 94, 24, "Mac 89%", EMERALD, fill=EMERALD_BG, stroke=EMERALD))
    p.append(f'<text x="496" y="328" font-family="{MONO}" font-size="11" fill="{MUTED}">Wi-Fi 5GHz • mTLS • 6 ms RTT</text>')
    # 3 Widget Quick Action Tiles
    tiles = [("Send File", SKY, SKY_BG), ("Push Clip", EMERALD, EMERALD_BG), ("Ring Mac", AMBER, AMBER_BG)]
    for i, (tl, col, bg) in enumerate(tiles):
        tx = 494 + i * 100
        p.append(rect(tx, 348, 90, 96, r=16, fill=bg, stroke=col, sw=1.2))
        p.append(f'<circle cx="{tx + 45}" cy="382" r="16" fill="{col}" fill-opacity="0.22"/>')
        p.append(f'<text x="{tx + 45}" y="424" text-anchor="middle" font-family="{FONT}" font-size="11.5" font-weight="bold" fill="{TEXT}">{tl}</text>')
    # Dock icons below widget
    for i, col in enumerate([SKY, EMERALD, PURPLE, AMBER]):
        p.append(rect(496 + i * 76, 566, 54, 54, r=16, fill=CARD_HI, stroke=BORDER_HI, sw=1))
        p.append(f'<circle cx="{523 + i * 76}" cy="593" r="14" fill="{col}" fill-opacity="0.4"/>')

    # Side callout cards
    left_cards = [
        ("Zero-Open File Send", "Launches system picker directly into active Mac mTLS tunnel.", SKY),
        ("Instant Clipboard Push", "Bypasses app navigation to sync text or links in 1 tap.", EMERALD),
    ]
    for i, (t, d, col) in enumerate(left_cards):
        cy = 240 + i * 136
        p.append(rect(64, cy, 344, 112, r=16, fill=CARD, stroke=BORDER_HI, sw=1))
        p.append(pill(84, cy + 16, 160, 24, t, col, fill=CARD_HI, stroke=col))
        p.append(f'<text x="84" y="{cy + 68}" font-family="{FONT}" font-size="12.5" fill="{MUTED}">{esc(d[:44])}</text>')
        p.append(f'<text x="84" y="{cy + 88}" font-family="{FONT}" font-size="12.5" fill="{MUTED}">{esc(d[44:])}</text>')

    right_cards = [
        ("Ring My Mac Trigger", "Overrides muted macOS speakers with a full-screen chime.", AMBER),
        ("Dynamic Battery Ring", "Refreshes automatically via DroidLinkWidgetStateStore.", EMERALD),
    ]
    for i, (t, d, col) in enumerate(right_cards):
        cy = 240 + i * 136
        p.append(rect(872, cy, 344, 112, r=16, fill=CARD, stroke=BORDER_HI, sw=1))
        p.append(pill(892, cy + 16, 174, 24, t, col, fill=CARD_HI, stroke=col))
        p.append(f'<text x="892" y="{cy + 68}" font-family="{FONT}" font-size="12.5" fill="{MUTED}">{esc(d[:44])}</text>')
        p.append(f'<text x="892" y="{cy + 88}" font-family="{FONT}" font-size="12.5" fill="{MUTED}">{esc(d[44:])}</text>')
    return svg_footer(p, "Jetpack Glance Material 3 AppWidget (DroidLinkGlanceWidgetReceiver) with persistent SharedPreferences state")


def render_08_dnd_focus_sync() -> str:
    p = svg_header("FEATURE 08 • FOCUS SYNC", "Bidirectional macOS Focus <-> Android Do Not Disturb",
                   "Enable Focus on Mac or DND on Android and both devices mirror silence instantaneously with loop suppression.", PURPLE)
    p.append(rect(48, 126, 1184, 520, r=20, fill=CARD, stroke=BORDER_HI, sw=1.2))
    # Left Mac Focus Card
    p.append(rect(90, 174, 412, 342, r=18, fill=CARD_HI, stroke=PURPLE, sw=1.4))
    p.append(pill(114, 198, 152, 28, "macOS Focus Mode", PURPLE, fill="#1E1838", stroke=PURPLE, dot=True))
    p.append(f'<text x="114" y="264" font-family="{FONT}" font-size="24" font-weight="bold" fill="{TEXT}">Do Not Disturb</text>')
    p.append(f'<text x="114" y="292" font-family="{FONT}" font-size="13.5" fill="{EMERALD}">Active • Silencing Desktop Banners</text>')
    p.append(rect(114, 326, 364, 72, r=12, fill=CARD, stroke=BORDER, sw=1))
    p.append(f'<text x="132" y="354" font-family="{MONO}" font-size="11.5" fill="{SKY}">Shortcuts Bridge: DroidLink Focus On</text>')
    p.append(f'<text x="132" y="378" font-family="{FONT}" font-size="11.5" fill="{MUTED}">Echo suppression cooldown: 2.0s active</text>')
    p.append(rect(114, 418, 364, 72, r=12, fill=CARD, stroke=BORDER, sw=1))
    p.append(f'<text x="132" y="446" font-family="{FONT}" font-size="13" font-weight="bold" fill="{TEXT}">Sync Direction</text>')
    p.append(pill(302, 434, 160, 28, "Bidirectional <->", SKY, fill=SKY_BG, stroke=SKY))

    # Center Mirror Bridge
    p.append(f'<line x1="504" y1="345" x2="776" y2="345" stroke="{PURPLE}" stroke-width="3" stroke-dasharray="8 6"/>')
    p.append(rect(536, 294, 208, 102, r=20, fill="#16132B", stroke=PURPLE, sw=1.8))
    p.append(f'<text x="640" y="334" text-anchor="middle" font-family="{FONT}" font-size="15" font-weight="bold" fill="{TEXT}">MIRRORED</text>')
    p.append(f'<text x="640" y="360" text-anchor="middle" font-family="{MONO}" font-size="11.5" fill="{PURPLE}">dnd_state / dnd_set</text>')
    p.append(f'<text x="640" y="382" text-anchor="middle" font-family="{MONO}" font-size="11" fill="{EMERALD}">4 ms mTLS sync</text>')

    # Right Android DND Card
    p.append(rect(778, 174, 412, 342, r=18, fill=CARD_HI, stroke=EMERALD, sw=1.4))
    p.append(pill(802, 198, 176, 28, "Android NotificationPolicy", EMERALD, fill=EMERALD_BG, stroke=EMERALD, dot=True))
    p.append(f'<text x="802" y="264" font-family="{FONT}" font-size="24" font-weight="bold" fill="{TEXT}">Do Not Disturb ON</text>')
    p.append(f'<text x="802" y="292" font-family="{FONT}" font-size="13.5" fill="{EMERALD}">INTERRUPTION_FILTER_PRIORITY</text>')
    p.append(rect(802, 326, 364, 72, r=12, fill=CARD, stroke=BORDER, sw=1))
    p.append(f'<text x="820" y="354" font-family="{FONT}" font-size="12.5" font-weight="bold" fill="{TEXT}">Access Policy Granted</text>')
    p.append(f'<text x="820" y="378" font-family="{MONO}" font-size="11" fill="{MUTED}">ACTION_INTERRUPTION_FILTER_CHANGED</text>')
    p.append(rect(802, 418, 364, 72, r=12, fill=CARD, stroke=BORDER, sw=1))
    p.append(f'<text x="820" y="446" font-family="{FONT}" font-size="12.5" fill="{MUTED}">Alarms &amp; Starred Contacts Allowed</text>')
    p.append(toggle_switch(1108, 442, True))

    # Bottom Mode Pills
    modes = [("Bidirectional (Phone <-> Mac)", True), ("Phone -> Mac Only", False), ("Mac -> Phone Only", False), ("Off", False)]
    for i, (m, active) in enumerate(modes):
        mx = 152 + i * 248
        p.append(pill(mx, 558, 228, 36, m, SKY if active else MUTED, fill=SKY_BG if active else CARD_HI, stroke=SKY if active else BORDER))
    return svg_footer(p, "SystemSyncModule bidirectional Focus <-> DND mirror with 2-second loop suppression guard")


def render_09_reverse_audio() -> str:
    p = svg_header("FEATURE 09 • AUDIO", "Reverse Audio Streaming (Mac System Audio -> Phone)",
                   "Listen to your Mac's audio wirelessly through your Android phone speaker, wired headset, or Bluetooth earphones.", SKY)
    p.append(mac_window(48, 122, 680, 526, "macOS ScreenCaptureKit System Audio Capture", "48 kHz Stereo"))
    p.append(rect(74, 184, 628, 198, r=16, fill=CARD_HI, stroke=SKY, sw=1.2))
    p.append(f'<text x="96" y="218" font-family="{FONT}" font-size="16" font-weight="bold" fill="{TEXT}">Live System Audio Waveform</text>')
    p.append(pill(548, 196, 136, 26, "Jitter: 11.2 ms", EMERALD, fill=EMERALD_BG, stroke=EMERALD, dot=True))
    # Animated-style waveform bars
    heights = [26, 48, 72, 92, 64, 108, 84, 52, 96, 114, 76, 44, 88, 102, 68, 56, 94, 110, 72, 46, 82, 62, 40, 28]
    for i, h in enumerate(heights):
        bx = 104 + i * 24
        by = 306 - h / 2
        col = EMERALD if i % 3 == 0 else SKY
        p.append(rect(bx, by, 14, h, r=7, fill=col, stroke="none", sw=0, opacity=0.88))

    # Telemetry grid
    stats = [("Capture Engine", "ScreenCaptureKit"), ("Codec / Rate", "PCM16 • 48 kHz"), ("Bitrate", "1,536 kbps"), ("Packet Loss", "0.00%")]
    for i, (k, v) in enumerate(stats):
        sx = 74 + (i % 2) * 320
        sy = 404 + (i // 2) * 108
        p.append(rect(sx, sy, 308, 92, r=14, fill=CARD_HI, stroke=BORDER, sw=1))
        p.append(f'<text x="{sx + 20}" y="{sy + 34}" font-family="{FONT}" font-size="12" fill="{MUTED}">{k}</text>')
        p.append(f'<text x="{sx + 20}" y="{sy + 66}" font-family="{MONO}" font-size="17" font-weight="bold" fill="{TEXT}">{v}</text>')

    # Phone Audio Receiver
    p.append(phone_frame(764, 122, 468, 526, "Mac Audio Receiver"))
    p.append(rect(792, 200, 412, 132, r=16, fill=CARD_HI, stroke=EMERALD, sw=1.4))
    p.append(pill(812, 218, 176, 26, "STREAMING • LOW LATENCY", EMERALD, fill=EMERALD_BG, stroke=EMERALD, dot=True))
    p.append(f'<text x="812" y="274" font-family="{FONT}" font-size="19" font-weight="bold" fill="{TEXT}">AirPods Pro (Bluetooth)</text>')
    p.append(f'<text x="812" y="302" font-family="{MONO}" font-size="12" fill="{SKY}">AudioTrack PERFORMANCE_MODE_LOW_LATENCY</text>')

    # Volume slider
    p.append(rect(792, 352, 412, 84, r=16, fill=CARD_HI, stroke=BORDER, sw=1))
    p.append(f'<text x="812" y="382" font-family="{FONT}" font-size="13" font-weight="bold" fill="{TEXT}">Output Volume</text>')
    p.append(f'<text x="1184" y="382" text-anchor="end" font-family="{MONO}" font-size="13" fill="{EMERALD}">78%</text>')
    p.append(progress_bar(812, 400, 372, 10, 0.78, EMERALD))

    # Output Route chips
    p.append(f'<text x="796" y="468" font-family="{FONT}" font-size="13" font-weight="bold" fill="{MUTED}">Audio Output Route</text>')
    routes = [("Auto", False), ("Bluetooth", True), ("Speaker", False), ("Wired", False)]
    for i, (r_lbl, active) in enumerate(routes):
        rx = 792 + i * 104
        p.append(pill(rx, 484, 96, 34, r_lbl, SKY if active else MUTED, fill=SKY_BG if active else CARD, stroke=SKY if active else BORDER))
    p.append(pill(792, 558, 412, 44, "Stop Reverse Audio", CRIMSON, fill=CRIMSON_BG, stroke=CRIMSON))
    return svg_footer(p, "macOS ScreenCaptureKit SCStream -> mTLS UDP/TCP Audio -> Android AudioTrack Low-Latency Jitter Buffer")


def render_10_virtual_mic() -> str:
    p = svg_header("FEATURE 10 • VIRTUAL MIC", "Native macOS CoreAudio HAL Virtual Microphone",
                   "Appears natively as \"DroidLink Virtual Mic\" in macOS Sound Input — zero third-party drivers, no BlackHole required.", EMERALD)
    p.append(mac_window(78, 122, 1124, 526, "macOS System Settings — Sound > Input", "Zero BlackHole"))
    # Input device table
    p.append(rect(110, 186, 650, 326, r=16, fill=CARD_HI, stroke=BORDER_HI, sw=1))
    p.append(f'<text x="132" y="218" font-family="{FONT}" font-size="14" font-weight="bold" fill="{MUTED}">Select a device for sound input</text>')
    devs = [
        ("DroidLink Virtual Mic", "CoreAudio HAL Plug-In • 48 kHz Mono/Stereo", True),
        ("MacBook Pro Microphone", "Built-in • Internal Mic", False),
        ("Studio Display Mic", "USB Audio", False),
    ]
    for i, (name, sub, sel) in enumerate(devs):
        dy = 238 + i * 84
        p.append(rect(130, dy, 610, 70, r=12, fill=EMERALD_BG if sel else CARD, stroke=EMERALD if sel else BORDER, sw=1.4 if sel else 1))
        p.append(f'<circle cx="160" cy="{dy + 35}" r="8" fill="{EMERALD if sel else DIM}"/>')
        p.append(f'<text x="184" y="{dy + 31}" font-family="{FONT}" font-size="15" font-weight="bold" fill="{TEXT}">{esc(name)}</text>')
        p.append(f'<text x="184" y="{dy + 52}" font-family="{MONO}" font-size="11.5" fill="{EMERALD if sel else MUTED}">{esc(sub)}</text>')
        if sel:
            p.append(pill(626, dy + 22, 96, 26, "ACTIVE", EMERALD, fill=BG, stroke=EMERALD, dot=True))

    # Input Level VU Meter
    p.append(rect(110, 530, 650, 92, r=16, fill=CARD_HI, stroke=BORDER, sw=1))
    p.append(f'<text x="132" y="558" font-family="{FONT}" font-size="13" font-weight="bold" fill="{TEXT}">Live Input Level (Shared Ring Buffer IPC)</text>')
    for i in range(28):
        bx = 132 + i * 21.5
        lit = i < 20
        col = EMERALD if i < 15 else (AMBER if i < 22 else CRIMSON)
        p.append(rect(bx, 576, 15, 26, r=4, fill=col if lit else "#1E293B", stroke="none", sw=0))

    # Right architecture badge card
    p.append(rect(784, 186, 386, 436, r=16, fill=CARD_HI, stroke=SKY, sw=1.2))
    p.append(pill(808, 210, 214, 28, "AudioServerPlugIn (C11)", SKY, fill=SKY_BG, stroke=SKY))
    p.append(f'<text x="808" y="274" font-family="{FONT}" font-size="20" font-weight="bold" fill="{TEXT}">No BlackHole Needed</text>')
    bullets = [
        ("Native HAL Bundle", "/Library/Audio/Plug-Ins/HAL/DroidLinkAudio.driver"),
        ("Lock-Free Ring Buffer", "Shared mmap IPC from DroidLink host"),
        ("Standalone Mic Mode", "Stream Android mic without opening camera"),
        ("Hardware AEC & NS", "Android VoiceCommunication preset"),
    ]
    for i, (bt, bd) in enumerate(bullets):
        by = 306 + i * 74
        p.append(rect(808, by, 338, 60, r=12, fill=CARD, stroke=BORDER, sw=1))
        p.append(f'<text x="824" y="{by + 24}" font-family="{FONT}" font-size="13" font-weight="bold" fill="{EMERALD}">{esc(bt)}</text>')
        p.append(f'<text x="824" y="{by + 45}" font-family="{MONO}" font-size="10.5" fill="{MUTED}">{esc(bd)}</text>')
    return svg_footer(p, "DroidLinkAudio.driver CoreAudio HAL plug-in + SharedMicRingBuffer lock-free SPSC ring")


def render_11_battery_storage() -> str:
    p = svg_header("FEATURE 11 • TELEMETRY", "Low-Battery Critical Alert (<15%) & Storage Breakdown",
                   "Get a native macOS critical battery banner once per discharge cycle alongside live Android StatFs storage telemetry.", AMBER)
    # Critical macOS notification banner on top
    p.append(rect(180, 118, 920, 74, r=18, fill=CRIMSON_BG, stroke=CRIMSON, sw=1.5))
    p.append(f'<circle cx="222" cy="155" r="18" fill="{CRIMSON}" fill-opacity="0.22"/>')
    p.append(f'<text x="222" y="161" text-anchor="middle" font-family="{FONT}" font-size="16" font-weight="bold" fill="{CRIMSON}">!</text>')
    p.append(f'<text x="256" y="148" font-family="{FONT}" font-size="16" font-weight="bold" fill="{TEXT}">Pixel 9 Pro Battery Critical — 12% Remaining</text>')
    p.append(f'<text x="256" y="172" font-family="{FONT}" font-size="12.5" fill="{MUTED}">Threshold &lt; 15% triggered (throttled once per discharge cycle) • 34.2°C • Discharging</text>')
    p.append(pill(948, 141, 132, 28, "Plug In Phone", CRIMSON, fill=BG, stroke=CRIMSON))

    # Left Circular Battery & Health Gauge
    p.append(rect(48, 214, 412, 434, r=18, fill=CARD, stroke=BORDER_HI, sw=1.2))
    p.append(f'<text x="74" y="250" font-family="{FONT}" font-size="16" font-weight="bold" fill="{TEXT}">Battery Health Telemetry</text>')
    p.append(f'<path d="{arc_path(254, 386, 92, 135, 405)}" fill="none" stroke="#1E293B" stroke-width="16" stroke-linecap="round"/>')
    p.append(f'<path d="{arc_path(254, 386, 92, 135, 168)}" fill="none" stroke="{CRIMSON}" stroke-width="16" stroke-linecap="round"/>')
    p.append(f'<text x="254" y="388" text-anchor="middle" font-family="{MONO}" font-size="40" font-weight="bold" fill="{CRIMSON}">12%</text>')
    p.append(f'<text x="254" y="416" text-anchor="middle" font-family="{FONT}" font-size="13" fill="{MUTED}">Critical • Not Charging</text>')
    p.append(rect(74, 514, 360, 108, r=14, fill=CARD_HI, stroke=BORDER, sw=1))
    p.append(f'<text x="94" y="544" font-family="{FONT}" font-size="13" font-weight="bold" fill="{TEXT}">Alert Threshold: 15%</text>')
    p.append(progress_bar(94, 562, 320, 10, 0.30, AMBER))
    p.append(f'<text x="94" y="598" font-family="{MONO}" font-size="11.5" fill="{MUTED}">Cycle Reset: Charging OR &gt;= 20%</text>')

    # Right Storage Breakdown Dashboard
    p.append(rect(484, 214, 748, 434, r=18, fill=CARD, stroke=BORDER_HI, sw=1.2))
    p.append(f'<text x="514" y="252" font-family="{FONT}" font-size="17" font-weight="bold" fill="{TEXT}">Android Storage Breakdown (256 GB)</text>')
    p.append(pill(1056, 232, 148, 28, "89.4 GB Free", EMERALD, fill=EMERALD_BG, stroke=EMERALD, dot=True))
    # Segmented storage bar
    segs = [(240, SKY, "Photos & Video 68 GB"), (170, PURPLE, "Apps & Data 51 GB"), (110, AMBER, "System 32 GB"), (60, EMERALD, "Docs 15.6 GB")]
    cx = 514
    for sw_w, col, _ in segs:
        p.append(rect(cx, 282, sw_w, 26, r=6, fill=col, stroke="none", sw=0))
        cx += sw_w + 4
    p.append(rect(cx, 282, 120, 26, r=6, fill="#1E293B", stroke="none", sw=0))

    # Breakdown rows
    rows = [
        ("Photos & Videos (MediaStore)", "68.2 GB", "26.6%", SKY),
        ("Installed Apps & Caches", "51.4 GB", "20.1%", PURPLE),
        ("Android OS & System Partition", "31.4 GB", "12.3%", AMBER),
        ("Downloads & Documents", "15.6 GB", "6.1%", EMERALD),
        ("Available Free Space (StatFs)", "89.4 GB", "34.9%", MUTED),
    ]
    for i, (label, sz, pct, col) in enumerate(rows):
        ry = 334 + i * 58
        p.append(rect(514, ry, 688, 46, r=12, fill=CARD_HI, stroke=BORDER, sw=1))
        p.append(f'<circle cx="538" cy="{ry + 23}" r="6" fill="{col}"/>')
        p.append(f'<text x="556" y="{ry + 28}" font-family="{FONT}" font-size="13.5" fill="{TEXT}">{esc(label)}</text>')
        p.append(f'<text x="1084" y="{ry + 28}" text-anchor="end" font-family="{MONO}" font-size="13" font-weight="bold" fill="{col}">{sz}</text>')
        p.append(f'<text x="1182" y="{ry + 28}" text-anchor="end" font-family="{MONO}" font-size="12" fill="{MUTED}">{pct}</text>')
    return svg_footer(p, "LowBatteryCycleMonitor deterministic per-cycle throttling + Android StatFs/MediaStore breakdown")


def render_12_clipboard_pinned() -> str:
    p = svg_header("FEATURE 12 • CLIPBOARD", "Universal Clipboard — Pinned Snippets & File Copy-Paste",
                   "Pin reusable snippets across devices and copy a file on Mac (Cmd+C) to paste & stream it directly onto your phone.", SKY)
    p.append(mac_window(48, 122, 684, 526, "Universal Clipboard & Pinned Snippets", "E2EE AES-GCM"))
    # Pinned Snippets section
    p.append(f'<text x="74" y="196" font-family="{FONT}" font-size="14" font-weight="bold" fill="{SKY}">PINNED SNIPPETS (SYNCED)</text>')
    snippets = [
        ("SSH Prod Bastion", "ssh -i ~/.ssh/ed25519 ops@10.0.12.4", "Pinned"),
        ("Shipping Address", "742 Evergreen Terrace, Suite 4B, SF 94107", "Pinned"),
        ("Design Review Meet Link", "https://meet.example.com/droidlink-v250", "Pinned"),
    ]
    for i, (st, sb, tag) in enumerate(snippets):
        sy = 212 + i * 86
        p.append(rect(74, sy, 632, 74, r=14, fill=CARD_HI, stroke=BORDER_HI, sw=1))
        p.append(f'<text x="94" y="{sy + 28}" font-family="{FONT}" font-size="14" font-weight="bold" fill="{TEXT}">{esc(st)}</text>')
        p.append(f'<text x="94" y="{sy + 52}" font-family="{MONO}" font-size="12" fill="{MUTED}">{esc(sb)}</text>')
        p.append(pill(598, sy + 22, 92, 28, "Copy", SKY, fill=SKY_BG, stroke=SKY))

    # Cross-device File Copy-Paste card
    p.append(rect(74, 482, 632, 138, r=16, fill=EMERALD_BG, stroke=EMERALD, sw=1.4))
    p.append(pill(94, 500, 214, 26, "FILE ON CLIPBOARD (Cmd+C)", EMERALD, fill=BG, stroke=EMERALD, dot=True))
    p.append(f'<text x="94" y="556" font-family="{FONT}" font-size="17" font-weight="bold" fill="{TEXT}">Q4_Architecture_Spec.pdf</text>')
    p.append(f'<text x="94" y="582" font-family="{MONO}" font-size="12" fill="{MUTED}">18.4 MB • Ready to paste on Pixel 9 Pro via mTLS TCP</text>')
    p.append(pill(550, 540, 136, 38, "Paste on Phone", BG, fill=EMERALD, stroke=EMERALD))

    # Phone clipboard mirror on right
    p.append(phone_frame(764, 122, 468, 526, "Clipboard Mirror"))
    p.append(rect(792, 200, 412, 118, r=16, fill=SKY_BG, stroke=SKY, sw=1.4))
    p.append(f'<text x="812" y="232" font-family="{FONT}" font-size="14" font-weight="bold" fill="{SKY}">Remote Mac File Ready</text>')
    p.append(f'<text x="812" y="258" font-family="{MONO}" font-size="12.5" fill="{TEXT}">Q4_Architecture_Spec.pdf (18.4 MB)</text>')
    p.append(pill(812, 274, 180, 30, "1-Tap Pull & Save", BG, fill=SKY, stroke=SKY))

    p.append(f'<text x="796" y="348" font-family="{FONT}" font-size="13" font-weight="bold" fill="{MUTED}">Concealed / OTP Guard Active</text>')
    recent = [
        ("https://github.com/droidlink/v2.5", "From Home Mac • Just now"),
        ("1Password Secret [Skipped]", "EXTRA_IS_SENSITIVE blocked"),
        ("SELECT * FROM transfer_history;", "From Office Mac • 6m ago"),
    ]
    for i, (txt, sub) in enumerate(recent):
        ry = 366 + i * 76
        is_sec = "Skipped" in txt
        p.append(rect(792, ry, 412, 64, r=12, fill=CARD_HI, stroke=AMBER if is_sec else BORDER, sw=1))
        p.append(f'<text x="810" y="{ry + 26}" font-family="{MONO}" font-size="12" fill="{AMBER if is_sec else TEXT}">{esc(txt)}</text>')
        p.append(f'<text x="810" y="{ry + 48}" font-family="{FONT}" font-size="11" fill="{MUTED}">{esc(sub)}</text>')
    return svg_footer(p, "NSPasteboard ConcealedType + Android EXTRA_IS_SENSITIVE password guard with lazy file-handle streaming")


def render_13_find_my_mac() -> str:
    p = svg_header("FEATURE 13 • FIND MY MAC", "Find My Mac — Override Mute Full-Volume Chime",
                   "Trigger a high-visibility chime and full-screen overlay on your Mac directly from Android or iOS, even when muted.", CRIMSON)
    # Left Phone Trigger
    p.append(phone_frame(58, 122, 344, 526, "Find My Mac"))
    p.append(rect(82, 206, 296, 232, r=18, fill=CARD_HI, stroke=CRIMSON, sw=1.4))
    for r in [76, 52, 28]:
        p.append(f'<circle cx="230" cy="306" r="{r}" fill="{CRIMSON}" fill-opacity="0.12" stroke="{CRIMSON}" stroke-width="1.2"/>')
    p.append(f'<text x="230" y="313" text-anchor="middle" font-family="{FONT}" font-size="18" font-weight="bold" fill="{TEXT}">RING</text>')
    p.append(f'<text x="230" y="408" text-anchor="middle" font-family="{FONT}" font-size="14" font-weight="bold" fill="{TEXT}">Home MacBook Pro</text>')
    p.append(f'<text x="230" y="428" text-anchor="middle" font-family="{MONO}" font-size="11" fill="{CRIMSON}">Ringing at 100% Volume…</text>')
    p.append(pill(82, 464, 296, 44, "Stop Ringing Mac", TEXT, fill=CRIMSON, stroke=CRIMSON))
    p.append(pill(82, 526, 296, 36, "ACK Received • 14 ms RTT", EMERALD, fill=EMERALD_BG, stroke=EMERALD, dot=True))

    # Right macOS Full-Screen Chime Overlay
    p.append(mac_window(438, 122, 794, 526, "DroidLink — Full-Screen Find My Mac Overlay", "ALARM ACTIVE"))
    p.append(rect(464, 184, 742, 438, r=16, fill="#160E16", stroke=CRIMSON, sw=2))
    for r, op in [(170, 0.2), (125, 0.35), (80, 0.55)]:
        p.append(f'<circle cx="835" cy="356" r="{r}" fill="none" stroke="{CRIMSON}" stroke-opacity="{op}" stroke-width="2.5"/>')
    p.append(f'<circle cx="835" cy="356" r="44" fill="{CRIMSON}"/>')
    p.append(f'<text x="835" y="365" text-anchor="middle" font-family="{FONT}" font-size="22" font-weight="bold" fill="#FFFFFF">!</text>')
    p.append(f'<text x="835" y="446" text-anchor="middle" font-family="{FONT}" font-size="26" font-weight="bold" fill="{TEXT}">Your Phone is Looking for This Mac</text>')
    p.append(f'<text x="835" y="476" text-anchor="middle" font-family="{FONT}" font-size="14" fill="{MUTED}">Triggered by Pixel 9 Pro • System mute overridden safely (restores prior volume on stop)</text>')
    p.append(pill(715, 514, 240, 48, "Found It / Stop Chime", BG, fill=EMERALD, stroke=EMERALD))
    return svg_footer(p, "FindMyMacModule NSPanel floating overlay + AVAudioPlayer loop with automatic prior-volume restoration")


def render_14_notification_actions() -> str:
    p = svg_header("FEATURE 14 • INTERACTIVE ALERTS", "macOS Notifications with Inline Reply, Mark Read & Archive",
                   "Respond to WhatsApp, Slack, Messages & Gmail directly from macOS banners via Android RemoteInput PendingIntents.", SKY)
    p.append(mac_window(68, 122, 1144, 526, "macOS Notification Center — Live Android Mirror", "RemoteInput v2"))
    # Top Featured Interactive Notification Card with Expanded Reply
    p.append(rect(108, 188, 1064, 212, r=18, fill=CARD_HI, stroke=SKY, sw=1.6))
    p.append(f'<circle cx="150" cy="236" r="22" fill="{EMERALD}" fill-opacity="0.2" stroke="{EMERALD}" stroke-width="1.5"/>')
    p.append(f'<text x="150" y="242" text-anchor="middle" font-family="{FONT}" font-size="16" font-weight="bold" fill="{EMERALD}">W</text>')
    p.append(f'<text x="188" y="230" font-family="{FONT}" font-size="16" font-weight="bold" fill="{TEXT}">WhatsApp • Maya Patel</text>')
    p.append(f'<text x="188" y="256" font-family="{FONT}" font-size="14" fill="{TEXT}">Are we still on for the v2.5.0 release review at 4 PM?</text>')
    p.append(f'<text x="1146" y="230" text-anchor="end" font-family="{MONO}" font-size="11.5" fill="{EMERALD}">Just now • Pixel 9 Pro</text>')
    # Inline reply box
    p.append(rect(188, 280, 744, 44, r=12, fill=BG, stroke=SKY, sw=1.2))
    p.append(f'<text x="206" y="307" font-family="{FONT}" font-size="13.5" fill="{TEXT}">Yes! Pushing the final build and docs now.</text>')
    p.append(pill(946, 282, 200, 40, "Send Inline Reply", BG, fill=SKY, stroke=SKY))
    # Action pills row
    p.append(pill(188, 342, 140, 32, "Reply", SKY, fill=SKY_BG, stroke=SKY))
    p.append(pill(340, 342, 166, 32, "Mark as Read", EMERALD, fill=EMERALD_BG, stroke=EMERALD))
    p.append(pill(518, 342, 136, 32, "Archive", AMBER, fill=AMBER_BG, stroke=AMBER))
    p.append(pill(666, 342, 136, 32, "Dismiss", MUTED, fill=CARD, stroke=BORDER))

    # Secondary Notification Banner (Gmail)
    p.append(rect(108, 424, 1064, 188, r=18, fill=CARD_HI, stroke=BORDER_HI, sw=1))
    p.append(f'<circle cx="150" cy="472" r="22" fill="{SKY}" fill-opacity="0.2" stroke="{SKY}" stroke-width="1.5"/>')
    p.append(f'<text x="150" y="478" text-anchor="middle" font-family="{FONT}" font-size="16" font-weight="bold" fill="{SKY}">G</text>')
    p.append(f'<text x="188" y="466" font-family="{FONT}" font-size="16" font-weight="bold" fill="{TEXT}">Gmail • GitHub Actions</text>')
    p.append(f'<text x="188" y="492" font-family="{FONT}" font-size="14" fill="{MUTED}">[DroidLink] Android Unit Tests &amp; Debug APK Build Passed (34/34 green)</text>')
    p.append(pill(188, 526, 166, 34, "Mark as Read", EMERALD, fill=EMERALD_BG, stroke=EMERALD))
    p.append(pill(368, 526, 146, 34, "Archive", SKY, fill=SKY_BG, stroke=SKY))
    p.append(pill(528, 526, 232, 34, "Syncs Dismissal to Phone", MUTED, fill=CARD, stroke=BORDER))
    return svg_footer(p, "UNUserNotificationCenter UNTextInputNotificationAction -> Android NotificationListenerService RemoteInput")


def render_15_ble_auto_unlock() -> str:
    p = svg_header("FEATURE 15 • SECURITY", "BLE Proximity Auto-Lock & Biometric Auto-Unlock",
                   "Automatically locks your Mac when you walk away (<-82 dBm for 12s) and requires Android BiometricPrompt to unlock.", EMERALD)
    p.append(mac_window(48, 122, 748, 526, "Proximity Security Policy & RSSI Hysteresis", "Biometric Gated"))
    # State machine diagram inside card
    p.append(rect(76, 186, 692, 166, r=16, fill=CARD_HI, stroke=BORDER_HI, sw=1))
    states = [
        ("UNLOCKED", "RSSI > -62 dBm", EMERALD, EMERALD_BG),
        ("AWAY TIMER", "12s Hysteresis", AMBER, AMBER_BG),
        ("LOCKED", "ScreenSaver / Lock", CRIMSON, CRIMSON_BG),
    ]
    for i, (st, sub, col, bg) in enumerate(states):
        sx = 100 + i * 224
        p.append(rect(sx, 218, 192, 98, r=14, fill=bg, stroke=col, sw=1.4))
        p.append(f'<text x="{sx + 96}" y="258" text-anchor="middle" font-family="{FONT}" font-size="14" font-weight="bold" fill="{col}">{st}</text>')
        p.append(f'<text x="{sx + 96}" y="284" text-anchor="middle" font-family="{MONO}" font-size="11.5" fill="{TEXT}">{sub}</text>')
        if i < 2:
            p.append(f'<line x1="{sx + 194}" y1="267" x2="{sx + 222}" y2="267" stroke="{MUTED}" stroke-width="2"/>')

    # RSSI Hysteresis Telemetry
    p.append(rect(76, 374, 692, 246, r=16, fill=CARD_HI, stroke=BORDER_HI, sw=1))
    p.append(f'<text x="98" y="408" font-family="{FONT}" font-size="15" font-weight="bold" fill="{TEXT}">Policy Controls</text>')
    controls = [
        ("Auto-Lock Mac When Walking Away", "Lock threshold: -82 dBm sustained 12s", True),
        ("Require Phone Biometric / Passcode on Unlock", "Android BiometricPrompt + ECDSA-P256 challenge", True),
        ("Auto-Wake & Unlock When Approaching", "Unlock threshold: -62 dBm • 20 dB hysteresis gap", True),
    ]
    for i, (ct, cs, on) in enumerate(controls):
        cy = 426 + i * 62
        p.append(rect(98, cy, 648, 52, r=12, fill=CARD, stroke=BORDER, sw=1))
        p.append(f'<text x="116" y="{cy + 23}" font-family="{FONT}" font-size="13" font-weight="bold" fill="{TEXT}">{esc(ct)}</text>')
        p.append(f'<text x="116" y="{cy + 41}" font-family="{MONO}" font-size="10.5" fill="{MUTED}">{esc(cs)}</text>')
        p.append(toggle_switch(686, cy + 14, on))

    # Right Phone Biometric Approval Sheet
    p.append(phone_frame(830, 122, 402, 526, "Biometric Unlock"))
    p.append(rect(856, 212, 350, 396, r=20, fill=CARD_HI, stroke=EMERALD, sw=1.5))
    p.append(f'<circle cx="1031" cy="306" r="46" fill="{EMERALD_BG}" stroke="{EMERALD}" stroke-width="2"/>')
    p.append(f'<circle cx="1031" cy="306" r="24" fill="none" stroke="{EMERALD}" stroke-width="2" stroke-dasharray="5 3"/>')
    p.append(f'<text x="1031" y="384" text-anchor="middle" font-family="{FONT}" font-size="17" font-weight="bold" fill="{TEXT}">Unlock Home MacBook?</text>')
    p.append(f'<text x="1031" y="410" text-anchor="middle" font-family="{FONT}" font-size="12.5" fill="{MUTED}">Confirm fingerprint to sign nonce</text>')
    p.append(f'<text x="1031" y="434" text-anchor="middle" font-family="{MONO}" font-size="11" fill="{SKY}">Nonce: 9F4C…B81A • TTL 25s</text>')
    p.append(pill(882, 474, 298, 44, "Approve with Biometrics", BG, fill=EMERALD, stroke=EMERALD))
    p.append(pill(882, 532, 298, 38, "Deny Request", CRIMSON, fill=CRIMSON_BG, stroke=CRIMSON))
    return svg_footer(p, "ProximityAutoLockManager hysteresis state machine + single-use cryptographic challenge-response")


def render_16_screenshot_push() -> str:
    p = svg_header("FEATURE 16 • SCREENSHOTS", "Live Phone Screenshot Auto-Push to Mac",
                   "Capture a screenshot on Android and see an instant corner preview toast on macOS with Open, Copy & Save actions.", SKY)
    # macOS Desktop backdrop with corner preview toast
    p.append(mac_window(48, 122, 820, 526, "macOS Desktop — Continuity Corner Toast", "Auto-Copy ON"))
    # Mock code/doc editor behind toast
    p.append(rect(74, 184, 768, 438, r=14, fill="#0D131F", stroke=BORDER, sw=1))
    for i in range(9):
        lw = 240 + (i * 53) % 340
        p.append(rect(100, 214 + i * 34, lw, 12, r=6, fill="#1E293B", stroke="none", sw=0))

    # Corner Floating Toast on Bottom-Right of Mac Desktop
    p.append(rect(418, 344, 404, 258, r=18, fill=CARD, stroke=SKY, sw=2))
    p.append(pill(436, 360, 210, 24, "Screenshot Auto-Pushed", SKY, fill=SKY_BG, stroke=SKY, dot=True))
    p.append(f'<text x="802" y="376" text-anchor="end" font-family="{MONO}" font-size="10.5" fill="{EMERALD}">Copied!</text>')
    # Thumbnail preview
    p.append(rect(436, 396, 368, 134, r=12, fill="url(#camFeed)", stroke=BORDER_HI, sw=1))
    p.append(f'<text x="620" y="458" text-anchor="middle" font-family="{MONO}" font-size="13" font-weight="bold" fill="{TEXT}">Screenshot_20261213_094122.png</text>')
    p.append(f'<text x="620" y="482" text-anchor="middle" font-family="{FONT}" font-size="11.5" fill="{MUTED}">1080 × 2400 • 412 KB • Copied to NSPasteboard</text>')
    # Action buttons
    p.append(pill(436, 546, 114, 38, "Open", BG, fill=SKY, stroke=SKY))
    p.append(pill(562, 546, 114, 38, "Copy", EMERALD, fill=EMERALD_BG, stroke=EMERALD))
    p.append(pill(688, 546, 116, 38, "Save…", TEXT, fill=CARD_HI, stroke=BORDER_HI))

    # Phone screenshot capture on right
    p.append(phone_frame(906, 122, 326, 526, "Screenshot Captured"))
    p.append(rect(928, 200, 282, 260, r=16, fill="url(#camFeed)", stroke=SKY, sw=1.4))
    p.append(pill(946, 216, 182, 24, "Pictures/Screenshots", SKY, fill=BG, stroke=SKY))
    p.append(f'<text x="1069" y="330" text-anchor="middle" font-family="{FONT}" font-size="14" font-weight="bold" fill="{TEXT}">MediaStore Observer</text>')
    p.append(f'<text x="1069" y="354" text-anchor="middle" font-family="{MONO}" font-size="11" fill="{EMERALD}">Debounced • Pushed in 180ms</text>')
    p.append(rect(928, 480, 282, 126, r=14, fill=CARD_HI, stroke=BORDER, sw=1))
    p.append(f'<text x="944" y="510" font-family="{FONT}" font-size="13" font-weight="bold" fill="{TEXT}">Auto-Push Settings</text>')
    p.append(f'<text x="944" y="542" font-family="{FONT}" font-size="12" fill="{MUTED}">Auto-Push New Screenshots</text>')
    p.append(toggle_switch(1152, 526, True))
    p.append(f'<text x="944" y="582" font-family="{FONT}" font-size="12" fill="{MUTED}">Auto-Copy to Mac Clipboard</text>')
    p.append(toggle_switch(1152, 566, True))
    return svg_footer(p, "ScreenshotDetectionFilter (strict Screenshots path match) + macOS NSPanel floating toast")


def render_17_multi_mac() -> str:
    p = svg_header("FEATURE 17 • MULTI-MAC", "Multi-Mac Pairing & Seamless Profile Switcher",
                   "Pair 1 Android or iPhone with multiple Macs (Home Mac, Office Mac) with isolated mTLS certificates and instant switching.", SKY)
    p.append(rect(48, 124, 1184, 524, r=20, fill=CARD, stroke=BORDER_HI, sw=1.2))
    # Top Phone Hub
    p.append(rect(424, 152, 432, 114, r=18, fill=CARD_HI, stroke=SKY, sw=1.5))
    p.append(pill(446, 170, 178, 24, "Active Multi-Host Client", SKY, fill=SKY_BG, stroke=SKY, dot=True))
    p.append(f'<text x="446" y="222" font-family="{FONT}" font-size="18" font-weight="bold" fill="{TEXT}">Pixel 9 Pro / iPhone 16 Pro</text>')
    p.append(f'<text x="446" y="246" font-family="{MONO}" font-size="11.5" fill="{MUTED}">Hardware ECDSA P-256 • Priority Auto-Failover</text>')

    # Connecting lines down to Home Mac & Office Mac
    p.append(f'<line x1="540" y1="266" x2="340" y2="334" stroke="{EMERALD}" stroke-width="3"/>')
    p.append(f'<line x1="740" y1="266" x2="940" y2="334" stroke="{BORDER_HI}" stroke-width="2" stroke-dasharray="8 6"/>')

    # Home Mac Card (Active)
    p.append(rect(96, 336, 512, 276, r=18, fill=CARD_HI, stroke=EMERALD, sw=1.8))
    p.append(pill(122, 360, 148, 28, "ACTIVE • Priority 1", EMERALD, fill=EMERALD_BG, stroke=EMERALD, dot=True))
    p.append(f'<text x="122" y="422" font-family="{FONT}" font-size="22" font-weight="bold" fill="{TEXT}">Home Mac</text>')
    p.append(f'<text x="122" y="448" font-family="{MONO}" font-size="12" fill="{SKY}">home-macbook-pro.local • 192.168.1.42:47921</text>')
    p.append(rect(122, 468, 460, 74, r=12, fill=CARD, stroke=BORDER, sw=1))
    p.append(f'<text x="140" y="496" font-family="{MONO}" font-size="11.5" fill="{EMERALD}">Pinned SHA-256: 8B31E9A4…C092F41D</text>')
    p.append(f'<text x="140" y="520" font-family="{FONT}" font-size="12" fill="{MUTED}">Wi-Fi 5GHz • 5 ms RTT • E2EE Active</text>')
    p.append(pill(122, 558, 210, 36, "Active Continuity Host", BG, fill=EMERALD, stroke=EMERALD))

    # Office Mac Card (Standby)
    p.append(rect(672, 336, 512, 276, r=18, fill=CARD_HI, stroke=BORDER_HI, sw=1.2))
    p.append(pill(698, 360, 166, 28, "STANDBY • Priority 2", MUTED, fill=CARD, stroke=BORDER_HI, dot=True))
    p.append(f'<text x="698" y="422" font-family="{FONT}" font-size="22" font-weight="bold" fill="{TEXT}">Office Mac</text>')
    p.append(f'<text x="698" y="448" font-family="{MONO}" font-size="12" fill="{MUTED}">office-mac-studio.local • 10.24.8.19:47921</text>')
    p.append(rect(698, 468, 460, 74, r=12, fill=CARD, stroke=BORDER, sw=1))
    p.append(f'<text x="716" y="496" font-family="{MONO}" font-size="11.5" fill="{SKY}">Pinned SHA-256: 4D72A1C0…F92B8E11</text>')
    p.append(f'<text x="716" y="520" font-family="{FONT}" font-size="12" fill="{MUTED}">Auto-switches when joining Office Wi-Fi</text>')
    p.append(pill(698, 558, 194, 36, "Switch to Office Mac", SKY, fill=SKY_BG, stroke=SKY))
    return svg_footer(p, "MacHostProfileStore + Multi-Host Trust Store with isolated per-Mac X.509 certificate pinning")


def render_18_quick_notes() -> str:
    p = svg_header("FEATURE 18 • QUICK NOTES", "Shared Real-Time Quick Notes & Scratchpad",
                   "Jot down ideas, links, or checklists on your phone or Mac — instant bidirectional sync with LWW conflict resolution.", SKY)
    # Left Mac Notes Editor
    p.append(mac_window(48, 122, 740, 526, "DroidLink — Shared Quick Notes", "Synced Live"))
    # Sidebar notes list
    p.append(rect(68, 182, 210, 444, r=14, fill=CARD_HI, stroke=BORDER, sw=1))
    notes = [("Release v2.5.0 Tasks", "Pinned • Just now", True), ("Grocery List", "2h ago", False), ("Flight & Hotel Info", "Yesterday", False)]
    for i, (nt, ns, sel) in enumerate(notes):
        ny = 198 + i * 74
        p.append(rect(80, ny, 186, 62, r=10, fill=SKY_BG if sel else CARD, stroke=SKY if sel else BORDER, sw=1))
        p.append(f'<text x="94" y="{ny + 26}" font-family="{FONT}" font-size="12.5" font-weight="bold" fill="{TEXT}">{esc(nt)}</text>')
        p.append(f'<text x="94" y="{ny + 46}" font-family="{FONT}" font-size="10.5" fill="{SKY if sel else MUTED}">{esc(ns)}</text>')

    # Main note editor on Mac
    p.append(rect(294, 182, 474, 444, r=14, fill=CARD_HI, stroke=BORDER_HI, sw=1))
    p.append(f'<text x="316" y="220" font-family="{FONT}" font-size="19" font-weight="bold" fill="{TEXT}">Release v2.5.0 Tasks</text>')
    p.append(pill(632, 198, 118, 24, "LWW Rev #14", EMERALD, fill=EMERALD_BG, stroke=EMERALD, dot=True))
    lines = [
        "[x] Cohesive Obsidian-Slate UI polish",
        "[x] Generate all 20 showcase previews",
        "[x] Verify CMIO Webcam + HAL Virtual Mic",
        "[x] Parallel 6-stream SHA-256 transfer",
        "[ ] Tag v2.5.0 & publish release notes",
        "",
        "Typing from Android -> synced in 12 ms|",
    ]
    for i, ln in enumerate(lines):
        col = EMERALD if ln.startswith("[x]") else (SKY if "Typing" in ln else TEXT)
        p.append(f'<text x="316" y="{266 + i * 38}" font-family="{MONO if ln.startswith("[") else FONT}" font-size="13.5" fill="{col}">{esc(ln)}</text>')

    # Right Phone Scratchpad Mirror
    p.append(phone_frame(826, 122, 406, 526, "Quick Notes"))
    p.append(rect(852, 198, 354, 410, r=16, fill=CARD_HI, stroke=EMERALD, sw=1.3))
    p.append(f'<text x="872" y="232" font-family="{FONT}" font-size="16" font-weight="bold" fill="{TEXT}">Release v2.5.0 Tasks</text>')
    p.append(pill(872, 246, 186, 22, "Live Mirror • Home Mac", EMERALD, fill=EMERALD_BG, stroke=EMERALD, dot=True))
    for i, ln in enumerate(lines[:5]):
        col = EMERALD if ln.startswith("[x]") else TEXT
        p.append(f'<text x="872" y="{302 + i * 38}" font-family="{MONO}" font-size="11.5" fill="{col}">{esc(ln[:34])}</text>')
    p.append(pill(872, 546, 314, 40, "+ New Synced Quick Note", BG, fill=SKY, stroke=SKY))
    return svg_footer(p, "SharedQuickNotesController + Room/SQLite persistence with deterministic Last-Write-Wins (LWW) merging")


def render_19_scheduled_backup() -> str:
    p = svg_header("FEATURE 19 • AUTO-BACKUP", "Scheduled Nightly Photo & Video Backup",
                   "Automatically backs up new photos to Mac ~/Pictures/DroidLink Backup between 11 PM – 6 AM on Wi-Fi + Charging.", EMERALD)
    p.append(phone_frame(78, 122, 412, 526, "Scheduled Backup"))
    p.append(rect(104, 198, 360, 124, r=16, fill=EMERALD_BG, stroke=EMERALD, sw=1.4))
    p.append(pill(122, 214, 178, 24, "WORKMANAGER ARMED", EMERALD, fill=BG, stroke=EMERALD, dot=True))
    p.append(f'<text x="122" y="268" font-family="{FONT}" font-size="22" font-weight="bold" fill="{TEXT}">11:00 PM – 6:00 AM</text>')
    p.append(f'<text x="122" y="296" font-family="{FONT}" font-size="12.5" fill="{MUTED}">Requires Unmetered Wi-Fi + Charging</text>')

    toggles = [
        ("Nightly Window Active", True),
        ("Require Charging", True),
        ("Wi-Fi Only (Unmetered)", True),
        ("SHA-256 Deduplication", True),
    ]
    for i, (tl, on) in enumerate(toggles):
        ty = 342 + i * 54
        p.append(rect(104, ty, 360, 44, r=12, fill=CARD_HI, stroke=BORDER, sw=1))
        p.append(f'<text x="122" y="{ty + 27}" font-family="{FONT}" font-size="13" fill="{TEXT}">{tl}</text>')
        p.append(toggle_switch(404, ty + 10, on))
    p.append(pill(104, 574, 360, 40, "Run Backup Now (48 New Items)", BG, fill=SKY, stroke=SKY))

    # Right macOS Backup Destination & Ledger
    p.append(mac_window(526, 122, 706, 526, "macOS Photo Backup Ledger", "Deduplicated"))
    p.append(rect(554, 186, 650, 138, r=16, fill=CARD_HI, stroke=SKY, sw=1.2))
    p.append(f'<text x="578" y="218" font-family="{FONT}" font-size="15" font-weight="bold" fill="{TEXT}">Last Nightly Run — 02:14 AM</text>')
    p.append(f'<text x="578" y="244" font-family="{MONO}" font-size="12" fill="{SKY}">~/Pictures/DroidLink Backup/2026-12/</text>')
    p.append(progress_bar(578, 266, 602, 12, 1.0, EMERALD))
    p.append(f'<text x="578" y="302" font-family="{MONO}" font-size="12" fill="{EMERALD}">142 photos backed up • 1.84 GB transferred • 0 duplicates re-uploaded</text>')

    # Photo grid thumbnails
    p.append(f'<text x="556" y="362" font-family="{FONT}" font-size="14" font-weight="bold" fill="{MUTED}">Recently Backed Up Media</text>')
    colors = [SKY, EMERALD, PURPLE, AMBER, SKY, EMERALD]
    for i in range(6):
        gx = 554 + (i % 3) * 222
        gy = 382 + (i // 3) * 124
        p.append(rect(gx, gy, 206, 108, r=14, fill=CARD_HI, stroke=BORDER_HI, sw=1))
        p.append(rect(gx + 10, gy + 10, 186, 64, r=10, fill=colors[i], stroke="none", sw=0, opacity=0.22))
        p.append(f'<text x="{gx + 14}" y="{gy + 94}" font-family="{MONO}" font-size="11" fill="{TEXT}">PXL_20261213_0{i+1}.jpg</text>')
    return svg_footer(p, "Android WorkManager ScheduledPhotoBackupWorker (Charging + Unmetered Wi-Fi) + SHA-256 ledger")


def render_20_ios_companion() -> str:
    p = svg_header("FEATURE 20 • IOS COMPANION", "Native SwiftUI iOS Companion App & Share Extension",
                   "Shared DroidLinkCore Swift Package powers mTLS multi-Mac continuity, 6-stream transfers, trackpad, webcam & iOS Share Sheet.", SKY)
    # Left iPhone Main Dashboard
    p.append(phone_frame(66, 122, 356, 526, "DroidLink iOS"))
    # Floating BLE Pill
    p.append(pill(90, 192, 308, 28, "Chipkao-Transfer: Ready • 0.3m", EMERALD, fill=EMERALD_BG, stroke=EMERALD, dot=True))
    # Active Mac Switcher Card
    p.append(rect(90, 232, 308, 114, r=16, fill=CARD_HI, stroke=EMERALD, sw=1.3))
    p.append(f'<text x="108" y="260" font-family="{FONT}" font-size="15" font-weight="bold" fill="{TEXT}">Home Mac</text>')
    p.append(pill(276, 244, 108, 22, "mTLS • 4ms", EMERALD, fill=EMERALD_BG, stroke=EMERALD, dot=True))
    p.append(pill(108, 284, 128, 30, "Home Mac", SKY, fill=SKY_BG, stroke=SKY, dot=True))
    p.append(pill(246, 284, 134, 30, "Office Mac", MUTED, fill=CARD, stroke=BORDER))
    # 2x2 Bento Quick Tiles
    qtiles = [("Trackpad", SKY), ("Send File", EMERALD), ("Quick Notes", SKY), ("Find Mac", EMERALD)]
    for i, (qt, col) in enumerate(qtiles):
        qx = 90 + (i % 2) * 160
        qy = 360 + (i // 2) * 66
        p.append(rect(qx, qy, 148, 56, r=14, fill=CARD_HI, stroke=BORDER_HI, sw=1))
        p.append(f'<circle cx="{qx + 24}" cy="{qy + 28}" r="10" fill="{col}" fill-opacity="0.22"/>')
        p.append(f'<text x="{qx + 42}" y="{qy + 33}" font-family="{FONT}" font-size="12.5" font-weight="bold" fill="{TEXT}">{qt}</text>')
    # Bottom Tab bar
    p.append(rect(90, 564, 308, 52, r=16, fill=CARD_HI, stroke=BORDER, sw=1))
    for i, tb in enumerate(["Home", "Files", "Pad", "Cam", "More"]):
        p.append(f'<text x="{120 + i * 62}" y="595" text-anchor="middle" font-family="{FONT}" font-size="11" font-weight="bold" fill="{SKY if i == 0 else MUTED}">{tb}</text>')

    # Middle iPhone Share Extension Sheet
    p.append(phone_frame(462, 122, 356, 526, "iOS Share Sheet"))
    p.append(rect(486, 198, 308, 120, r=16, fill="url(#camFeed)", stroke=BORDER_HI, sw=1))
    p.append(f'<text x="640" y="256" text-anchor="middle" font-family="{MONO}" font-size="13" fill="{TEXT}">Photos • 3 Selected Items</text>')
    p.append(f'<text x="640" y="280" text-anchor="middle" font-family="{FONT}" font-size="11.5" fill="{MUTED}">IMG_9012.HEIC + 2 Videos (84 MB)</text>')
    # Share Extension modal card
    p.append(rect(486, 336, 308, 280, r=20, fill=CARD_HI, stroke=SKY, sw=1.5))
    p.append(pill(506, 354, 212, 24, "Send with DroidLink", SKY, fill=SKY_BG, stroke=SKY, dot=True))
    p.append(f'<text x="506" y="408" font-family="{FONT}" font-size="14" font-weight="bold" fill="{TEXT}">Choose Target Mac</text>')
    p.append(rect(506, 424, 268, 48, r=12, fill=EMERALD_BG, stroke=EMERALD, sw=1.2))
    p.append(f'<text x="524" y="453" font-family="{FONT}" font-size="13" font-weight="bold" fill="{TEXT}">Home MacBook Pro (Active)</text>')
    p.append(rect(506, 482, 268, 48, r=12, fill=CARD, stroke=BORDER, sw=1))
    p.append(f'<text x="524" y="511" font-family="{FONT}" font-size="13" fill="{MUTED}">Office Mac Studio (Standby)</text>')
    p.append(pill(506, 550, 268, 42, "Queue via App Group & Send", BG, fill=EMERALD, stroke=EMERALD))

    # Right Shared Swift Package Architecture Card
    p.append(rect(858, 122, 374, 526, r=20, fill=CARD, stroke=BORDER_HI, sw=1.2))
    p.append(pill(882, 148, 210, 28, "DroidLinkCore SwiftPM", SKY, fill=SKY_BG, stroke=SKY))
    p.append(f'<text x="882" y="212" font-family="{FONT}" font-size="20" font-weight="bold" fill="{TEXT}">Unified Apple Stack</text>')
    items = [
        ("iPhone & iPad Adaptive", "TabView on iPhone, NavigationSplitView on iPad"),
        ("App Group Share Spool", "Zero-drop handoff from Photos & Safari"),
        ("Honest OS Capabilities", "Android-only SMS/Call hooks cleanly omitted"),
        ("Identical Wire Protocol v2", "ECDSA P-256 Keychain mTLS + 6-stream TCP"),
    ]
    for i, (it, idesc) in enumerate(items):
        iy = 242 + i * 94
        p.append(rect(882, iy, 326, 78, r=14, fill=CARD_HI, stroke=BORDER, sw=1))
        p.append(f'<text x="900" y="{iy + 28}" font-family="{FONT}" font-size="13.5" font-weight="bold" fill="{EMERALD}">{esc(it)}</text>')
        p.append(f'<text x="900" y="{iy + 52}" font-family="{FONT}" font-size="11.5" fill="{MUTED}">{esc(idesc)}</text>')
    return svg_footer(p, "DroidLinkiOS + DroidLinkiOSShareExtension powered by shared DroidLinkCore Swift Package")


SPECS = [
    ("01-virtual-webcam.png", render_01_virtual_webcam),
    ("02-ble-chipkao-transfer.png", render_02_ble_chipkao),
    ("03-parallel-chunked-transfer.png", render_03_parallel_transfer),
    ("04-notification-filter.png", render_04_notification_filter),
    ("05-mac-dialer-call-log.png", render_05_mac_dialer),
    ("06-wireless-trackpad-keyboard.png", render_06_wireless_trackpad),
    ("07-android-home-widget.png", render_07_android_widget),
    ("08-dnd-focus-sync.png", render_08_dnd_focus_sync),
    ("09-reverse-audio-streaming.png", render_09_reverse_audio),
    ("10-native-virtual-mic.png", render_10_virtual_mic),
    ("11-battery-storage-dashboard.png", render_11_battery_storage),
    ("12-clipboard-pinned-files.png", render_12_clipboard_pinned),
    ("13-find-my-mac.png", render_13_find_my_mac),
    ("14-notification-actions.png", render_14_notification_actions),
    ("15-ble-auto-unlock.png", render_15_ble_auto_unlock),
    ("16-screenshot-auto-push.png", render_16_screenshot_push),
    ("17-multi-mac-pairing.png", render_17_multi_mac),
    ("18-shared-quick-notes.png", render_18_quick_notes),
    ("19-scheduled-auto-backup.png", render_19_scheduled_backup),
    ("20-ios-companion-app.png", render_20_ios_companion),
]


FONT_MAP = {
    (FONT, "normal"): "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    (FONT, "bold"): "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
    (MONO, "normal"): "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
    (MONO, "bold"): "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf",
}

GRADIENT_FALLBACKS = {
    "url(#bgGrad)": BG,
    "url(#glowL)": "none",
    "url(#glowR)": "none",
    "url(#barGrad)": SKY,
    "url(#camFeed)": "#15253A",
}


def resolve_color(val: str | None) -> str:
    if not val:
        return "none"
    return GRADIENT_FALLBACKS.get(val, val)


def mvg_escape(text: str) -> str:
    return text.replace("\\", "\\\\").replace("'", "\\'")


def svg_to_mvg(svg_content: str) -> str:
    import xml.etree.ElementTree as ET

    root = ET.fromstring(svg_content)
    lines: list[str] = [
        f"viewbox 0 0 {WIDTH} {HEIGHT}",
        "stroke-antialias 1",
        "text-antialias 1",
    ]
    # Subtle atmospheric radial highlights matching Obsidian-Slate theme
    lines.append("push graphic-context")
    lines.append(f"fill '{SKY}'")
    lines.append("fill-opacity 0.06")
    lines.append("stroke none")
    lines.append("circle 210,130 210,410")
    lines.append("pop graphic-context")
    lines.append("push graphic-context")
    lines.append(f"fill '{EMERALD}'")
    lines.append("fill-opacity 0.05")
    lines.append("stroke none")
    lines.append("circle 1080,610 1080,870")
    lines.append("pop graphic-context")

    for elem in root:
        tag = elem.tag.split("}")[-1]
        if tag == "defs":
            continue
        fill = resolve_color(elem.attrib.get("fill", "none"))
        stroke = resolve_color(elem.attrib.get("stroke", "none"))
        sw = elem.attrib.get("stroke-width", "0")
        fill_op = elem.attrib.get("fill-opacity", "1")
        stroke_op = elem.attrib.get("stroke-opacity", "1")
        dash = elem.attrib.get("stroke-dasharray")
        linecap = elem.attrib.get("stroke-linecap")

        if tag == "rect" and fill == "none" and stroke == "none":
            continue

        lines.append("push graphic-context")
        lines.append(f"fill '{fill}'" if fill != "none" else "fill none")
        if fill != "none" and fill_op != "1":
            lines.append(f"fill-opacity {fill_op}")
        if stroke != "none" and float(sw or 0) > 0:
            lines.append(f"stroke '{stroke}'")
            lines.append(f"stroke-width {sw}")
            if stroke_op != "1":
                lines.append(f"stroke-opacity {stroke_op}")
            if dash:
                dash_vals = ",".join(dash.replace(",", " ").split())
                lines.append(f"stroke-dasharray {dash_vals}")
            if linecap:
                lines.append(f"stroke-linecap {linecap}")
        else:
            lines.append("stroke none")

        if tag == "rect":
            x = float(elem.attrib.get("x", "0"))
            y = float(elem.attrib.get("y", "0"))
            w = float(elem.attrib["width"])
            h = float(elem.attrib["height"])
            rx = float(elem.attrib.get("rx", "0"))
            ry = float(elem.attrib.get("ry", str(rx)))
            if rx > 0 or ry > 0:
                lines.append(f"roundrectangle {x:.1f},{y:.1f} {x+w:.1f},{y+h:.1f} {rx:.1f},{ry:.1f}")
            else:
                lines.append(f"rectangle {x:.1f},{y:.1f} {x+w:.1f},{y+h:.1f}")
        elif tag == "circle":
            cx = float(elem.attrib["cx"])
            cy = float(elem.attrib["cy"])
            r = float(elem.attrib["r"])
            lines.append(f"circle {cx:.1f},{cy:.1f} {cx+r:.1f},{cy:.1f}")
        elif tag == "line":
            x1 = float(elem.attrib["x1"])
            y1 = float(elem.attrib["y1"])
            x2 = float(elem.attrib["x2"])
            y2 = float(elem.attrib["y2"])
            lines.append(f"line {x1:.1f},{y1:.1f} {x2:.1f},{y2:.1f}")
        elif tag == "path":
            d = elem.attrib["d"].strip()
            lines.append(f"path '{d}'")
        elif tag == "text":
            x = float(elem.attrib["x"])
            y = float(elem.attrib["y"])
            fam = elem.attrib.get("font-family", FONT)
            weight = "bold" if elem.attrib.get("font-weight") == "bold" else "normal"
            size = float(elem.attrib.get("font-size", "13"))
            anchor = elem.attrib.get("text-anchor", "start")
            font_path = FONT_MAP.get((fam, weight), FONT_MAP[(FONT, weight)])
            lines.append(f"font '{font_path}'")
            lines.append(f"font-size {size:.1f}")
            lines.append(f"text-anchor {anchor}")
            txt = mvg_escape(elem.text or "")
            lines.append(f"text {x:.1f},{y:.1f} '{txt}'")

        lines.append("pop graphic-context")

    return "\n".join(lines) + "\n"


def render_svg_to_png(svg_content: str, out_path: Path, tmp_dir: Path) -> None:
    mvg_text = svg_to_mvg(svg_content)

    convert_bin = shutil.which("convert")
    if not convert_bin:
        raise RuntimeError("ImageMagick 'convert' not found in PATH.")

    cmd = [
        convert_bin,
        "-size", f"{WIDTH}x{HEIGHT}",
        f"xc:{BG}",
        "-draw", mvg_text,
        "-strip",
        "-define", "png:compression-level=9",
        "-define", "png:compression-filter=5",
        "-define", "png:compression-strategy=1",
        f"PNG8:{out_path}",
    ]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError(f"convert failed for {out_path.name}: {res.stderr}")

    # Optional Pillow optimization pass if PIL is installed and size exceeds limit
    if HAS_PIL and out_path.stat().st_size > MAX_BYTES:
        with Image.open(out_path) as img:
            img = img.convert("P", palette=Image.ADAPTIVE, colors=192)
            img.save(out_path, format="PNG", optimize=True)


def main() -> int:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="droidlink_showcase_") as tmp:
        tmp_dir = Path(tmp)
        total_bytes = 0
        for filename, builder in SPECS:
            out_path = OUT_DIR / filename
            svg = builder()
            render_svg_to_png(svg, out_path, tmp_dir)
            size = out_path.stat().st_size
            total_bytes += size
            status = "OK" if size < MAX_BYTES else "OVER_LIMIT"
            print(f"[{status}] {filename:36s} {size / 1024:6.1f} KB")
            if size >= MAX_BYTES:
                print(f"ERROR: {filename} exceeded 300 KB limit ({size} bytes)", file=sys.stderr)
                return 1
        print(f"\nGenerated {len(SPECS)} showcase assets in {OUT_DIR} ({total_bytes / 1024:.1f} KB total)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
