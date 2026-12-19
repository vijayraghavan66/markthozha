#!/usr/bin/env python3
"""Render the deterministic Retina Finder background used by the Beta 3 DMG."""
from PIL import Image, ImageDraw, ImageFilter, ImageFont
from pathlib import Path
import math

W, H = 1800, 1200
im = Image.new('RGB', (W, H), (17, 19, 22))
p = im.load()
# Graphite field with restrained warm pools behind each icon and a darker center.
for y in range(H):
    for x in range(W):
        nx, ny = x / W, y / H
        glow1 = math.exp(-(((nx-.20)/.27)**2 + ((ny-.48)/.52)**2)*3.0)
        glow2 = math.exp(-(((nx-.80)/.30)**2 + ((ny-.48)/.52)**2)*3.0)
        vignette = max(0, 1 - .38*((nx-.5)**2*3 + (ny-.5)**2*2))
        grain = ((x*17 + y*31 + (x*y)%19) % 11 - 5) * .10
        p[x,y] = (int(max(0,min(255,(17 + 8*glow1 + 6*glow2 + grain)*vignette))),
                  int(max(0,min(255,(19 + 5*glow1 + 4*glow2 + grain)*vignette))),
                  int(max(0,min(255,(22 + 1*glow1 + 1*glow2 + grain)*vignette))))
# Low contrast architectural arcs and gold light, all intentionally subtle.
layer = Image.new('RGBA',(W,H),(0,0,0,0)); d=ImageDraw.Draw(layer)
d.rounded_rectangle((70,70,W-70,H-70), radius=34, outline=(218,190,137,35), width=2)
d.line((150,192,W-150,192), fill=(221,194,144,42), width=2)
d.line((150,H-176,W-150,H-176), fill=(221,194,144,35), width=2)
# Icon landing zones
for cx in (520,1280):
    d.rounded_rectangle((cx-176,395,cx+176,760), radius=34, outline=(224,199,153,44), width=2, fill=(255,255,255,3))
# Directional chevron
for k in range(5):
    alpha=105-k*15
    d.line((850+k*13,560,900+k*13,600,850+k*13,640), fill=(222,190,127,alpha), width=3)
im=Image.alpha_composite(im.convert('RGBA'),layer)
# Soft gold bloom centered on the arrow.
bloom=Image.new('RGBA',(W,H),(0,0,0,0)); bd=ImageDraw.Draw(bloom)
bd.ellipse((830,530,1000,670), fill=(215,177,104,24))
bloom=bloom.filter(ImageFilter.GaussianBlur(35)); im=Image.alpha_composite(im,bloom)
d=ImageDraw.Draw(im)
font_path='/System/Library/Fonts/HelveticaNeue.ttc'
def font(size,index=0): return ImageFont.truetype(font_path,size,index=index)
def centered(txt,y,f,fill):
    box=d.textbbox((0,0),txt,font=f); d.text(((W-(box[2]-box[0]))//2,y),txt,font=f,fill=fill)
centered('THOZHA',104,font(56,1),(236,228,211,255))
centered('B E T A   3',164,font(19),(201,176,132,225))
centered('Drag Thozha to Applications',856,font(30),(236,231,220,245))
centered('Your workspace, ready when you are.',905,font(18),(163,164,165,210))
centered('PRIVATE  •  PRECISE  •  LOCAL FIRST',H-133,font(14),(177,156,121,175))
out=Path(__file__).resolve().parents[1]/'installer'/'background.png'
im.convert('RGB').save(out,format='PNG',optimize=True,dpi=(144,144))
print(out)
