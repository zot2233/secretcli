// gen_icon.swift — 生成密钥管家 AppIcon.iconset（1024 底图，深琥珀圆角底＋金色 key.fill）
// 用法：swiftc -O -o /tmp/gen_icon gen_icon.swift && (cd 本目录) && /tmp/gen_icon && iconutil -c icns AppIcon.iconset -o AppIcon.icns
// 注意：不画阴影（阴影会撑大图层边界，BatchTag 实测教训）
import AppKit

let S: CGFloat = 1024
let img = NSImage(size: NSSize(width: S, height: S))
img.lockFocus()

let inset: CGFloat = 96
let side: CGFloat = S - inset - inset
let rect = NSRect(x: inset, y: inset, width: side, height: side)
let path = NSBezierPath(roundedRect: rect, xRadius: 184, yRadius: 184)
path.addClip()
let grad = NSGradient(starting: NSColor(calibratedRed: 0.24, green: 0.18, blue: 0.06, alpha: 1),
                      ending: NSColor(calibratedRed: 0.44, green: 0.33, blue: 0.09, alpha: 1))!
grad.draw(in: rect, angle: -90)

if let sym = NSImage(systemSymbolName: "key.fill", accessibilityDescription: nil),
   let s = sym.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 420, weight: .regular)) {
    let tinted = NSImage(size: s.size)
    tinted.lockFocus()
    s.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
    NSColor(calibratedRed: 1.0, green: 0.79, blue: 0.24, alpha: 1).setFill()
    NSGraphicsContext.current?.compositingOperation = .sourceAtop
    NSBezierPath(rect: NSRect(origin: .zero, size: s.size)).fill()
    tinted.unlockFocus()

    let sz = s.size
    let side = rect.width * 0.60
    let scale = min(side / sz.width, side / sz.height)
    let w = sz.width * scale, h = sz.height * scale
    tinted.draw(in: NSRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
}
img.unlockFocus()

let dir = "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
let specs: [(Int, String)] = [(16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"),
                              (128, "128x128"), (256, "128x128@2x"), (256, "256x256"),
                              (512, "256x256@2x"), (512, "512x512"), (1024, "512x512@2x")]
var ok = 0
for (size, name) in specs {
    let scaled = NSImage(size: NSSize(width: size, height: size))
    scaled.lockFocus()
    img.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    scaled.unlockFocus()
    guard let tiff = scaled.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { continue }
    try? png.write(to: URL(fileURLWithPath: "\(dir)/icon_\(name).png"))
    ok += 1
}
print(ok == specs.count ? "ICONSET OK 10" : "ICONSET PARTIAL \(ok)/10")
