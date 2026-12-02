// Films inside the demo VM. One process records the screen and plays the steps,
// on one clock, so the edit knows exactly when each shot starts.
//
// Records the way Reframed did for the 1.0 footage: the screen without the
// pointer, plus the pointer's position, shape and clicks at 120 Hz (Reframed's
// cursor metadata format), so the compositor draws a sharp pointer at any zoom.
// Input is posted as system events (the VM's guest agent, which runs this, holds
// Screen Recording, Accessibility and Post Event there).
//
//   take play PLAN.json                     # play steps, no recording
//   take record PLAN.json OUT_DIR NAME      # NAME.mp4, NAME.pointer.json, NAME.timing.json
//   take wallpaper IMAGE                    # desktop picture, every screen
//   take allow                              # press Allow on Topkit Dev's capture prompts,
//                                           # close notification banners
//   take ax [APP]                           # named controls on screen (Topkit Dev, front app)
//
// PLAN.json is a list of ops (media/stage/film.rb writes them):
//   {op: warp|move, x, y, dur}  or  {op: move, target: "toolbar.Pen", dur}
//   {op: down|up|rdown|rup}   {op: key, combo: "ctrl+shift+s"}
//   {op: type, text, cps}  {op: wait, s}  {op: scroll, lines, dur}
//   {op: trace, points: [[x, y, t]...]}  (follow a recorded path at its pace)
//   {op: front, app}  (bring an app forward)   {op: mark, name}  (a shot starts here)
//   {op: press, target}  (press every control of that name without the pointer, e.g. Close)
//   {op: window, app, x, y, w, h}  (place its front window; no x: fill the screen under the menu bar)
// Points are screen points, top left origin. A target names a control on screen
// by the name it carries for accessibility (its title, description or tooltip:
// "Pen" matches the tooltip "Pen (⌃⇧D)"; "export const*" any label starting
// "export const"), found when the step runs. A prefix
// says where to look: menubar.X is Topkit Dev's menu bar icon, everything else
// (toolbar., recordbar., player., menu.) is searched in Topkit Dev, then in the
// front app. Moves without dur take 0.45-0.85 s by distance (media/STYLE.md).

import AppKit
import AVFoundation
import CoreMedia
import ScreenCaptureKit

setvbuf(stdout, nil, _IOLBF, 0)
let fm = FileManager.default
func die(_ msg: String) -> Never {
  FileHandle.standardError.write("take: \(msg)\n".data(using: .utf8)!)
  exit(1)
}
func hostNow() -> Double { CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) }
func pause(_ s: Double) { if s > 0 { usleep(useconds_t(s * 1_000_000)) } }

// MARK: - input

let src = CGEventSource(stateID: .hidSystemState)
var pos = CGPoint(x: 735, y: 478)
var leftDown = false, rightDown = false
var heldFlags: CGEventFlags = [] // modifiers held across pointer events (`hold` / `release`)

func post(_ e: CGEvent?) { e?.post(tap: .cghidEventTap) }

func pointer(_ p: CGPoint) {
  let type: CGEventType = leftDown ? .leftMouseDragged : rightDown ? .rightMouseDragged : .mouseMoved
  let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: rightDown ? .right : .left)
  e?.flags = heldFlags
  post(e)
  pos = p
}

func button(_ down: Bool, right: Bool = false) {
  let type: CGEventType = right ? (down ? .rightMouseDown : .rightMouseUp) : (down ? .leftMouseDown : .leftMouseUp)
  let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: pos, mouseButton: right ? .right : .left)
  e?.setIntegerValueField(.mouseEventClickState, value: 1)
  e?.flags = heldFlags
  post(e)
  if right { rightDown = down } else { leftDown = down }
}

let keyCodes: [String: CGKeyCode] = [
  "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
  "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
  "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
  "p": 35, "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43,
  "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51, "backspace": 51,
  "esc": 53, "escape": 53, "cmd": 55, "shift": 56, "alt": 58, "option": 58, "ctrl": 59,
  "left": 123, "right": 124, "down": 125, "up": 126,
]
let modifierFlags: [String: CGEventFlags] = [
  "cmd": .maskCommand, "shift": .maskShift, "alt": .maskAlternate, "option": .maskAlternate, "ctrl": .maskControl,
]

