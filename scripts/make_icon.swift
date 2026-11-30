// Draws the Switch to Mac icon (1024 px PNG): red "console" tile → arrow → blue "Mac" tile. Run: swift scripts/make_icon.swift out.png
import AppKit
let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let bg = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
NSGradient(colors: [NSColor(calibratedRed: 0.13, green: 0.14, blue: 0.20, alpha: 1), NSColor(calibratedRed: 0.24, green: 0.26, blue: 0.36, alpha: 1)])!.draw(in: bg, angle: 90)
// left: two joy-con halves (red / blue)
func pill(_ r: NSRect, _ c: NSColor, left: Bool) {
    let p = NSBezierPath(roundedRect: r, xRadius: r.width / 2, yRadius: r.width / 2); c.setFill(); p.fill()
    NSColor(white: 0, alpha: 0.35).setFill()
    NSBezierPath(ovalIn: NSRect(x: r.midX - 34, y: left ? r.maxY - 150 : r.minY + 90, width: 68, height: 68)).fill()
}
pill(NSRect(x: 190, y: 330, width: 120, height: 360), NSColor(calibratedRed: 0.93, green: 0.22, blue: 0.20, alpha: 1), left: true)
pill(NSRect(x: 322, y: 330, width: 120, height: 360), NSColor(calibratedRed: 0.10, green: 0.68, blue: 0.93, alpha: 1), left: false)
// arrow
let a = NSBezierPath(); a.move(to: NSPoint(x: 478, y: 540)); a.line(to: NSPoint(x: 560, y: 540)); a.line(to: NSPoint(x: 560, y: 590))
a.line(to: NSPoint(x: 640, y: 510)); a.line(to: NSPoint(x: 560, y: 430)); a.line(to: NSPoint(x: 560, y: 480)); a.line(to: NSPoint(x: 478, y: 480)); a.close()
NSColor.white.setFill(); a.fill()
// right: an iMac-like display
let screen = NSBezierPath(roundedRect: NSRect(x: 664, y: 400, width: 200, height: 160), xRadius: 18, yRadius: 18)
NSColor(white: 0.92, alpha: 1).setFill(); screen.fill()
NSGradient(colors: [NSColor(calibratedRed: 0.35, green: 0.55, blue: 1, alpha: 1), NSColor(calibratedRed: 0.62, green: 0.38, blue: 0.95, alpha: 1)])!
    .draw(in: NSBezierPath(roundedRect: NSRect(x: 678, y: 428, width: 172, height: 118), xRadius: 8, yRadius: 8), angle: 45)
NSColor(white: 0.92, alpha: 1).setFill()
NSBezierPath(rect: NSRect(x: 744, y: 350, width: 40, height: 52)).fill()
NSBezierPath(roundedRect: NSRect(x: 714, y: 340, width: 100, height: 16), xRadius: 8, yRadius: 8).fill()
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
