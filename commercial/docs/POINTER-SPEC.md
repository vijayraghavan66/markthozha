# Thozha Pointer — Functional Specification (clean-room input)

This is the only input used to write `commercial/pointer`. It describes behaviour, not implementation.

## Visuals
- **Cursor:** an original slim dart in pearl white with a soft gradient and a thin dark outline. The hotspot is the exact tip. Size can be set from 0.6× to 2×.
- **Glow:** soft pearl shadow, strength 0–1, default 0.7.
- **Trail:** a short fading line (≤160 ms), shown only during fast movement. It can be turned off.
- **Click ripple:** one ring, 420 ms, cubic ease-out.
- **Target halo:** a rounded rectangle following the control's real Accessibility frame. A dark outer line plus a pearl inner line keeps it readable on light and dark apps without screen capture. The screen is never dimmed. Guidance halo: looser and softer. Execution halo: tight and bright.
- **Instruction panel:** compact, near-black, rounded corners. It shows a mode label (SHOW ME, YOUR TURN, EXPLAIN, DOING IT), a step title and up to 300 pt of wrapped text. It goes on whichever side of the target has the most room on that screen and never overlaps the target. If no full panel fits beside the target, omit the panel rather than cover the control.

## Motion
- A critically damped spring that can be interrupted (a new target keeps the current velocity). Execution moves are stiffer and faster than guidance moves. Speed can be set from 0.3× to 3×.
- Driven by the display's own refresh signal on every screen. It stops redrawing when nothing moves.
- Follows macOS's Reduce Motion setting by default (jumps straight to the target, no trail). This can be changed.

## Behaviour
- Never receives mouse input, never takes focus, has no Dock icon, and appears on every Space and alongside full-screen apps.
- Coordinates are global top-left points, the same system Accessibility uses, across all screens. It rebuilds itself when screens change.
- It's a renderer only. It reports `arrived` when the cursor settles, and `stats` with frame timing.

## Modes (the controller is responsible for these)
- **Show me:** point and highlight, then move on.
- **Guide me:** point, then wait for the user's action, confirmed by a fresh Accessibility check (e.g. the focused element or value changed). Re-target if the control moves or disappears.
- **Explain this:** highlight and show the explanation text, with no action.
- **Do it for me:** execution halo, with actions performed by the desktop agent after authorization.
