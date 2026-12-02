// Cut, zoom and draw the pointer onto raw screen captures, the way Reframed does.
//
// Tommy made the original Topkit videos in his Reframed fork (~/Projects/reframed):
// short clips butted together with hard cuts, zoom regions on top, and the system
// pointer drawn afterwards from recorded pointer data rather than baked into the
// capture. This is a port of the parts of Reframed's export those videos used, so
// a re-made video moves exactly like the old ones:
//
// - ZoomTimeline.zoomRect: keyframes interpolate 1/zoom with smootherstep
//   (6t^5 - 15t^4 + 10t^3); the crop origin is centre * (1 - visible).
// - ZoomTimeline.followCursor: optional pan that keeps the pointer in view.
// - SystemCursorRenderer: the macOS pointer image at cursorSize/24 of its point
//   size, scaled with the zoom, placed by its hot spot.
// - CursorRenderer.drawClickHighlight: a ring that grows from 0.5x to 2x the click
//   size over 0.4 s while fading out.
//
// Edit file (JSON), paths relative to the edit file:
//   { "fps": 31, "size": [5880, 3824], "duration": 23.14,
//     "cursor": {"size": 88, "click_size": 120, "click_color": [0,0,0], "show_clicks": true, "show": true},
//     "zoom": {"follow_default": true, "keyframes": [{"t": 0.35, "level": 1, "cx": 1, "cy": 0, "follow": false}]},
//     "clips": [{"src": "raw.mp4", "pointer": "raw.pointer.json", "start": 0, "end": 2.67, "src_in": 152.59}] }
// Pointer files use Reframed's cursor metadata format: samples {t, x, y, c?} with
// x, y as 0-1 of the captured screen from the top left; clicks {t, x, y}.
//
// Usage: compose EDIT.json OUT.mp4 [--width 1470] [--codec hevc|h264|prores] [--from S] [--to S]

import AppKit
import CoreGraphics
import Foundation
import ImageIO

// MARK: - edit file

struct Keyframe: Decodable {
  let t: Double
  let level: Double
  let cx: Double
  let cy: Double
  let follow: Bool?
}

struct Clip: Decodable {
  let src: String
  let pointer: String?
  let start: Double
  let end: Double
  let src_in: Double
  let cursor: Bool? // false: no pointer drawn over this clip (a still hold)
}

struct CursorSettings: Decodable {
  var show: Bool?
  var size: Double?
  var show_clicks: Bool?
  var click_size: Double?
  var click_color: [Double]?
}

struct ZoomSettings: Decodable {
  var follow_default: Bool?
  var keyframes: [Keyframe]?
}

struct Edit: Decodable {
  let fps: Double
  let size: [Int]
  let duration: Double?
  let cursor: CursorSettings?
  let zoom: ZoomSettings?
  let clips: [Clip]
}

struct Sample: Decodable {
  let t: Double
  let x: Double
  let y: Double
  let c: Int?
}

struct Click: Decodable {
  let t: Double
  let x: Double
  let y: Double
}

struct PointerFile: Decodable {
  let samples: [Sample]
  let clicks: [Click]?
}

// MARK: - zoom (ZoomTimeline.swift)

func smootherstep(_ t: Double) -> Double { t * t * t * (t * (t * 6 - 15) + 10) }
func softEase(_ t: Double) -> Double { -t * t * t + 2 * t * t }
func softClamp(_ v: Double, _ m: Double) -> Double {
  if v < m { return m * softEase(max(0, v / m)) }
  if v > 1 - m { return 1 - m * softEase(max(0, (1 - v) / m)) }
  return v
}

let fullRect = CGRect(x: 0, y: 0, width: 1, height: 1)

struct ZoomTimeline {
  let k: [Keyframe]
  let followDefault: Bool

  init(_ keyframes: [Keyframe], followDefault: Bool) {
    // stable sort: keyframes at the same time keep file order (hard cuts)
    k = keyframes.enumerated().sorted { a, b in
      a.element.t == b.element.t ? a.offset < b.offset : a.element.t < b.element.t
    }.map(\.element)
    self.followDefault = followDefault
  }

  static func rect(_ level: Double, _ cx: Double, _ cy: Double) -> CGRect {
    if level <= 1 { return fullRect }
    let v = 1 / level
    return CGRect(x: cx * (1 - v), y: cy * (1 - v), width: v, height: v)
  }

