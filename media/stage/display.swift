// Inside the demo VM: list the main display's modes, or switch to one.
//   display list | display set 1470 956   (points; picks the 2x mode)
import CoreGraphics
import Foundation

let d = CGMainDisplayID()
let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
let modes = (CGDisplayCopyAllDisplayModes(d, opts) as? [CGDisplayMode]) ?? []
let a = CommandLine.arguments
if a.count >= 4, a[1] == "set", let w = Int(a[2]), let h = Int(a[3]) {
  guard let m = modes.filter({ $0.width == w && $0.height == h }).max(by: { $0.pixelWidth < $1.pixelWidth }) else {
    print("no \(w)x\(h) mode"); exit(1)
  }
  var cfg: CGDisplayConfigRef?
  CGBeginDisplayConfiguration(&cfg)
  CGConfigureDisplayWithDisplayMode(cfg, d, m, nil)
  let r = CGCompleteDisplayConfiguration(cfg, .permanently)
  print("set \(m.width)x\(m.height) (\(m.pixelWidth)x\(m.pixelHeight)): \(r == .success ? "ok" : "error \(r.rawValue)")")
} else {
  let cur = CGDisplayCopyDisplayMode(d)
  print("current \(cur?.width ?? 0)x\(cur?.height ?? 0) (\(cur?.pixelWidth ?? 0)x\(cur?.pixelHeight ?? 0))")
  for m in modes { print("\(m.width)x\(m.height) (\(m.pixelWidth)x\(m.pixelHeight)) \(Int(m.refreshRate))Hz") }
}