// Hold a modifier down (e.g. Shift for the colour picker's multi-sample) until
// `release`: pointer and button events carry it meanwhile.
func hold(_ name: String, _ down: Bool) {
  guard let code = keyCodes[name], let flag = modifierFlags[name] else { die("not a modifier: \(name)") }
  if down { heldFlags.insert(flag) } else { heldFlags.remove(flag) }
  let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
  e?.type = .flagsChanged
  e?.flags = heldFlags
  post(e)
}

func key(_ combo: String) {
  let parts = combo.lowercased().split(separator: "+").map(String.init)
  var flags: CGEventFlags = []
  for p in parts { guard keyCodes[p] != nil else { die("unknown key \(p)") } }
  for p in parts.dropLast() {
    flags.insert(modifierFlags[p] ?? [])
    let e = CGEvent(keyboardEventSource: src, virtualKey: keyCodes[p]!, keyDown: true)
    e?.flags = flags
    post(e)
    pause(0.02)
  }
  let k = keyCodes[parts.last!]!
  for down in [true, false] {
    let e = CGEvent(keyboardEventSource: src, virtualKey: k, keyDown: down)
    e?.flags = flags
    post(e)
    pause(down ? 0.06 : 0.02)
  }
  for p in parts.dropLast().reversed() {
    flags.remove(modifierFlags[p] ?? [])
    let e = CGEvent(keyboardEventSource: src, virtualKey: keyCodes[p]!, keyDown: false)
    e?.flags = flags
    post(e)
    pause(0.02)
  }
}

func type(_ text: String, cps: Double) {
  for ch in text {
    var u = Array(String(ch).utf16)
    for down in [true, false] {
      let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
      e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: &u)
      post(e)
      pause(down ? 0.03 : 0)
    }
    pause(max(0.02, 1 / cps - 0.03))
  }
}

func smootherstep(_ t: Double) -> Double { t * t * t * (t * (t * 6 - 15) + 10) }
var arcSign = 1.0

// Eased move along a slight bow, like a hand; the bow alternates sides.
func glide(to: CGPoint, dur: Double) {
  let from = pos
  let dx = to.x - from.x, dy = to.y - from.y
  let dist = hypot(dx, dy)
  if dist < 0.5 || dur <= 0 { pointer(to); return }
  // Drags draw: keep them straight, as a hand does when it means to.
  let bow = leftDown || rightDown ? 0 : min(24, dist * 0.06) * arcSign
  if bow != 0 { arcSign = -arcSign }
  let nx = -dy / dist, ny = dx / dist
  let start = hostNow()
  while true {
    let u = min(1, (hostNow() - start) / dur)
    let e = smootherstep(u)
    let off = sin(Double.pi * e) * bow
    pointer(CGPoint(x: from.x + dx * e + nx * off, y: from.y + dy * e + ny * off))
    if u >= 1 { break }
    pause(1.0 / 120)
  }
}

// Follows recorded points [x, y, t] (t in seconds from the first point) on a
// Catmull-Rom curve through them, at their own pace: a hand-drawn path replayed.
func trace(_ pts: [[Double]]) {
  guard let first = pts.first else { return }
  let p = pts.map { CGPoint(x: $0[0], y: $0[1]) }, ts = pts.map { $0[2] - first[2] }
  let start = hostNow()
  var i = 0
  while true {
    let t = hostNow() - start
    while i < p.count - 2, t > ts[i + 1] { i += 1 }
    if t >= ts.last! || p.count == 1 { pointer(p.last!); break }
    let span = max(ts[i + 1] - ts[i], 1e-3), u = min(1, max(0, (t - ts[i]) / span))
    let p0 = p[max(i - 1, 0)], p1 = p[i], p2 = p[i + 1], p3 = p[min(i + 2, p.count - 1)]
    func cr(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
      let u = CGFloat(u)
      return 0.5 * (2 * b + (c - a) * u + (2 * a - 5 * b + 4 * c - d) * u * u + (3 * b - a - 3 * c + d) * u * u * u)
    }
    pointer(CGPoint(x: cr(p0.x, p1.x, p2.x, p3.x), y: cr(p0.y, p1.y, p2.y, p3.y)))
    pause(1.0 / 120)
  }
}