  func rect(at t: Double) -> CGRect {
    guard let first = k.first, let last = k.last else { return fullRect }
    if t <= first.t { return Self.rect(first.level, first.cx, first.cy) }
    if t >= last.t { return Self.rect(last.level, last.cx, last.cy) }
    var lo = 0
    var hi = k.count - 1
    while lo < hi - 1 {
      let mid = (lo + hi) / 2
      if k[mid].t <= t { lo = mid } else { hi = mid }
    }
    let k0 = k[lo]
    let k1 = k[hi]
    let span = k1.t - k0.t
    if span <= 0 { return Self.rect(k1.level, k1.cx, k1.cy) }
    let e = smootherstep((t - k0.t) / span)
    let inv = 1 / k0.level + (1 / k1.level - 1 / k0.level) * e
    let zoom = 1 / inv
    if zoom <= 1 { return fullRect }
    let cx = k0.cx + (k1.cx - k0.cx) * e
    let cy = k0.cy + (k1.cy - k0.cy) * e
    let v = 1 / zoom
    return CGRect(x: cx * (1 - v), y: cy * (1 - v), width: v, height: v)
  }

  func follows(at t: Double) -> Bool {
    guard !k.isEmpty else { return followDefault }
    var idx = 0
    for (i, kf) in k.enumerated() where kf.t <= t { idx = i }
    let next = k[min(idx + 1, k.count - 1)]
    return k[idx].follow ?? next.follow ?? followDefault
  }

  static func follow(_ r: CGRect, x: Double, y: Double) -> CGRect {
    guard r.width < 1 || r.height < 1 else { return r }
    let scale = 1 / min(r.width, r.height)
    let margin = min(0.3, 1 / (2 * scale) + 0.05)
    let cx = softClamp(x, margin)
    let cy = softClamp(y, margin)
    return CGRect(x: cx * (1 - r.width), y: cy * (1 - r.height), width: r.width, height: r.height)
  }
}

// MARK: - pointer (CursorMetadataProvider.swift)

final class Pointer {
  let samples: [Sample]
  let clicks: [Click]

  init(url: URL) throws {
    let f = try JSONDecoder().decode(PointerFile.self, from: Data(contentsOf: url))
    samples = f.samples
    clicks = f.clicks ?? []
  }

  private func upper(_ a: [Double], _ t: Double) -> Int {
    var lo = 0
    var hi = a.count
    while lo < hi {
      let m = (lo + hi) / 2
      if a[m] <= t { lo = m + 1 } else { hi = m }
    }
    return lo
  }

  private lazy var times: [Double] = samples.map(\.t)

  func at(_ t: Double) -> CGPoint {
    guard let first = samples.first, let last = samples.last else { return CGPoint(x: 0.5, y: 0.5) }
    let i = upper(times, t)
    if i <= 0 { return CGPoint(x: first.x, y: first.y) }
    if i >= samples.count { return CGPoint(x: last.x, y: last.y) }
    let a = samples[i - 1]
    let b = samples[i]
    let span = b.t - a.t
    let f = span <= 0 ? 0 : (t - a.t) / span
    return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
  }

  // Reframed: the shape of the sample at or before t; a sample without one is the arrow.
  func kind(_ t: Double) -> Int {
    let i = upper(times, t)
    return samples[max(0, min(samples.count - 1, i - 1))].c ?? 0
  }

  func activeClicks(_ t: Double, within: Double = 0.4) -> [(CGPoint, Double)] {
    clicks.compactMap { c in
      let e = t - c.t
      return e >= 0 && e <= within ? (CGPoint(x: c.x, y: c.y), e / within) : nil
    }
  }
}

// MARK: - pointer images (SystemCursorRenderer.swift)

struct Sprite {
  let image: CGImage
  let widthPt: Double
  let heightPt: Double
  let hotX: Double
  let hotY: Double
}

func loadSprites(_ dir: URL) throws -> [Int: Sprite] {
  let meta = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("cursors.json"))) as! [String: [String: Any]]
  var out: [Int: Sprite] = [:]
  for (k, m) in meta {
    guard let raw = Int(k), let name = m["name"] as? String else { continue }
    let url = dir.appendingPathComponent("\(name).png") as CFURL
    guard let src = CGImageSourceCreateWithURL(url, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
    func d(_ key: String) -> Double { (m[key] as? NSNumber)?.doubleValue ?? 0 }
    out[raw] = Sprite(image: img, widthPt: d("width_pt"), heightPt: d("height_pt"), hotX: d("hot_x_pt"), hotY: d("hot_y_pt"))
  }
  return out
}

// MARK: - ffmpeg pipes

func run(_ args: [String]) -> String {
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  p.arguments = args
  let pipe = Pipe()
  p.standardOutput = pipe
  p.standardError = FileHandle.nullDevice
  try! p.run()
  let data = pipe.fileHandleForReading.readDataToEndOfFile()
  p.waitUntilExit()
  return String(decoding: data, as: UTF8.self)
}

