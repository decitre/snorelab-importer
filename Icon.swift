import AppKit

let folder = URL(fileURLWithPath: "build/AppIcon.iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for base in [16,32,128,256,512] {
    for scale in [1,2] {
        let n = base * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.scaleBy(x: CGFloat(n)/100, y: CGFloat(n)/100)
        let tile = NSBezierPath(roundedRect: NSRect(x: 5,y: 5,width: 90,height: 90), xRadius: 21, yRadius: 21)
        NSGradient(starting: NSColor(srgbRed: 0.13, green: 0.09, blue: 0.36, alpha: 1), ending: NSColor(srgbRed: 0.26, green: 0.37, blue: 0.85, alpha: 1))!.draw(in: tile, angle: 65)
        NSColor.white.setFill()
        let moon = NSBezierPath()
        moon.move(to: NSPoint(x: 47, y: 80))
        moon.curve(to: NSPoint(x: 79,y: 39), controlPoint1: NSPoint(x: 35,y: 53),controlPoint2: NSPoint(x: 57,y: 34))
        moon.curve(to: NSPoint(x: 47,y: 80),controlPoint1: NSPoint(x: 56,y: -11),controlPoint2: NSPoint(x: -15,y: 51))
        moon.fill()
        NSColor(srgbRed: 0.43,green: 1,blue: 0.94,alpha: 1).setFill()
        for (x,h) in [(56,10),(65,26),(74,16)] {
            NSBezierPath(roundedRect: NSRect(x: x, y: 62-h/2, width: 5, height: h), xRadius: 2.5,yRadius: 2.5).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
        try image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
    }
}

// Pack PNG representations directly into the macOS icon container.
func sizeBytes(_ value: Int) -> Data {
    withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
}
var body = Data()
for (type, name) in [("icp4","16x16"), ("ic11","16x16@2x"), ("icp5","32x32"),
                     ("ic12","32x32@2x"), ("ic07","128x128"), ("ic13","128x128@2x"),
                     ("ic08","256x256"), ("ic14","256x256@2x"), ("ic09","512x512"), ("ic10","512x512@2x")] {
    let png = try Data(contentsOf: folder.appendingPathComponent("icon_\(name).png"))
    body += Data(type.utf8) + sizeBytes(png.count + 8) + png
}
let icon = Data("icns".utf8) + sizeBytes(body.count + 8) + body
try icon.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
