import sys, time, subprocess
sys.path.insert(0, ".")
from PyQt6.QtWidgets import QApplication
from PyQt6.QtCore import QTimer
from core import screenview, ui_observation as uio
from gui.ghost_cursor import GhostCursorOverlay
app = QApplication([])
pid = int(subprocess.check_output(["pgrep", "-x", "System Settings"]).split()[0])
obs = uio.build(screenview.look_application(pid, "System Settings", budget_s=2, allow_ocr=False))
want = ["Wi-Fi", "Bluetooth", "Sound"]
els = []
for w in want:
    hit, _ = uio.resolve(obs, w)
    if hit: els.append(obs.nodes[hit.eid].element)
print("targets", [(e.label, e.rect) for e in els])
ov = GhostCursorOverlay()
t0 = time.monotonic()
# rapid burst: all three emitted within ~1 ms, like real AX actions
for i, e in enumerate(els):
    x, y = e.center
    kind = "highlight" if i == len(els) - 1 else "point"
    ov.observe({"kind": kind, "x": x, "y": y, "rect": list(e.rect), "label": e.label,
                "step": "Step 3: here is Sound" if kind == "highlight" else ""})
shots = []
def snap(n):
    path = f"/tmp/hc2_{n}.png"; subprocess.run(["screencapture", "-x", path]); shots.append(path)
for n, ms in enumerate([150, 600, 1100, 2200]):
    QTimer.singleShot(ms, lambda n=n: snap(n))
QTimer.singleShot(2600, app.quit)
app.exec()
ft = list(ov.frame_times)
ft.sort()
print("frames", len(ft), "median_ms", round(1000*ft[len(ft)//2],2) if ft else None,
      "p95_ms", round(1000*ft[int(len(ft)*.95)],2) if ft else None,
      "latency_ms", [round(1000*l,1) for l in ov.latencies][:4], "dropped", ov._choreo.dropped)
print(shots)
