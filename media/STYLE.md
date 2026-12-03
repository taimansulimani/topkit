# How the 1.0 media looks and moves

Read off Tommy's originals: the Reframed projects in `~/Reframed` (`1.frm`, `2.frm`,
`3.frm`: the exact edit, kept as `media/reference/*.edit.json`), their pointer data
(120 Hz samples, clicks, keys) and the exported files. The scene files and
`media/tools/compose.swift` follow these numbers.

## Capture

- Screen 1470 x 956 points at 2x, recorded with the pointer hidden. Site videos are
  the Reframed export at 5880 x 3824 (4 pixels per point), HEVC, about 4.5 Mbps.
- Black desktop, Tahoe menu bar reading **16 Aug 09:31** (clipboard footage) or
  20-21 Aug (annotate, record). Menu bar extras: Topkit, screen-sharing indicator,
  Control Centre, clock.
- Demo apps from `~/Projects/demo-apps` as Safari web apps (Orbit, Ledger, Waveform,
  Gather, Nova, Pulse), served from `127.0.0.1:8935`.
- Frame rate of the export follows the capture: 32, 33 and 31 fps.

## Edit rhythm

- Every video is **short shots butted together with hard cuts**: 4, 8 and 13 shots
  for 15.7 s, 26 s and 23.1 s. Shots run 1.1 to 5.1 s, median about 2 s.
- No transitions between shots (Reframed "none").
- Most shots carry **one zoom** chosen for what the shot shows:
  - level 1.5 to 3.7 (median 2), on a corner or edge more often than the middle
    (centre (1, 0) = top right, (0, 0.22) = left edge, (1, 1) = bottom right);
  - either a **hard cut in** at the shot's first frame, or an **eased zoom in over
    0.5 s** starting 0.35 to 1.3 s into the shot;
  - held to the end of the shot, then a **hard cut out** with the cut;
  - one eased zoom out (0.5 s) in the record video, before its last shot.
- Zoom easing: smootherstep (6t^5 - 15t^4 + 10t^3) on 1/zoom, crop origin at
  centre x (1 - 1/zoom). One shot follows the pointer (badge menu, 3.7x).

## Pointer

- macOS system pointer drawn after capture at Reframed size 88 (88/24 of its point
  size against the 5880 canvas), changing shape with the app (arrow, hand, I-beam,
  crosshair, resize).
- Click rings: black, 25% fill and 70% outline, growing from 0.5x to 2x of 120 px
  (record) or 180 px (clipboard, annotate) over 0.4 s while fading. On the dark UI
  they read as a soft dark pulse.
- Pace, from 35 pointer moves in the used footage:
  - short moves (40-150 pt): about 0.9 s, slow and deliberate;
  - medium (150-400 pt): about 0.5 s, about 430 pt/s;
  - long (400-800 pt): about 0.8 s, about 620 pt/s.
  - Pause between moves: 0.2-0.4 s (median 0.32 s).
  - Stop to click: 0.04-0.33 s (median 0.12 s). Click to next move: median 0.25 s.

Scripted moves use smootherstep easing over these durations, with a small arc so
paths are not ruler-straight, and holds long enough to read each result (0.6-1.2 s)
before the cut.

## Delivery

- App Store previews: 1920 x 1080, 30 fps, H.264 High at 11 Mbps CBR, silent stereo
  AAC 256 kbps (App Store Connect rejects a preview without audio), under 30 s. The
  capture sits in a 1390 x 904 well at (265, 136) under the Topkit wordmark, headline
  and caption (`media/lib/frame.rb`, from `frame.py`).
- App Store screenshots: 2880 x 1800, the same frame scaled 1.5x, one frame of the
  footage in the well (record video: frame 108).
- README GIFs: 720 x 468, 10 fps, same length as the video.
- The 1.0 frame's headline and wordmark rendered in Helvetica, not Source Sans 3
  (its semibold file was missing at render time); kept as is so old and new match.
