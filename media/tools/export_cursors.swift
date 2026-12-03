// Writes the macOS pointer images the compositor draws, the same way Reframed
// does: the cursor PDF from HIServices when there is one, else NSCursor's image.
// Apple artwork: written to media/.build/cursors at build time, never committed.
// Usage: export_cursors OUT_DIR   (media/build.rb compiles and runs it)
import AppKit

_ = NSApplication.shared
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "media/.build/cursors")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let base = "/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/HIServices.framework/Versions/A/Resources/cursors"
let render = 8.0  // pixels per point in the written PNG

// Reframed's SystemCursorType raw values.
let types: [(Int, String, NSCursor, String?)] = [
  (0, "arrow", .arrow, nil),
  (1, "ibeam", .iBeam, "ibeamhorizontal"),
  (2, "pointinghand", .pointingHand, "pointinghand"),
  (3, "crosshair", .crosshair, "cross"),
  (4, "openhand", .openHand, "openhand"),
  (5, "closedhand", .closedHand, "closedhand"),
  (6, "resizeleftright", .resizeLeftRight, "resizeleftright"),
  (7, "resizeupdown", .resizeUpDown, "resizeupdown"),
  (8, "notallowed", .operationNotAllowed, "notallowed"),
]

var meta: [String: [String: Any]] = [:]
for (raw, name, cursor, dir) in types {
  let size = cursor.image.size
  let w = Int(ceil(size.width * render)), h = Int(ceil(size.height * render))
  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  ctx.interpolationQuality = .high
  var drewPDF = false
  if let dir, let doc = CGPDFDocument(URL(fileURLWithPath: "\(base)/\(dir)/cursor.pdf") as CFURL),
     let page = doc.page(at: 1) {
    let box = page.getBoxRect(.mediaBox)
    ctx.scaleBy(x: CGFloat(w) / box.width, y: CGFloat(h) / box.height)
    ctx.drawPDFPage(page)
    drewPDF = true
  }
  if !drewPDF {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    cursor.image.draw(in: NSRect(x: 0, y: 0, width: w, height: h), from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
  }
  let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
  try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("\(name).png"))
  meta[String(raw)] = ["name": name, "width_pt": size.width, "height_pt": size.height,
                       "hot_x_pt": cursor.hotSpot.x, "hot_y_pt": cursor.hotSpot.y, "px_per_pt": render]
}
let v = ProcessInfo.processInfo.operatingSystemVersion
meta["source"] = ["macos": "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"]
let json = try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])
try json.write(to: out.appendingPathComponent("cursors.json"))
print("wrote \(types.count) cursors to \(out.path)")
