import AppKit
import CoreGraphics

// 生成 App 图标：渐变圆角底 + 手机 + 投屏波纹
let S: CGFloat = 1024
let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: Int(S), height: Int(S),
                          bitsPerComponent: 8, bytesPerRow: 0,
                          space: cs,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    fatalError("no context")
}

// 圆角底板
let inset: CGFloat = 90
let radius: CGFloat = 210
let board = CGRect(x: inset, y: inset, width: S - inset * 2, height: S - inset * 2)
let boardPath = CGPath(roundedRect: board, cornerWidth: radius, cornerHeight: radius, transform: nil)
ctx.saveGState()
ctx.addPath(boardPath)
ctx.clip()

let colors = [
    NSColor(calibratedRed: 0.22, green: 0.30, blue: 0.86, alpha: 1).cgColor,
    NSColor(calibratedRed: 0.45, green: 0.33, blue: 0.95, alpha: 1).cgColor
] as CFArray
if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 1]) {
    ctx.drawLinearGradient(grad,
                           start: CGPoint(x: inset, y: S - inset),
                           end: CGPoint(x: S - inset, y: inset),
                           options: [])
}

// 手机
let phoneW: CGFloat = 300
let phoneH: CGFloat = 640
let phone = CGRect(x: (S - phoneW) / 2 - 60, y: (S - phoneH) / 2, width: phoneW, height: phoneH)
let phonePath = CGPath(roundedRect: phone, cornerWidth: 80, cornerHeight: 80, transform: nil)
ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
ctx.setLineWidth(30)
ctx.addPath(phonePath)
ctx.strokePath()

// 屏幕内容
let screen = phone.insetBy(dx: 52, dy: 52)
let screenPath = CGPath(roundedRect: screen, cornerWidth: 44, cornerHeight: 44, transform: nil)
ctx.setFillColor(NSColor.white.withAlphaComponent(0.16).cgColor)
ctx.addPath(screenPath)
ctx.fillPath()

// 扬声器/听筒
let notch = CGRect(x: phone.midX - 55, y: phone.maxY - 80, width: 110, height: 16)
ctx.setFillColor(NSColor.white.withAlphaComponent(0.85).cgColor)
ctx.addPath(CGPath(roundedRect: notch, cornerWidth: 8, cornerHeight: 8, transform: nil))
ctx.fillPath()

// 投屏波纹（右侧）
ctx.setStrokeColor(NSColor.white.cgColor)
ctx.setLineCap(.round)
let waveCenter = CGPoint(x: S - 300, y: 300)
for i in 0..<3 {
    let r = 90 + CGFloat(i) * 90
    ctx.setLineWidth(26)
    ctx.addArc(center: waveCenter, radius: r, startAngle: -.pi / 2.2, endAngle: .pi / 2.2, clockwise: false)
    ctx.strokePath()
}

ctx.restoreGState()

guard let img = ctx.makeImage() else { fatalError("no image") }
let rep = NSBitmapImageRep(cgImage: img)
guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("no png") }
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"
try! png.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
