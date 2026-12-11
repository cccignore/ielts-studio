// 生成 1024×1024 应用图标：渐变圆角方块 + 耳机/书本组合符号
// 用法：swift scripts/make_icon.swift <输出 png 路径>
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let size = 1024.0
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

let inset = size * 0.1
let rect = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let path = CGPath(roundedRect: rect, cornerWidth: rect.width * 0.225, cornerHeight: rect.width * 0.225, transform: nil)

// 阴影
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 36, color: NSColor.black.withAlphaComponent(0.28).cgColor)
ctx.addPath(path)
ctx.setFillColor(NSColor.white.cgColor)
ctx.fillPath()
ctx.restoreGState()

// 渐变底
ctx.saveGState()
ctx.addPath(path)
ctx.clip()
let colors = [NSColor(calibratedRed: 0.36, green: 0.30, blue: 0.86, alpha: 1).cgColor,
              NSColor(calibratedRed: 0.13, green: 0.60, blue: 0.80, alpha: 1).cgColor] as CFArray
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
// 玻璃高光
let gloss = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                       colors: [NSColor.white.withAlphaComponent(0.35).cgColor, NSColor.white.withAlphaComponent(0).cgColor] as CFArray,
                       locations: [0, 1])!
ctx.drawRadialGradient(gloss, startCenter: CGPoint(x: rect.midX - 120, y: rect.maxY - 80), startRadius: 0,
                       endCenter: CGPoint(x: rect.midX - 120, y: rect.maxY - 80), endRadius: rect.width * 0.75, options: [])
ctx.restoreGState()

// 符号
func drawSymbol(_ name: String, pointSize: CGFloat, center: CGPoint, alpha: CGFloat) {
    let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        .applying(.init(paletteColors: [NSColor.white.withAlphaComponent(alpha)]))
    guard let s = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
    let r = CGRect(x: center.x - s.size.width / 2, y: center.y - s.size.height / 2, width: s.size.width, height: s.size.height)
    s.draw(in: r)
}
drawSymbol("book.pages.fill", pointSize: 300, center: CGPoint(x: size / 2, y: size / 2 - 40), alpha: 0.95)
drawSymbol("headphones", pointSize: 190, center: CGPoint(x: size / 2, y: size / 2 + 190), alpha: 0.9)

img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("icon → \(out)")
