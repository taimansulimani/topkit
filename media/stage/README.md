# Demo stage: a headless macOS VM

New footage is filmed inside a macOS virtual machine on this Mac, never on
Tommy's screen: no window opens on the host, and the VM has its own clipboard,
Topkit Dev and permissions.

## Status

Not built yet. The VM tool (Tart, `cirruslabs/tart` 2.42.0, notarised by Cirrus
Labs) is downloaded but Claude Code's permission check refused to run it. Until
it is allowed, `media/build.rb ID --capture` cannot film; everything after
filming (edit, compose, frame, deliver, compare) runs and is checked against the
1.0 files with `--reference`.

## Plan

- **Image:** `ghcr.io/cirruslabs/macos-tahoe-base:latest` (macOS 26 Tahoe, the
  menu bar in the 1.0 footage), 27.1 GB download, 50 GB sparse disk. Admin user
  with SSH and passwordless sudo.
- **Run headless:** `tart run topkit-stage --no-graphics --vnc-experimental`.
  The display is set to 2940 x 1912 pixels at 2x (`tart set --display`), so the
  desktop is 1470 x 956 points like Tommy's.
- **Input:** pointer and keys go in through the VM's virtual hardware over the
  VNC port Tart opens on localhost, so the guest sees real HID events and needs no
  Accessibility grant for them. The driver eases every move (smootherstep, small
  arc) and logs pointer samples at 120 Hz and clicks in Reframed's metadata format
  (`<shot>.pointer.json`).
- **Capture:** a ScreenCaptureKit recorder inside the guest, pointer hidden, 60
  fps, started over SSH, writing `<shot>.mp4`; its Screen Recording grant is
  approved once in System Settings inside the VM through the VNC input. The
  compositor draws the pointer afterwards, as Reframed did.
- **Stage state:** black wallpaper; clock pinned to 16 Aug 09:31 (`systemsetup
  -setusingnetworktime off`, `date`); Topkit Dev (Debug build, `com.topkit.app.dev`)
  copied to `/Applications/Topkit Dev.app` with Screen Recording and auto-paste
  allowed; clipboard seeded with `scripts/seed-clipboard.sh` and
  `scripts/seed-assets`; demo apps served from `127.0.0.1:8935` and opened as
  Safari web apps at the 1.0 sizes and positions.
- **Snapshot:** once staged, the VM is cloned (`tart clone topkit-stage
  topkit-stage-clean`) so every shot starts from the same state.
