import CoreGraphics
import CoreText
import Foundation
import simd
#if canImport(RoomPlan)
import RoomPlan
#endif

struct FloorPlanExport {
    enum SurfaceKind: String, CaseIterable {
        case wall = "Walls", door = "Doors", window = "Windows", opening = "Openings"

        var color: CGColor {
            switch self {
            case .wall: CGColor(red: 0.11, green: 0.12, blue: 0.13, alpha: 1)
            case .door: CGColor(red: 0.62, green: 0.24, blue: 0.09, alpha: 1)
            case .window: CGColor(red: 0.14, green: 0.34, blue: 0.58, alpha: 1)
            case .opening: CGColor(red: 0.35, green: 0.39, blue: 0.42, alpha: 1)
            }
        }

        var dash: [CGFloat] {
            switch self {
            case .wall: []
            case .door: [6, 3]
            case .window: []
            case .opening: [2, 3]
            }
        }
    }

    struct Surface {
        let kind: SurfaceKind
        let start: SIMD2<Float>
        let end: SIMD2<Float>
        let length: Float
    }

    let surfaces: [Surface]

    #if canImport(RoomPlan)
    static func read(_ url: URL) throws -> FloorPlanExport {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let room = try decoder.decode(CapturedRoom.self, from: Data(contentsOf: url))
        func project(_ items: [CapturedRoom.Surface], kind: SurfaceKind) -> [Surface] {
            items.compactMap { surface in
                let width = surface.dimensions.x
                guard surface.curve == nil, width.isFinite, width > 0 else { return nil }
                let start = surface.transform * SIMD4(-width / 2, 0, 0, 1)
                let end = surface.transform * SIMD4(width / 2, 0, 0, 1)
                guard start.x.isFinite, start.z.isFinite, end.x.isFinite, end.z.isFinite else { return nil }
                let a = SIMD2(start.x, -start.z)
                let b = SIMD2(end.x, -end.z)
                guard a != b else { return nil }
                return Surface(kind: kind, start: a, end: b, length: width)
            }
        }
        let walls = project(room.walls, kind: .wall)
        guard !walls.isEmpty else { throw ScanExportError.invalid("This floor plan has no straight walls to export.") }
        return FloorPlanExport(surfaces: walls + project(room.doors, kind: .door) + project(room.windows, kind: .window)
                               + project(room.openings, kind: .opening))
    }
    #endif

    func write(_ format: ScanExportOption.Kind, to url: URL) throws {
        guard !surfaces.isEmpty else { throw ScanExportError.invalid("There are no floor plan surfaces to export.") }
        switch format {
        case .csv: try writeCSV(to: url)
        case .dxf: try writeDXF(to: url)
        case .pdf: try writePDF(to: url)
        default: throw ScanExportError.invalid("Unsupported floor plan format.")
        }
    }

    private func writeCSV(to url: URL) throws {
        try ExportStream.write(to: url) { stream in
            try stream.append(Data("surface,type,length_m,start_x_m,start_y_m,end_x_m,end_y_m\r\n".utf8))
            for (index, surface) in surfaces.enumerated() {
                let row = "\(index + 1),\(surface.kind.rawValue),\(surface.length),\(surface.start.x),\(surface.start.y),\(surface.end.x),\(surface.end.y)\r\n"
                try stream.append(Data(row.utf8))
            }
        }
    }

    private func writeDXF(to url: URL) throws {
        try ExportStream.write(to: url) { stream in
            func field(_ code: Int, _ value: String) throws {
                try stream.append(Data("\(code)\n\(value)\n".utf8))
            }
            try field(0, "SECTION")
            try field(2, "HEADER")
            try field(9, "$ACADVER")
            try field(1, "AC1015")
            try field(9, "$INSUNITS")
            try field(70, "6") // meters
            try field(9, "$MEASUREMENT")
            try field(70, "1") // metric
            try field(0, "ENDSEC")
            try field(0, "SECTION")
            try field(2, "TABLES")
            try field(0, "TABLE")
            try field(2, "LAYER")
            try field(70, String(SurfaceKind.allCases.count + 1))
            for (name, color) in [("0", "7"), ("Walls", "7"), ("Doors", "30"), ("Windows", "5"), ("Openings", "8")] {
                try field(0, "LAYER")
                try field(100, "AcDbSymbolTableRecord")
                try field(100, "AcDbLayerTableRecord")
                try field(2, name)
                try field(70, "0")
                try field(62, color)
                try field(6, "CONTINUOUS")
            }
            try field(0, "ENDTAB")
            try field(0, "ENDSEC")
            try field(0, "SECTION")
            try field(2, "ENTITIES")
            for surface in surfaces {
                try field(0, "LINE")
                try field(100, "AcDbEntity")
                try field(8, surface.kind.rawValue)
                try field(100, "AcDbLine")
                try field(10, String(surface.start.x))
                try field(20, String(surface.start.y))
                try field(30, "0")
                try field(11, String(surface.end.x))
                try field(21, String(surface.end.y))
                try field(31, "0")
            }
            try field(0, "ENDSEC")
            try field(0, "EOF")
        }
    }

