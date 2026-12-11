"""Render the three island glow variants over a real capture of the notch area.

Usage: .venv/bin/python tools/glow_variants.py <background.png> <out_dir>
The background is a screenshot crop of the top of the built-in display.
Output: one PNG per style at glow levels 0.35 / 0.7 / 1.0, plus a contact sheet.
"""
import sys, os
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from PyQt6.QtWidgets import QApplication
from PyQt6.QtGui import QImage, QPainter, QPainterPath, QColor, QFont
from PyQt6.QtCore import QRectF, Qt

app = QApplication(sys.argv[:1])
from gui.island import paint_contour_glow, GLOW_COLOURS

bg_path, out = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)
bg = QImage(bg_path)
scale = 2.0                       # Retina capture -> points
W, H = bg.width() / scale, bg.height() / scale
NW, NH, R = 220.0, 38.0, 10.0     # measured notch, points


def notch_path():
    x = (W - NW) / 2
    p = QPainterPath()
    p.moveTo(x, 0); p.lineTo(x + NW, 0); p.lineTo(x + NW, NH - R)
    p.quadTo(x + NW, NH, x + NW - R, NH); p.lineTo(x + R, NH)
    p.quadTo(x, NH, x, NH - R); p.closeSubpath()
    return p


def render(style, g, colour="pearl"):
    img = bg.copy().convertToFormat(QImage.Format.Format_ARGB32_Premultiplied)
    p = QPainter(img); p.setRenderHint(QPainter.RenderHint.Antialiasing)
    p.scale(scale, scale)
    path = notch_path()
    p.fillPath(path, QColor(0, 0, 0))
    paint_contour_glow(p, path, QRectF(0, 0, W, H), g, style, GLOW_COLOURS[colour], 1.0)
    p.end()
    return img


styles = ["hairline", "rim", "lip"]
levels = [0.35, 0.7, 1.0]
sheet = QImage(bg.width() * 3, (bg.height() + 40) * 3, QImage.Format.Format_ARGB32)
sheet.fill(QColor(20, 20, 20))
sp = QPainter(sheet); sp.setPen(QColor(220, 220, 220)); sp.setFont(QFont("Helvetica", 22))
for i, s in enumerate(styles):
    for j, g in enumerate(levels):
        img = render(s, g)
        img.save(os.path.join(out, f"{s}_{int(g*100)}.png"))
        x, y = j * bg.width(), i * (bg.height() + 40)
        sp.drawText(x + 12, y + 28, f"{'ABC'[i]} · {s} · level {g}")
        sp.drawImage(x, y + 40, img)
sp.end()
sheet.save(os.path.join(out, "contact_sheet.png"))
print("ok", out)