// Smooth pixel scroll: `lines` (negative scrolls the page down) eased over dur.
func scroll(lines: Int, dur: Double) {
  let total = Double(lines) * 40
  let steps = max(1, Int(dur * 60))
  var done = 0.0
  for i in 1...steps {
    let target = total * smootherstep(Double(i) / Double(steps))
    let d = Int32((target - done).rounded())
    if d != 0 {
      post(CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 1, wheel1: d, wheel2: 0, wheel3: 0))
      done += Double(d)
    }
    pause(dur / Double(steps))
  }
}

// An app by name, or by the start of its name ("Nova" is "Nova — waveform-app").
func appPath(_ app: String) -> String {
  for dir in [NSHomeDirectory() + "/Applications", "/Applications"] {
    let names = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
    if names.contains(app + ".app") { return dir + "/" + app + ".app" }
    if let n = names.first(where: { $0.hasPrefix(app + " ") && $0.hasSuffix(".app") }) { return dir + "/" + n }
  }
  return app
}

func running(_ app: String) -> NSRunningApplication? {
  let apps = NSWorkspace.shared.runningApplications
  return apps.first { $0.localizedName == app } ?? apps.first { $0.localizedName?.hasPrefix(app + " ") == true }
}

func front(_ app: String) {
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
  p.arguments = ["-a", appPath(app)]
  try? p.run()
  p.waitUntilExit()
}

// MARK: - targets (Accessibility)

func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
  var v: CFTypeRef?
  return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
}

func frameOf(_ e: AXUIElement) -> CGRect? {
  guard let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute) else { return nil }
  var pt = CGPoint.zero, sz = CGSize.zero
  AXValueGetValue(p as! AXValue, .cgPoint, &pt)
  AXValueGetValue(s as! AXValue, .cgSize, &sz)
  return sz.width > 0 && sz.height > 0 ? CGRect(origin: pt, size: sz) : nil
}

func labels(_ e: AXUIElement) -> [String] {
  [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXValueAttribute].compactMap { attr(e, $0) as? String }
}

// A name ending in * matches any label that starts with the rest ("export const tokens*").
func matches(_ label: String, _ name: String) -> Bool {
  if name.hasSuffix("*") { return label.hasPrefix(String(name.dropLast())) }
  return label == name || label.hasPrefix(name + " (")
}

func appElement(_ name: String) -> AXUIElement? {
  running(name).map { AXUIElementCreateApplication($0.processIdentifier) }
}

