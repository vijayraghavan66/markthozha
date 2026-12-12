"""Authorized screen understanding and an honest description of what Thozha can see.

Screenshots are taken only for a specific objective, kept in a private temp file
for the duration of one model call, then deleted.
"""
from __future__ import annotations

import os
import tempfile

import Quartz
from AppKit import NSBitmapImageRep, NSPNGFileType

from . import ax


def capabilities() -> dict:
    """Facts the conversation model must use when asked "Can you see my screen?"."""
    acc = ax.trusted()
    rec = ax.screen_capture_allowed()
    front = ax.frontmost()
    return {
        "accessibility": acc,
        "screen_recording": rec,
        "frontmost_app": front.localizedName() if front else None,
        "can_read_controls": acc,
        "can_capture_pixels": rec,
        "continuous_watching": False,
        "summary": _summary(acc, rec),
    }


def _summary(acc: bool, rec: bool) -> str:
    if acc and rec:
        return ("Yes, when you ask. I can read the controls and text of the app in front through Accessibility, "
                "and take a one-off screenshot to look at it. I don't watch continuously.")
    if acc:
        return ("Partly. I can read the controls and text of the app in front through Accessibility, but Screen "
                "Recording permission is off, so I can't see images, video or pixels.")
    if rec:
        return ("Partly. I can take a screenshot when you ask, but Accessibility is off, so I can't read or operate controls.")
    return "No. Both Accessibility and Screen Recording are off for Thozha, so I can't see or operate your screen."


def capture_png(max_width: int = 1600) -> str:
    if not ax.screen_capture_allowed():
        raise ax.ObservationError("permission", "Screen Recording permission is not granted.")
    img = Quartz.CGWindowListCreateImage(Quartz.CGRectInfinite, Quartz.kCGWindowListOptionOnScreenOnly,
                                         Quartz.kCGNullWindowID, Quartz.kCGWindowImageNominalResolution)
    if img is None:
        raise ax.ObservationError("timeout", "Screen capture returned no image.")
    rep = NSBitmapImageRep.alloc().initWithCGImage_(img)
    data = rep.representationUsingType_properties_(NSPNGFileType, None)
    fd, path = tempfile.mkstemp(prefix="thozha-screen-", suffix=".png")
    os.close(fd)
    os.chmod(path, 0o600)
    data.writeToFile_atomically_(path, True)
    return path