func probeSize(_ url: URL) -> (Int, Int) {
  let s = run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height", "-of", "csv=p=0", url.path])
  let parts = s.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",").compactMap { Int($0) }
  return (parts[0], parts[1])
}

final class ClipReader {
  let w: Int
  let h: Int
  let proc = Process()
  let handle: FileHandle
  var last: CGImage?

  init(src: URL, from: Double, dur: Double, fps: Double, w: Int, h: Int) throws {
    self.w = w
    self.h = h
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    // The stage's captures are variable frame rate: ScreenCaptureKit sends no
    // frame while the screen is still. Seeking the input would start the clip at
    // the first frame after `from` (a still stretch is lost and the shot runs
    // early), so start decoding well before it with the real timestamps kept,
    // fill the gaps with the frame on screen (fps), then cut at `from` on the
    // output side.
    proc.arguments = [
      "ffmpeg", "-v", "error", "-hwaccel", "videotoolbox", "-ss", String(format: "%.4f", max(0, from - 30)),
      "-copyts", "-i", src.path,
      "-vf", "fps=\(fps),scale=\(w):\(h):flags=lanczos",
      "-ss", String(format: "%.4f", from), "-t", String(format: "%.4f", dur),
      "-f", "rawvideo", "-pix_fmt", "rgba", "-",
    ]
    let pipe = Pipe()
    proc.standardOutput = pipe
    proc.standardError = FileHandle.nullDevice  // closing a clip early breaks the pipe on purpose
    handle = pipe.fileHandleForReading
    try proc.run()
  }

