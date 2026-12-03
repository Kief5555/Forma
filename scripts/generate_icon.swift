import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Run with swift scripts/generate_icon.swift from the repository root.
let resources = URL(fileURLWithPath: "Forma/Resources/AppIcon.icon/Assets", isDirectory: true)
let preview = URL(fileURLWithPath: "docs/images/icon.png")
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let canvas: CGFloat = 1024

func color(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func drawImage(size: Int = 1024, transparent: Bool = true, _ draw: (CGContext) -> Void) -> CGImage {
    let alpha: CGImageAlphaInfo = transparent ? .premultipliedLast : .noneSkipLast
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                            bytesPerRow: size * 4, space: colorSpace, bitmapInfo: alpha.rawValue)!
    context.translateBy(x: 0, y: CGFloat(size))
    context.scaleBy(x: CGFloat(size) / canvas, y: -CGFloat(size) / canvas)
    draw(context)
    return context.makeImage()!
}

func write(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

func polygon(_ vertices: [CGPoint], rounding: CGFloat = 0) -> CGPath {
    func inset(_ from: CGPoint, toward: CGPoint) -> CGPoint {
        let dx = toward.x - from.x
        let dy = toward.y - from.y
        let distance = hypot(dx, dy)
        return point(from.x + dx * rounding / distance, from.y + dy * rounding / distance)
    }
    let path = CGMutablePath()
    for index in vertices.indices {
        let previous = vertices[(index + vertices.count - 1) % vertices.count]
        let vertex = vertices[index]
        let next = vertices[(index + 1) % vertices.count]
        let entry = inset(vertex, toward: previous)
        if index == 0 { path.move(to: entry) } else { path.addLine(to: entry) }
        path.addQuadCurve(to: inset(vertex, toward: next), control: vertex)
    }
    path.closeSubpath()
    return path
}

func paint(_ colors: (UInt32, UInt32), from start: CGPoint, to end: CGPoint,
           into context: CGContext, shape: CGPath? = nil) {
    let gradient = CGGradient(colorsSpace: colorSpace,
                              colors: [color(colors.0), color(colors.1)] as CFArray, locations: nil)!
    context.saveGState()
    if let shape {
        context.addPath(shape)
        context.clip()
    }
    context.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
}

struct Slice {
    let top: CGFloat
    let height: CGFloat
    let topColors: (UInt32, UInt32)
    let leftColors: (UInt32, UInt32)
    let rightColors: (UInt32, UInt32)

    func draw(in context: CGContext) {
        let back = point(512, top)
        let left = point(255, top + 148)
        let right = point(769, top + 148)
        let front = point(512, top + 296)
        let lowerLeft = point(left.x, left.y + height)
        let lowerRight = point(right.x, right.y + height)
        let lowerFront = point(front.x, front.y + height)

        context.saveGState()
        context.addPath(polygon([back, right, lowerRight, lowerFront, lowerLeft, left], rounding: 36))
        context.clip()
        paint(rightColors, from: right, to: lowerFront, into: context)
        paint(leftColors, from: left, to: lowerFront, into: context,
              shape: polygon([left, front, lowerFront, lowerLeft]))
        paint(topColors, from: point(390, top + 34), to: front, into: context,
              shape: polygon([back, right, front, left]))
        context.restoreGState()
    }
}

let lowerSlice = Slice(top: 397, height: 110, topColors: (0xFFB674, 0xFFCF8D),
                       leftColors: (0xF17A4D, 0xA32A13), rightColors: (0xFF9A52, 0xE54D23))
let upperSlice = Slice(top: 210, height: 144, topColors: (0xFFD09C, 0xFF8055),
                       leftColors: (0xF75930, 0xBD391C), rightColors: (0xFF9A59, 0xEF5328))

func drawViewfinder(in context: CGContext) {
    let outline = CGMutablePath()
    for x in [CGFloat(179), 845] {
        for y in [CGFloat(179), 845] {
            let towardCenterX: CGFloat = x < 512 ? 1 : -1
            let towardCenterY: CGFloat = y < 512 ? 1 : -1
            outline.move(to: point(x, y + towardCenterY * 103))
            outline.addArc(tangent1End: point(x, y), tangent2End: point(x + towardCenterX * 103, y), radius: 29)
            outline.addLine(to: point(x + towardCenterX * 103, y))
        }
    }
    paint((0xFDF9EF, 0xCEBEB5), from: point(260, 154), to: point(850, 851), into: context,
          shape: outline.copy(strokingWithWidth: 31, lineCap: .round, lineJoin: .round, miterLimit: 0))
}

try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
try write(drawImage { lowerSlice.draw(in: $0) }, to: resources.appendingPathComponent("ScanBase.png"))
try write(drawImage { upperSlice.draw(in: $0) }, to: resources.appendingPathComponent("ScanCap.png"))
try write(drawImage(drawViewfinder), to: resources.appendingPathComponent("Viewfinder.png"))

try write(drawImage(size: 256, transparent: false) { context in
    paint((0x282B34, 0x0A0B0E), from: point(512, 0), to: point(512, 1024), into: context)
    lowerSlice.draw(in: context)
    upperSlice.draw(in: context)
    drawViewfinder(in: context)
}, to: preview)
