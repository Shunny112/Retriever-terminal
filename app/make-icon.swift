// アプリのアイコンを描いて PNG にする。使い方: swift make-icon.swift <出力.png> <一辺の大きさ>
// 暗い角丸の板に、状態の点（緑・黄・青）と横の線を3段並べる（「いまの様子の一覧」の印）。
import AppKit

let args = CommandLine.arguments
let out = args.count > 1 ? args[1] : "icon.png"
let size = CGFloat(Double(args.count > 2 ? args[2] : "1024") ?? 1024)
let s = size / 1024

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let c = NSGraphicsContext.current!.cgContext

// 板（macOS のアイコンの決まりに合わせ、1024 のうち 824 の角丸）
let board = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
let path = CGPath(roundedRect: board, cornerWidth: 186 * s, cornerHeight: 186 * s, transform: nil)
c.saveGState()
c.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 28 * s, color: NSColor(white: 0, alpha: 0.35).cgColor)
c.addPath(path); c.setFillColor(NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1).cgColor); c.fillPath()
c.restoreGState()
c.saveGState()
c.addPath(path); c.clip()
let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [
  NSColor(srgbRed: 0.20, green: 0.20, blue: 0.22, alpha: 1).cgColor,
  NSColor(srgbRed: 0.09, green: 0.09, blue: 0.10, alpha: 1).cgColor] as CFArray, locations: [0, 1])!
c.drawLinearGradient(grad, start: CGPoint(x: 0, y: board.maxY), end: CGPoint(x: 0, y: board.minY), options: [])
c.restoreGState()
// 縁の細い光
c.addPath(CGPath(roundedRect: board.insetBy(dx: 1.5 * s, dy: 1.5 * s), cornerWidth: 184 * s, cornerHeight: 184 * s, transform: nil))
c.setStrokeColor(NSColor(white: 1, alpha: 0.10).cgColor); c.setLineWidth(3 * s); c.strokePath()

// 3段の「点 ＋ 線」
let rows: [(NSColor, CGFloat)] = [
  (NSColor(srgbRed: 0.35, green: 0.82, blue: 0.52, alpha: 1), 430),
  (NSColor(srgbRed: 0.95, green: 0.76, blue: 0.31, alpha: 1), 330),
  (NSColor(srgbRed: 0.35, green: 0.66, blue: 1.00, alpha: 1), 390)]
for (i, (col, len)) in rows.enumerated() {
  let y = (650 - CGFloat(i) * 150) * s
  c.setFillColor(col.cgColor)
  c.fillEllipse(in: CGRect(x: 250 * s, y: y - 34 * s, width: 68 * s, height: 68 * s))
  let bar = CGRect(x: 370 * s, y: y - 22 * s, width: len * s, height: 44 * s)
  c.addPath(CGPath(roundedRect: bar, cornerWidth: 22 * s, cornerHeight: 22 * s, transform: nil))
  c.setFillColor(NSColor(white: 1, alpha: i == 0 ? 0.88 : 0.55).cgColor); c.fillPath()
}
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