  func next() -> CGImage {
    let n = w * h * 4
    var data = Data(capacity: n)
    while data.count < n {
      let chunk = handle.readData(ofLength: n - data.count)
      if chunk.isEmpty { break }
      data.append(chunk)
    }
    if data.count == n {
      let provider = CGDataProvider(data: data as CFData)!
      last = CGImage(
        width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
    if last == nil {
      let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
      last = ctx.makeImage()
    }
    return last!
  }

  func close() {
    try? handle.close()
    proc.terminate()
    proc.waitUntilExit()
  }
}

// MARK: - main

var args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
  guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
  let v = args[i + 1]
  args.removeSubrange(i...(i + 1))
  return v
}
let widthArg = option("--width").flatMap(Int.init)
let codec = option("--codec") ?? "h264"
let tFrom = option("--from").flatMap(Double.init) ?? 0
let tTo = option("--to").flatMap(Double.init)
let cursorsDir = option("--cursors").map { URL(fileURLWithPath: $0) }
  ?? URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("cursors")
guard args.count == 2 else {
  FileHandle.standardError.write("usage: compose EDIT.json OUT.mp4 [--width W] [--codec hevc|h264|prores] [--from S] [--to S] [--cursors DIR]\n".data(using: .utf8)!)
  exit(2)
}
let editURL = URL(fileURLWithPath: args[0])
let outURL = URL(fileURLWithPath: args[1])
let base = editURL.deletingLastPathComponent()
let edit = try JSONDecoder().decode(Edit.self, from: Data(contentsOf: editURL))
let sprites = try loadSprites(cursorsDir)

let fps = edit.fps
let fullW = Double(edit.size[0])
let fullH = Double(edit.size[1])
let outW = (widthArg ?? edit.size[0]) / 2 * 2  // even: yuv420p needs it
let outH = Int((Double(outW) * fullH / fullW / 2).rounded()) * 2
let cur = edit.cursor ?? CursorSettings()
let zoom = ZoomTimeline(edit.zoom?.keyframes ?? [], followDefault: edit.zoom?.follow_default ?? false)
let deepest = max(1, (edit.zoom?.keyframes ?? []).map(\.level).max() ?? 1)
let clips = edit.clips.sorted { $0.start < $1.start }
let duration = edit.duration ?? clips.map(\.end).max() ?? 0
let tEnd = min(duration, tTo ?? duration)
let n0 = Int((tFrom * fps).rounded())
let n1 = Int((tEnd * fps).rounded())

func resolve(_ p: String) -> URL {
  let expanded = (p as NSString).expandingTildeInPath
  return expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : base.appendingPathComponent(expanded).standardizedFileURL
}

var enc = ["-c:v", "libx264", "-crf", "14", "-preset", "medium", "-pix_fmt", "yuv420p"]
if codec == "hevc" { enc = ["-c:v", "hevc_videotoolbox", "-q:v", "72", "-tag:v", "hvc1", "-pix_fmt", "yuv420p"] }
if codec == "prores" { enc = ["-c:v", "prores_videotoolbox", "-profile:v", "hq"] }
let sink = Process()
sink.executableURL = URL(fileURLWithPath: "/usr/bin/env")
sink.arguments = ["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgba", "-s", "\(outW)x\(outH)",
                  "-r", "\(fps)", "-i", "-"] + enc + ["-r", "\(fps)", "-movflags", "+faststart", outURL.path]
let sinkPipe = Pipe()
sink.standardInput = sinkPipe
try sink.run()
let sinkHandle = sinkPipe.fileHandleForWriting

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: outW * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.interpolationQuality = .high
// Work in top-left coordinates like the capture.
ctx.translateBy(x: 0, y: CGFloat(outH))
ctx.scaleBy(x: 1, y: -1)

var readerIndex = -1
var reader: ClipReader?
var pointers: [String: Pointer] = [:]
let clickColor = (cur.click_color ?? [0, 0, 0]).map { CGFloat($0) / 255 }

for n in n0..<n1 {
  let t = Double(n) / fps
  ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
  ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
  if let ci = clips.firstIndex(where: { $0.start <= t && t < $0.end }) {
    let c = clips[ci]
    let src = resolve(c.src)
    if ci != readerIndex {
      reader?.close()
      let (sw, sh) = probeSize(src)
      let ww = min(sw, Int((Double(outW) * deepest).rounded()))
      let wh = Int((Double(ww) * Double(sh) / Double(sw) / 2).rounded()) * 2
      reader = try ClipReader(src: src, from: c.src_in + (t - c.start), dur: c.end - t + 1 / fps, fps: fps, w: ww, h: wh)
      readerIndex = ci
    }
    let img = reader!.next()
    let srcT = c.src_in + (t - c.start)
    var ptr: Pointer?
    if let p = c.pointer {
      let key = resolve(p).path
      if pointers[key] == nil { pointers[key] = try Pointer(url: URL(fileURLWithPath: key)) }
      ptr = pointers[key]
    }
    var r = zoom.rect(at: t)
    if let ptr, r.width < 1, zoom.follows(at: t) {
      let p = ptr.at(srcT)
      r = ZoomTimeline.follow(r, x: p.x, y: p.y)
    }
    // Draw the zoom rect of the capture over the whole output.
    let ow = Double(outW)
    let oh = Double(outH)
    let drawRect = CGRect(x: -r.minX / r.width * ow, y: -r.minY / r.height * oh, width: ow / r.width, height: oh / r.height)
    ctx.saveGState()
    // CGContext draws images bottom-up; flip locally so the capture stays upright.
    ctx.translateBy(x: 0, y: drawRect.minY + drawRect.height)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(img, in: CGRect(x: drawRect.minX, y: 0, width: drawRect.width, height: drawRect.height))
    ctx.restoreGState()

    if let ptr, cur.show ?? true, c.cursor ?? true {
      let drawScale = ow / fullW
      let zscale = r.width < 1 ? 1 / r.width : 1
      if cur.show_clicks ?? true {
        for (p, progress) in ptr.activeClicks(srcT) {
          let px = (p.x - r.minX) / r.width * ow
          let py = (p.y - r.minY) / r.height * oh
          let size = (cur.click_size ?? 36) * drawScale * zscale
          let d = size * 0.5 + (size * 2 - size * 0.5) * progress
          let a = 1 - progress
          let circle = CGRect(x: px - d / 2, y: py - d / 2, width: d, height: d)
          ctx.setFillColor(CGColor(srgbRed: clickColor[0], green: clickColor[1], blue: clickColor[2], alpha: 0.25 * a))
          ctx.fillEllipse(in: circle)
          ctx.setStrokeColor(CGColor(srgbRed: clickColor[0], green: clickColor[1], blue: clickColor[2], alpha: 0.7 * a))
          ctx.setLineWidth(2)
          ctx.strokeEllipse(in: circle)
        }
      }
      if let s = sprites[ptr.kind(srcT)] ?? sprites[0] {
        let scale = (cur.size ?? 88) * drawScale * zscale / 24
        let p = ptr.at(srcT)
        let px = (p.x - r.minX) / r.width * ow
        let py = (p.y - r.minY) / r.height * oh
        let w = s.widthPt * scale
        let h = s.heightPt * scale
        ctx.saveGState()
        ctx.translateBy(x: px - s.hotX * scale, y: py - s.hotY * scale + h)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(s.image, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.restoreGState()
      }
    }
  }
  let bytes = UnsafeRawBufferPointer(start: ctx.data, count: outW * outH * 4)
  sinkHandle.write(Data(bytes))
  if n % 60 == 0 { FileHandle.standardError.write(String(format: "  %6.2fs / %.2fs\n", t, tEnd).data(using: .utf8)!) }
}
reader?.close()
try sinkHandle.close()
sink.waitUntilExit()
exit(sink.terminationStatus)
