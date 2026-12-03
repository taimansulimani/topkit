# Demo stage: a headless macOS VM

New footage is filmed inside a macOS virtual machine on this Mac, never on
Tommy's screen: no window opens on the host, and the VM has its own clipboard,
Topkit Dev and permissions. Zooms, follow-the-pointer, the drawn pointer and
click rings are added afterwards by `media/build.rb` from the scene file and the
recorded pointer path; Reframed is only the 1.0 reference the results are
checked against (`--reference`).

## Files

- `stage.rb`: runs the VM (`topkit-stage`, a Tart clone of
  `ghcr.io/cirruslabs/macos-tahoe-base`, macOS 26) headless with
  `tart run --no-graphics --no-audio`, sends commands over the Tart guest agent
  (`tart exec`) and files through a shared folder (`media/.build/share`).
- `guest-setup.sh`: one-off setup inside the VM (see Stage state).
- `take.swift`: the in-VM tool. `take record` records the screen with
  ScreenCaptureKit (pointer hidden), logs the pointer at about 120 Hz and plays
  the scene's steps on the same clock as posted mouse and key events (paths
  traced from Tommy's footage with `trace`, modifiers held with `hold`);
  `take play` plays steps without recording; `take ax` lists the controls `take`
  can aim at by name (a name ending in `*` matches by its start); `take allow`
  answers macOS's capture prompt and closes notification banners.
- `capture-approvals.py`: marks Topkit Dev as approved for screen capture
  (run by `guest-setup.sh` and before every take).
- `display.swift`: sets the VM's display to 1470 x 956 points at 2x.
- `film.rb`: turns a scene (`media/scenes/<id>.yaml`) into one take, or for a
  stills scene (`stills:`, screenshot 4) into window captures.

The capture is variable frame rate (ScreenCaptureKit sends no frame while the
screen is still), so `media/tools/compose.swift` seeks it by timestamp and
resamples to the scene's fps rather than counting frames. `take` repeats the
last frame when it stops, so a take that ends on a still (the hero's hold) runs
to its end. Clicks and drags add a short press and settle of their own
(`film.rb`); a drag's `lead: 0` skips the move to `from` when the pointer is
already there, and `at: 7.25` waits until 7.25 s after the shot's mark, so a
scene timed to 1.0 (the hero) lands each event on time whatever the steps cost.

## Use

```bash
media/stage/stage.rb prepare      # once: build Topkit Dev, set up the VM, reboot, make the web apps
media/build.rb record-annotated --capture         # one asset; no id: every scene
media/build.rb --install                          # copy the built files into place
media/stage/film.rb media/scenes/record-annotated.yaml --try SHOT... [--ready]   # work out a shot
```

## Stage state

- Black wallpaper, dark mode, en-GB, 24-hour clock with date, Dock hidden, no
  desktop icons (recordings save to the Desktop), no keyboard focus rings,
  scroll bars only while scrolling (as on a trackpad Mac, and in 1.0). A
  scene's `stage:` can set its own `wallpaper` (the hero uses tk_draw's last
  frame), hide the menu bar (`menu_bar: false`) and write Topkit Dev settings
  before it launches (`defaults:`).
- Clock 16 Aug 2026 09:31, set by `ready` before every take (network time off).
- Topkit Dev (Debug build, `com.topkit.app.dev`) in `/Applications`, allowed
  Screen Recording, Accessibility, auto-paste, Microphone and Speech; recordings
  save to the Desktop (granted once by `prepare`).
- Topkit Dev settings for filming: the clipboard menu is not hidden from screen
  capture (it is by default), picking a clipboard item pastes it, Subtitles off
  (the VM has no microphone). Every take starts with Clicks off, the default
  red pen and white halo, Launch on Login off, and an empty clipboard history.
- Clipboard seeded with `scripts/seed-clipboard.sh` and `scripts/seed-assets`
  before every take, so every take shows the same items.
- Demo apps from `~/Projects/demo-apps`, served on `127.0.0.1:8935` and made
  into Safari web apps inside the VM (File > Add to Dock), placed by the scene.

## Known VM quirks

- macOS asks again, now and then, whether Topkit Dev may "bypass the system
  private window picker", and the prompt stays up until answered. `ready`
  re-approves it and presses Allow on any that are up; if one appears during a
  take, `take` presses Allow and `film.rb` stops with the shot it landed in:
  film again. (replayd writes its approvals back when it quits, so it is killed
  hard before they are rewritten.)
- macOS 26 reads the menu bar's auto-hide only when an app launches: `ready`
  restarts Finder when a scene changes it.
- Tart's VNC server crashed on reconnect, so the VM runs without one; input is
  posted inside the guest instead.