// macOS asks again, now and then, whether Topkit Dev may "bypass the system
// private window picker" (UserNotificationCenter alerts that stay until
// answered). The stage has already granted it: press Allow on any that are up.
// Returns how many were pressed.
func allowCapturePrompts() -> Int {
  var pressed = 0
  for a in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.UserNotificationCenter") {
    let el = AXUIElementCreateApplication(a.processIdentifier)
    for w in (attr(el, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
      let text = flatText(w)
      guard text.contains("Topkit Dev"), text.contains("window picker") else { continue }
      var queue = [w]
      while !queue.isEmpty {
        let e = queue.removeFirst()
        if (attr(e, kAXRoleAttribute) as? String) == kAXButtonRole, labels(e).contains("Allow") {
          AXUIElementPerformAction(e, kAXPressAction as CFString)
          pressed += 1
          break
        }
        queue += (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
      }
    }
  }
  return pressed
}

// Notification banners left up (e.g. "Login Item Added" after the stills scene
// turns Launch on Login on) would show in later takes: close them.
func closeBanners() -> Int {
  var closed = 0
  for a in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui") {
    var queue = [AXUIElementCreateApplication(a.processIdentifier)]
    var n = 0
    while !queue.isEmpty, n < 2000 {
      let e = queue.removeFirst()
      n += 1
      var names: CFArray?
      if AXUIElementCopyActionNames(e, &names) == .success, let acts = names as? [String],
         let close = acts.first(where: { $0.contains("Close") }) {
        AXUIElementPerformAction(e, close as CFString)
        closed += 1
        continue
      }
      queue += (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }
  }
  return closed
}

func flatText(_ root: AXUIElement) -> String {
  var out = "", queue = [root], n = 0
  while !queue.isEmpty, n < 300 {
    let e = queue.removeFirst()
    n += 1
    out += labels(e).joined(separator: " ") + " "
    queue += (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
  }
  return out
}

// Breadth first, so the outermost match wins; only things on screen count.
func search(_ root: AXUIElement, _ name: String) -> CGRect? {
  var queue = [root]
  var seen = 0
  while !queue.isEmpty, seen < 6000 {
    let e = queue.removeFirst()
    seen += 1
    if labels(e).contains(where: { matches($0, name) }), let f = frameOf(e) { return f }
    queue += (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
  }
  return nil
}

func resolve(_ target: String) -> CGPoint {
  var kind = "", name = target
  if let dot = target.firstIndex(of: "."), ["toolbar", "recordbar", "player", "menu", "menubar"].contains(String(target[..<dot])) {
    kind = String(target[..<dot])
    name = String(target[target.index(after: dot)...])
  }
  name = name.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
  for _ in 0..<30 {
    if kind == "menubar" {
      if let app = appElement(name == "Topkit" ? "Topkit Dev" : name), let bar = attr(app, "AXExtrasMenuBar"),
         let item = (attr(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement])?.first, let f = frameOf(item) {
        return CGPoint(x: f.midX, y: f.midY)
      }
    } else {
      var roots = [appElement("Topkit Dev")].compactMap { $0 }
      if let front = NSWorkspace.shared.frontmostApplication { roots.append(AXUIElementCreateApplication(front.processIdentifier)) }
      for r in roots { if let f = search(r, name) { return CGPoint(x: f.midX, y: f.midY) } }
    }
    pause(0.1)
  }
  die("target \(target) not on screen")
}

func pressAll(_ name: String) {
  guard let app = appElement("Topkit Dev") else { return }
  var queue = [app]
  var hits: [AXUIElement] = []
  while !queue.isEmpty, hits.count < 50 {
    let e = queue.removeFirst()
    if labels(e).contains(where: { matches($0, name) }) { hits.append(e) }
    queue += (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
  }
  for h in hits { AXUIElementPerformAction(h, kAXPressAction as CFString); pause(0.15) }
}

func autoDur(_ to: CGPoint) -> Double {
  0.45 + 0.4 * min(hypot(to.x - pos.x, to.y - pos.y), 800) / 800
}

// Places an app's front window (Accessibility).
func window(_ app: String, _ r: CGRect?) {
  var found = running(app)
  for _ in 0..<50 where found == nil {
    pause(0.1)
    found = running(app)
  }
  guard let ra = found else { die("\(app) is not running") }
  let ax = AXUIElementCreateApplication(ra.processIdentifier)
  var v: CFTypeRef?
  var wins: [AXUIElement] = []
  for _ in 0..<50 {
    AXUIElementCopyAttributeValue(ax, kAXWindowsAttribute as CFString, &v)
    wins = (v as? [AXUIElement]) ?? []
    if !wins.isEmpty { break }
    pause(0.1)
  }
  guard let w = wins.first else { die("\(app) has no window") }
  let frame: CGRect = r ?? {
    let s = NSScreen.screens[0]
    let vf = s.visibleFrame
    return CGRect(x: vf.minX, y: s.frame.height - vf.maxY, width: vf.width, height: vf.height)
  }()
  var p = frame.origin
  var sz = frame.size
  AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
  AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &sz)!)
  AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
}

struct Op: Decodable {
  let op: String
  let x: Double?, y: Double?, dur: Double?, s: Double?
  let combo: String?, text: String?, cps: Double?, lines: Int?, app: String?, name: String?
  let w: Double?, h: Double?, target: String?, dx: Double?, dy: Double?
  let points: [[Double]]?
}

func play(_ ops: [Op], mark: (String) -> Void) {
  var marked = hostNow()
  for o in ops {
    switch o.op {
    case "warp": pointer(CGPoint(x: o.x!, y: o.y!))
    case "move":
      var to = o.target.map(resolve) ?? CGPoint(x: o.x!, y: o.y!)
      to.x += o.dx ?? 0
      to.y += o.dy ?? 0
      glide(to: to, dur: o.dur ?? autoDur(to))
    case "trace": trace(o.points!)
    case "down": button(true)
    case "up": button(false)
    case "rdown": button(true, right: true)
    case "rup": button(false, right: true)
    case "key": key(o.combo!)
    case "hold": hold(o.combo!, true)
    case "release": hold(o.combo!, false)
    case "type": type(o.text!, cps: o.cps ?? 12)
    case "wait": pause(o.s ?? 0)
    case "scroll": scroll(lines: o.lines ?? 0, dur: o.dur ?? 1)
    case "front": front(o.app!)
    case "mark": marked = hostNow(); mark(o.name!)
    case "until": pause(marked + (o.s ?? 0) - hostNow()) // `s` seconds after the last mark
    case "press": pressAll(o.target!)
    case "shell": // debugging: run a command mid-plan (e.g. screencapture)
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/bin/zsh")
      p.arguments = ["-c", o.text!]
      try? p.run()
      p.waitUntilExit()
    case "window":
      window(o.app!, o.x.map { CGRect(x: $0, y: o.y!, width: o.w!, height: o.h!) })
    default: die("unknown op \(o.op)")
    }
  }
}

// MARK: - pointer shape (Reframed CursorMetadataRecorder.detectCursorType)

func pixels(_ image: NSImage) -> Data? {
  let s = 32
  guard let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
        let ptr = ctx.data else { return nil }
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
  image.draw(in: NSRect(x: 0, y: 0, width: s, height: s), from: .zero, operation: .sourceOver, fraction: 1)
  NSGraphicsContext.restoreGraphicsState()
  return Data(bytes: ptr, count: s * s * 4)
}

var known: [Data: Int] = [:]
var lastCursor: ObjectIdentifier?
var lastType = 0
func cursorType() -> Int {
  guard let cur = NSCursor.currentSystem else { return 0 }
  let id = ObjectIdentifier(cur)
  if id == lastCursor { return lastType }
  lastCursor = id
  lastType = pixels(cur.image).flatMap { known[$0] } ?? 0
  return lastType
}

// MARK: - recording

final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
  let videoURL: URL
  var stream: SCStream?
  var writer: AVAssetWriter?
  var input: AVAssetWriterInput?
  var started = false
  var lastPTS = CMTime.zero
  var lastSample: CMSampleBuffer?
  var frames = 0
  let lock = NSLock()
  var samples: [[String: Any]] = []
  var clicks: [[String: Any]] = []
  var startHost = 0.0
  var screen = CGRect.zero
  var shape = 0
  var wasDown = false
  let firstFrame = DispatchSemaphore(value: 0)

  init(videoURL: URL) { self.videoURL = videoURL }

  func start() async {
    let content: SCShareableContent
    do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) } catch {
      die("no screen access (Screen Recording not allowed?): \(error.localizedDescription)")
    }
    guard let display = content.displays.first else { die("no display") }
    let scale = Double(NSScreen.main?.backingScaleFactor ?? 2)
    screen = CGRect(x: 0, y: 0, width: Double(display.width), height: Double(display.height))
    let cfg = SCStreamConfiguration()
    cfg.width = Int(Double(display.width) * scale)
    cfg.height = Int(Double(display.height) * scale)
    cfg.showsCursor = false
    cfg.minimumFrameInterval = CMTime(value: 1, timescale: 60)
    cfg.pixelFormat = kCVPixelFormatType_32BGRA
    cfg.queueDepth = 8
    cfg.colorSpaceName = CGColorSpace.sRGB
    let filter = SCContentFilter(display: display, excludingWindows: [])

    try? fm.removeItem(at: videoURL)
    let w = try! AVAssetWriter(outputURL: videoURL, fileType: .mp4)
    // A VM has no hardware video encoder; H.264 in software at a high rate keeps
    // the small UI text sharp through the later zooms.
    let settings: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: cfg.width, AVVideoHeightKey: cfg.height,
      AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 80_000_000,
                                        AVVideoExpectedSourceFrameRateKey: 60,
                                        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
    ]
    let inp = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    inp.expectsMediaDataInRealTime = true
    guard w.canAdd(inp) else { die("writer refused H.264 input") }
    w.add(inp)
    writer = w
    input = inp

    let s = SCStream(filter: filter, configuration: cfg, delegate: self)
    try! s.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "frames"))
    do { try await s.startCapture() } catch { die("startCapture: \(error.localizedDescription)") }
    stream = s
    print("capturing \(cfg.width)x\(cfg.height)")
  }

  func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen, sb.isValid,
          let att = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
          let raw = att[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
          let w = writer, let inp = input else { return }
    let pts = CMSampleBufferGetPresentationTimeStamp(sb)
    lock.lock()
    let first = !started
    if first {
      started = true
      startHost = CMTimeGetSeconds(pts)
      w.startWriting()
      w.startSession(atSourceTime: pts)
    }
    lock.unlock()
    if inp.isReadyForMoreMediaData {
      inp.append(sb)
      lastPTS = pts
      lastSample = sb
      frames += 1
    }
    if first { firstFrame.signal() }
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) { die("stream stopped: \(error.localizedDescription)") }

  var now: Double { hostNow() - startHost }

  // 120 Hz: position (0-1 of the screen, top left), shape, button.
  func sample() {
    lock.lock()
    defer { lock.unlock() }
    guard started else { return }
    let t = now
    let p = NSEvent.mouseLocation
    let x = p.x / screen.width
    let y = (screen.height - p.y) / screen.height
    let down = NSEvent.pressedMouseButtons & 1 != 0
    if down && !wasDown { clicks.append(["t": t, "x": x, "y": y, "button": 0]) }
    wasDown = down
    samples.append(["t": t, "x": x, "y": y, "p": down, "c": shape])
  }

  func finish(pointerURL: URL) async {
    try? await stream?.stopCapture()
    // ScreenCaptureKit sends no frame while the screen is still, so a take that
    // ends on a still (the hero's hold) would stop at the last change. Repeat the
    // last frame at the stop time so the file runs to the end of the take.
    let end = CMClockGetTime(CMClockGetHostTimeClock())
    lock.withLock {
      if let sb = lastSample, let inp = input, CMTimeCompare(end, lastPTS) > 0 {
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: end, decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        if CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sb, sampleTimingEntryCount: 1,
                                                 sampleTimingArray: &timing, sampleBufferOut: &copy) == noErr,
           let c = copy {
          for _ in 0..<50 where !inp.isReadyForMoreMediaData { usleep(20_000) }
          if inp.isReadyForMoreMediaData, inp.append(c) { lastPTS = end; frames += 1 }
        }
      }
      input?.markAsFinished()
    }
    if let w = writer, w.status == .writing {
      w.endSession(atSourceTime: lastPTS)
      await w.finishWriting()
    }
    let meta: [String: Any] = lock.withLock {
      [
        "version": 1, "sampleRateHz": 120, "displayScale": NSScreen.main?.backingScaleFactor ?? 2,
        "captureAreaWidth": screen.width, "captureAreaHeight": screen.height,
        "samples": samples, "clicks": clicks, "keystrokes": [Any](),
      ]
    }
    try? JSONSerialization.data(withJSONObject: meta).write(to: pointerURL)
    print("wrote \(frames) frames, \(samples.count) pointer samples")
  }
}

