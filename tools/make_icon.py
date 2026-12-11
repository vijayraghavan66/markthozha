"""Render Thozha's app icon (macOS squircle, graphite surface, amber ring + seed).

Vector-drawn with QPainter at every iconset size so small sizes stay crisp,
then packed into an .icns with `iconutil`.

    .venv/bin/python tools/make_icon.py macos/Thozha.icns
"""
from __future__ import annotations

import math
import os
import shutil
import subprocess
import sys
import tempfile

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
from PyQt6.QtCore import QPointF, QRectF, Qt
from PyQt6.QtGui import (QColor, QGuiApplication, QImage, QLinearGradient,
                         QPainter, QPainterPath, QPen, QRadialGradient)

AMBER = QColor("#F5A524")


def squircle(rect: QRectF, n: float = 5.0, steps: int = 256) -> QPainterPath:
    """Superellipse — the continuous-curvature shape of macOS app icons."""
    cx, cy = rect.center().x(), rect.center().y()
    a, b = rect.width() / 2, rect.height() / 2
    path = QPainterPath()
    for i in range(steps + 1):
        t = 2 * math.pi * i / steps
        c, s = math.cos(t), math.sin(t)
        x = cx + a * math.copysign(abs(c) ** (2 / n), c)
        y = cy + b * math.copysign(abs(s) ** (2 / n), s)
        path.moveTo(x, y) if i == 0 else path.lineTo(x, y)
    path.closeSubpath()
    return path


def render(size: int) -> QImage:
    img = QImage(size, size, QImage.Format.Format_ARGB32_Premultiplied)
    img.fill(Qt.GlobalColor.transparent)
    p = QPainter(img)
    p.setRenderHint(QPainter.RenderHint.Antialiasing)
    s = size / 1024.0
    # Apple grid: 824pt body centred in 1024 canvas.
    body = QRectF(100 * s, 100 * s, 824 * s, 824 * s)
    shape = squircle(body)

    if size >= 64:  # soft drop shadow
        for i, a in enumerate((18, 12, 7)):
            p.fillPath(squircle(body.translated(0, (6 + i * 6) * s).adjusted(-i * 3 * s, 0, i * 3 * s, 0)),
                       QColor(0, 0, 0, a))

    g = QLinearGradient(body.topLeft(), body.bottomLeft())
    g.setColorAt(0.0, QColor("#2B2B30"))
    g.setColorAt(1.0, QColor("#0E0E11"))
    p.fillPath(shape, g)

    p.save()
    p.setClipPath(shape)
    glow = QRadialGradient(QPointF(512 * s, 560 * s), 420 * s)
    glow.setColorAt(0.0, QColor(245, 165, 36, 46))
    glow.setColorAt(1.0, QColor(245, 165, 36, 0))
    p.fillRect(body, glow)
    sheen = QLinearGradient(body.topLeft(), QPointF(body.left(), body.top() + 300 * s))
    sheen.setColorAt(0.0, QColor(255, 255, 255, 22))
    sheen.setColorAt(1.0, QColor(255, 255, 255, 0))
    p.fillRect(body, sheen)
    p.restore()
    if size >= 32:
        p.setPen(QPen(QColor(255, 255, 255, 26), max(1.0, 3 * s)))
        p.setBrush(Qt.BrushStyle.NoBrush)
        p.drawPath(squircle(body.adjusted(1.5 * s, 1.5 * s, -1.5 * s, -1.5 * s)))

    c = QPointF(512 * s, 512 * s)
    r = 236 * s
    ring_w = max(1.6, 54 * s)
    ring = QRectF(c.x() - r, c.y() - r, 2 * r, 2 * r)
    # Faint full track, then the bright open arc (the "listening" ring).
    p.setPen(QPen(QColor(245, 165, 36, 50), ring_w, Qt.PenStyle.SolidLine, Qt.PenCapStyle.RoundCap))
    p.drawEllipse(ring)
    arc = QLinearGradient(ring.topLeft(), ring.bottomRight())
    arc.setColorAt(0.0, QColor("#FFD27A"))
    arc.setColorAt(1.0, QColor("#E8890C"))
    pen = QPen(arc, ring_w, Qt.PenStyle.SolidLine, Qt.PenCapStyle.RoundCap)
    p.setPen(pen)
    p.drawArc(ring, int(118 * 16), int(-296 * 16))  # open at the lower-left

    seed_r = 92 * s
    sg = QRadialGradient(QPointF(c.x() - 24 * s, c.y() - 28 * s), seed_r * 1.4)
    sg.setColorAt(0.0, QColor("#FFE2A6"))
    sg.setColorAt(0.55, AMBER)
    sg.setColorAt(1.0, QColor("#C9700A"))
    p.setPen(Qt.PenStyle.NoPen)
    p.setBrush(sg)
    p.drawEllipse(c, seed_r, seed_r)
    p.end()
    return img


def main(out: str) -> None:
    _app = QGuiApplication.instance() or QGuiApplication(sys.argv[:1])
    tmp = tempfile.mkdtemp()
    iconset = os.path.join(tmp, "Thozha.iconset")
    os.makedirs(iconset)
    for base in (16, 32, 128, 256, 512):
        render(base).save(os.path.join(iconset, f"icon_{base}x{base}.png"))
        render(base * 2).save(os.path.join(iconset, f"icon_{base}x{base}@2x.png"))
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    subprocess.run(["iconutil", "-c", "icns", iconset, "-o", out], check=True)
    render(1024).save(os.path.splitext(out)[0] + "_1024.png")
    shutil.rmtree(tmp, ignore_errors=True)
    print(f"icon written: {out}")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "macos/Thozha.icns")
