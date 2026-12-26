// The sample files of the help pictures that a shell script cannot write:
// a drawing (PNG) and the PDFs. `shots.sh` runs it.
//
//   swift scripts/help/samples.swift <folder>
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

// MARK: The drawing: honeycomb cells and a sun

func drawing(_ size: NSSize) {
    NSGradient(starting: color(0xCFE6F2), ending: color(0xFDF3D8))?.draw(in: NSRect(origin: .zero, size: size), angle: -90)
    color(0xF6C453).setFill()
    NSBezierPath(ovalIn: NSRect(x: size.width * 0.7, y: size.height * 0.62, width: 190, height: 190)).fill()
    for (hill, height) in [(0xB9CF8E as UInt32, 0.42), (0x93B56B, 0.3), (0x6E9650, 0.18)] {
        let path = NSBezierPath()
        path.move(to: .zero)
        for x in stride(from: 0, through: size.width, by: 8) {
            path.line(to: NSPoint(x: x, y: size.height * height + 46 * sin(Double(x) / (230 + height * 300) + height * 20)))
        }
        path.line(to: NSPoint(x: size.width, y: 0))
        path.close()
        color(hill).setFill()
        path.fill()
    }
    let radius = 62.0
    for (column, row, fill) in [(0, 0, 0xE09A2D as UInt32), (1, 0, 0xF2B84B), (2, 0, 0xE09A2D), (0, 1, 0xF7CE73), (1, 1, 0xC47A12), (0, 2, 0xF2B84B), (1, 2, 0xF7CE73)] {
        let x = 190 + (Double(column) + (row % 2 == 1 ? 0.5 : 0)) * radius * 1.78, y = 250 + Double(row) * radius * 1.54
        let cell = NSBezierPath()
        for corner in 0..<6 {
            let angle = Double(corner) * .pi / 3 + .pi / 6
            let point = NSPoint(x: x + radius * cos(angle), y: y + radius * sin(angle))
            corner == 0 ? cell.move(to: point) : cell.line(to: point)
        }
        cell.close()
        color(fill).setFill()
        cell.fill()
        color(0xFFF7E3).setStroke()
        cell.lineWidth = 7
        cell.stroke()
    }
}

let size = NSSize(width: 1200, height: 800)
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                              hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
drawing(size)
try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("Meadow.png"))

// MARK: The PDFs: a guide, and one that permits no annotations

let pages = [
    ("A short guide to honey", """
        Honey bees make honey from the nectar of flowers. One bee makes about one twelfth of a teaspoon in its life.

        The color and the taste come from the flowers. Honey from clover is light and mild. Honey from heather is dark and strong.

        Keep honey in a closed jar at room temperature. It does not need a refrigerator, and it stays good for years.

        If the honey becomes solid, put the jar in warm water. The water must not boil.
        """),
    ("The year of a hive", """
        In spring, the queen lays up to two thousand eggs a day. The hive grows fast.

        In summer, the bees collect more nectar than they need. This is the time of the harvest.

        In winter, the bees stay together and keep the queen warm.
        """),
]

func writePDF(_ name: String, options: [CFString: Any]) {
    var box = CGRect(x: 0, y: 0, width: 595, height: 842)
    let context = CGContext(folder.appendingPathComponent(name) as CFURL, mediaBox: &box, options as CFDictionary)!
    for (title, text) in pages {
        context.beginPDFPage(nil)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        NSAttributedString(string: title, attributes: [.font: NSFont(name: "Georgia-Bold", size: 27)!, .foregroundColor: color(0x3B2A2F)])
            .draw(in: NSRect(x: 64, y: 730, width: 467, height: 48))
        NSAttributedString(string: text, attributes: [.font: NSFont(name: "Georgia", size: 15.5)!, .foregroundColor: color(0x3B2A2F), .paragraphStyle: style])
            .draw(in: NSRect(x: 64, y: 260, width: 467, height: 450))
        context.endPDFPage()
    }
    context.closePDF()
}

writePDF("Honey guide.pdf", options: [:])
// Printing only: the owner's password is needed for all else.
writePDF("Printed guide.pdf", options: [kCGPDFContextOwnerPassword: "honey", kCGPDFContextAccessPermissions: CGPDFAccessPermissions.allowsLowQualityPrinting.rawValue])
