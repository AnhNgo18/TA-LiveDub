// Vẽ logo TA-LiveDub (1024×1024): nền đen bo góc như TA-LiveSub, biểu tượng bong bóng lời nói + sóng âm.
// Chạy: tools/make_icon.sh
import AppKit

let size = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.png"
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Toạ độ y hướng xuống cho dễ tính.
ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: 1, y: -1)

// Nền: ô vuông bo góc, chuyển màu #252526 → #0D0D0E, viền mảnh.
let square = CGRect(x: 100, y: 100, width: 824, height: 824)
let bg = CGPath(roundedRect: square, cornerWidth: 186, cornerHeight: 186, transform: nil)
ctx.saveGState()
ctx.addPath(bg); ctx.clip()
let grad = CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: 0.145, green: 0.145, blue: 0.149, alpha: 1),
                                              CGColor(srgbRed: 0.05, green: 0.05, blue: 0.055, alpha: 1)] as CFArray,
                      locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
ctx.restoreGState()
ctx.addPath(bg)
ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.08)); ctx.setLineWidth(3); ctx.strokePath()

let white = CGColor(gray: 1, alpha: 1)
ctx.setStrokeColor(white)
ctx.setLineCap(.round); ctx.setLineJoin(.round)

// Bong bóng lời nói (nét 56 px), đuôi ở góc dưới trái.
let L: CGFloat = 238, R: CGFloat = 786, T: CGFloat = 250, B: CGFloat = 660, r: CGFloat = 120
let p = CGMutablePath()
p.move(to: CGPoint(x: L + r, y: T))
p.addLine(to: CGPoint(x: R - r, y: T))
p.addArc(tangent1End: CGPoint(x: R, y: T), tangent2End: CGPoint(x: R, y: T + r), radius: r)
p.addLine(to: CGPoint(x: R, y: B - r))
p.addArc(tangent1End: CGPoint(x: R, y: B), tangent2End: CGPoint(x: R - r, y: B), radius: r)
p.addLine(to: CGPoint(x: 476, y: B))
p.addLine(to: CGPoint(x: 330, y: 786))          // mũi đuôi
p.addLine(to: CGPoint(x: 372, y: B))
p.addArc(tangent1End: CGPoint(x: L, y: B), tangent2End: CGPoint(x: L, y: B - r), radius: r)
p.addLine(to: CGPoint(x: L, y: T + r))
p.addArc(tangent1End: CGPoint(x: L, y: T), tangent2End: CGPoint(x: L + r, y: T), radius: r)
p.closeSubpath()
ctx.addPath(p); ctx.setLineWidth(56); ctx.strokePath()

// Sóng âm: 5 vạch tròn đầu.
let cy = (T + B) / 2
let bars: [(x: CGFloat, h: CGFloat)] = [(362, 70), (437, 170), (512, 250), (587, 170), (662, 70)]
ctx.setLineWidth(44)
for b in bars {
    ctx.move(to: CGPoint(x: b.x, y: cy - b.h / 2)); ctx.addLine(to: CGPoint(x: b.x, y: cy + b.h / 2))
}
ctx.strokePath()

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("✓ \(out)")