// MARK: - main

let args = CommandLine.arguments
if args.count >= 2, args[1] == "windows" {
  // Debugging: every window the window server knows, front to back.
  let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
  for w in list {
    let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    print(w[kCGWindowOwnerName as String] ?? "?", "#\(w[kCGWindowNumber as String] ?? "?")",
          "layer", w[kCGWindowLayer as String] ?? "?", "alpha", w[kCGWindowAlpha as String] ?? "?",
          "onscreen", w[kCGWindowIsOnscreen as String] ?? false,
          "at", b["X"] ?? "?", b["Y"] ?? "?", b["Width"] ?? "?", b["Height"] ?? "?",
          w[kCGWindowName as String] ?? "")
  }
  exit(0)
}

if args.count >= 2, args[1] == "allow" {
  // Stacked prompts: only the front one takes the press, so go until none are left.
  var total = 0
  for _ in 0..<8 {
    let n = allowCapturePrompts()
    if n == 0 { break }
    total += n
    pause(0.8)
  }
  print("allowed", total, "closed banners", closeBanners())
  exit(0)
}

if args.count >= 2, args[1] == "flags" {
  print("hid", String(CGEventSource.flagsState(.hidSystemState).rawValue, radix: 16),
        "session", String(CGEventSource.flagsState(.combinedSessionState).rawValue, radix: 16))
  for b: CGMouseButton in [.left, .right] {
    print("button", b.rawValue, "hid", CGEventSource.buttonState(.hidSystemState, button: b),
          "session", CGEventSource.buttonState(.combinedSessionState, button: b))
  }
  for k: CGKeyCode in [54, 55, 56, 58, 59, 60, 61, 62, 63] where CGEventSource.keyState(.hidSystemState, key: k) {
    print("key down:", k)
  }
  exit(0)
}
if args.count >= 2, args[1] == "ax" {
  var roots: [(String, AXUIElement)] = []
  if args.count > 2 { if let a = appElement(args[2]) { roots.append((args[2], a)) } } else {
    if let a = appElement("Topkit Dev") { roots.append(("Topkit Dev", a)) }
    if let f = NSWorkspace.shared.frontmostApplication { roots.append((f.localizedName ?? "?", AXUIElementCreateApplication(f.processIdentifier))) }
  }
  for (n, r) in roots {
    print("== \(n)")
    var queue = [(r, 0)]
    var seen = 0
    while !queue.isEmpty, seen < 4000 {
      let (e, d) = queue.removeFirst()
      seen += 1
      let ls = labels(e).filter { !$0.isEmpty }
      if !ls.isEmpty, let f = frameOf(e) {
        let role = (attr(e, kAXRoleAttribute) as? String) ?? ""
        print(String(format: "%@ %@ [%.0f, %.0f] %.0fx%.0f", role, ls.map { "\"\($0.prefix(40))\"" }.joined(separator: " "), f.midX, f.midY, f.width, f.height))
      }
      if d < 30 { queue += ((attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []).map { ($0, d + 1) } }
    }
  }
  exit(0)
}
guard args.count >= 3, ["play", "record", "wallpaper"].contains(args[1]) else {
  die("usage: take play PLAN.json | take record PLAN.json OUT_DIR NAME | take wallpaper IMAGE")
}
if args[1] == "wallpaper" {
  let url = URL(fileURLWithPath: args[2])
  for s in NSScreen.screens {
    do { try NSWorkspace.shared.setDesktopImageURL(url, for: s, options: [.imageScaling: NSImageScaling.scaleAxesIndependently.rawValue]) } catch {
      die("wallpaper: \(error.localizedDescription)")
    }
  }
  exit(0)
}
let ops: [Op]
do { ops = try JSONDecoder().decode([Op].self, from: Data(contentsOf: URL(fileURLWithPath: args[2]))) } catch {
  die("plan: \(error)")
}
// Start from wherever the pointer is.
if let loc = CGEvent(source: nil)?.location { pos = loc }

if args[1] == "play" {
  play(ops) { _ in }
  exit(0)
}

guard args.count >= 5 else { die("usage: take record PLAN.json OUT_DIR NAME") }
let outDir = URL(fileURLWithPath: args[3])
let name = args[4]
try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
for (c, t) in [(NSCursor.arrow, 0), (.iBeam, 1), (.pointingHand, 2), (.crosshair, 3), (.openHand, 4),
               (.closedHand, 5), (.resizeLeftRight, 6), (.resizeUpDown, 7), (.operationNotAllowed, 8)] {
  if let p = pixels(c.image) { known[p] = t }
}
let rec = Recorder(videoURL: outDir.appendingPathComponent("\(name).mp4"))
Task {
  await rec.start()
  // On the main run loop: this task resumes on another thread, where a timer never fires.
  for (interval, tick) in [(1.0 / 120, { rec.sample() }), (1.0 / 60, { rec.shape = cursorType() })] {
    RunLoop.main.add(Timer(timeInterval: interval, repeats: true) { _ in tick() }, forMode: .common)
  }
  // A capture prompt mid-take spoils the footage: press Allow and note when, so
  // film.rb can say which shot to look at.
  let promptLock = NSLock()
  var prompts: [Double] = []
  Thread.detachNewThread {
    while true {
      if allowCapturePrompts() > 0 { promptLock.lock(); prompts.append(rec.now); promptLock.unlock() }
      pause(0.5)
    }
  }
  Thread.detachNewThread {
    rec.firstFrame.wait()
    pause(0.3)
    var marks: [String: Double] = [:]
    var order: [String] = []
    play(ops) { n in marks[n] = rec.now; order.append(n) }
    pause(0.5)
    promptLock.lock()
    let timing: [String: Any] = ["video": "\(name).mp4", "pointer": "\(name).pointer.json",
                                 "shots": marks, "order": order, "capture_prompts": prompts]
    promptLock.unlock()
    try? JSONSerialization.data(withJSONObject: timing, options: [.prettyPrinted, .sortedKeys])
      .write(to: outDir.appendingPathComponent("\(name).timing.json"))
    Task {
      await rec.finish(pointerURL: outDir.appendingPathComponent("\(name).pointer.json"))
      exit(0)
    }
  }
}
app.run()