    private func writePDF(to url: URL) throws {
        var page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let inset: CGFloat = 48
        let black = SurfaceKind.wall.color
        let gray = SurfaceKind.opening.color
        let area = CGRect(x: inset, y: 150, width: page.width - inset * 2, height: 490)
        guard let first = surfaces.first,
              let context = CGContext(url as CFURL, mediaBox: &page, [kCGPDFContextTitle: "Forma Floor Plan"] as CFDictionary) else {
            throw CocoaError(.fileWriteUnknown)
        }
        context.beginPDFPage(nil)
        defer { context.endPDFPage(); context.closePDF() }

        func text(_ string: String, _ point: CGPoint, size: CGFloat, color: CGColor, bold: Bool = false) {
            let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
            let title = NSAttributedString(string: string, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
            ])
            context.textPosition = point
            CTLineDraw(CTLineCreateWithAttributedString(title), context)
        }
        func line(_ start: CGPoint, _ end: CGPoint, kind: SurfaceKind, width: CGFloat) {
            context.setStrokeColor(kind.color)
            context.setLineWidth(width)
            context.setLineDash(phase: 0, lengths: kind.dash)
            context.move(to: start)
            context.addLine(to: end)
            context.strokePath()
        }
        let low = surfaces.reduce(first.start) { simd_min($0, simd_min($1.start, $1.end)) }
        let high = surfaces.reduce(first.start) { simd_max($0, simd_max($1.start, $1.end)) }
        let width = CGFloat(high.x - low.x)
        let height = CGFloat(high.y - low.y)
        let scale = min(area.width / max(width, 0.5), area.height / max(height, 0.5))
        func pagePoint(_ point: SIMD2<Float>) -> CGPoint {
            CGPoint(x: area.midX - width * scale / 2 + CGFloat(point.x - low.x) * scale,
                    y: area.midY - height * scale / 2 + CGFloat(point.y - low.y) * scale)
        }

        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(page)
        text("FORMA", CGPoint(x: inset, y: 731), size: 11, color: SurfaceKind.door.color, bold: true)
        text("Detected Floor Plan", CGPoint(x: inset, y: 690), size: 26, color: black, bold: true)
        text("Top-down view  /  RoomPlan", CGPoint(x: inset, y: 667), size: 11, color: gray)
        context.setLineCap(.round)
        for kind in SurfaceKind.allCases {
            for surface in surfaces where surface.kind == kind {
                try ProcessingControl.checkpoint()
                line(pagePoint(surface.start), pagePoint(surface.end), kind: kind, width: kind == .wall ? 2.5 : 3)
            }
        }
        let legendKinds = SurfaceKind.allCases.filter { kind in surfaces.contains { $0.kind == kind } }
        for (index, kind) in legendKinds.enumerated() {
            let x = inset + CGFloat(index) * 119
            line(CGPoint(x: x, y: 105), CGPoint(x: x + 18, y: 105), kind: kind, width: 2.5)
            text(kind.rawValue, CGPoint(x: x + 24, y: 101), size: 10, color: black)
        }
        if scale >= 12 && scale <= area.width {
            line(CGPoint(x: inset, y: 130), CGPoint(x: inset + scale, y: 130), kind: .wall, width: 1.2)
            text("1 m", CGPoint(x: inset + scale + 6, y: 127), size: 9, color: black)
        }
        text("Straight detected surfaces. Measurements are estimates.", CGPoint(x: inset, y: 52), size: 10, color: gray)
    }
}
