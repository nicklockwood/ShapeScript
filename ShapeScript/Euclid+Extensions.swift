//
//  Euclid+Extensions.swift
//  ShapeScript Lib
//
//  Created by Nick Lockwood on 19/10/2021.
//  Copyright © 2021 Nick Lockwood. All rights reserved.
//

import Euclid

enum TextDirection: String, CaseIterable, Codable, Sendable {
    case natural, ltr, rtl, ttb, btt

    var isVertical: Bool { self == .ttb || self == .btt }
}

extension Color {
    init(unchecked components: [Double]) {
        if let color = Color(components) {
            self = color
        } else {
            assertionFailure()
            self = .clear
        }
    }
}

extension Angle {
    var halfturns: Double {
        radians / .pi
    }

    init(halfturns: Double) {
        self.init(radians: halfturns * .pi)
    }

    static func halfturns(_ halfturns: Double) -> Angle {
        self.init(halfturns: halfturns)
    }
}

extension Rotation {
    var rollYawPitchInHalfTurns: [Double] {
        [roll.halfturns, yaw.halfturns, pitch.halfturns]
    }

    var isFinite: Bool {
        rollYawPitchInHalfTurns.allSatisfy(\.isFinite)
    }

    init(rollYawPitchInHalfTurns: [Double]) {
        var roll = 0.0, yaw = 0.0, pitch = 0.0
        switch rollYawPitchInHalfTurns.count {
        case 3...:
            pitch = rollYawPitchInHalfTurns[2]
            fallthrough
        case 2:
            yaw = rollYawPitchInHalfTurns[1]
            fallthrough
        case 1:
            roll = rollYawPitchInHalfTurns[0]
        default:
            break
        }
        self.init(
            roll: .halfturns(roll),
            yaw: .halfturns(yaw),
            pitch: .halfturns(pitch)
        )
    }
}

extension Path {
    /// Moves a sweep guide by a distance along it, then sideways and out of its plane.
    func offsetGuide(
        by offset: Vector,
        miterLimit: MiterLimit,
        isCancelled: CancellationHandler
    ) -> Path {
        guard offset != .zero else { return self }
        let guides = subpaths.map { path -> Path in
            guard !isCancelled() else { return .empty }
            let length = path.length
            guard length > 0 else { return path.translated(by: offset) }
            guard path.isClosed || offset.x < length else { return .empty }
            let guide = offset.x == 0 ? path : path.interpolated(from: offset.x, isCancelled: isCancelled)
            guard offset.y != 0 || offset.z != 0 else { return guide }

            let normal = path.plane?.normal ?? .unitZ
            let dominantComponent = normal.components.max { abs($0) < abs($1) } ?? 1
            let upwardNormal = dominantComponent < 0 ? -normal : normal
            if guide.isClosed, let plane = guide.plane {
                let inset = plane.normal.dot(upwardNormal) < 0 ? -offset.y : offset.y
                let adjusted = inset == 0 ? guide :
                    guide.inset(by: inset, miterLimit: miterLimit, isCancelled: isCancelled)
                return adjusted.translated(by: upwardNormal * offset.z)
            }
            return guide.offsetGuideEdges(
                sideways: offset.y,
                outOfPlane: offset.z,
                normal: upwardNormal,
                miterLimit: miterLimit,
                isCancelled: isCancelled
            )
        }
        return Path(subpaths: guides, windingRule: windingRule)
    }

    private func offsetGuideEdges(
        sideways: Double,
        outOfPlane: Double,
        normal: Vector,
        miterLimit: MiterLimit,
        isCancelled: CancellationHandler
    ) -> Path {
        let points = points
        guard points.count > 1 else { return self }
        var edges = [(line: Line, displacement: Vector)]()
        for (start, end) in zip(points, points.dropFirst()) {
            let tangent = (end.position - start.position).normalized()
            let side = normal.cross(tangent).normalized()
            let up = side.isZero ? (Vector.unitY - tangent * tangent.y).normalized() : side
            let displacement = up * sideways + tangent.cross(up) * outOfPlane
            guard !isCancelled(), displacement.isFinite,
                  let line = Line(origin: start.position + displacement, direction: tangent)
            else { return .empty }
            edges.append((line, displacement))
        }

        var shifted = [PathPoint]()
        if !isClosed {
            shifted.append(points[0].translated(by: edges[0].displacement))
        }
        for index in (isClosed ? 0 : 1) ..< edges.count {
            guard !isCancelled() else { return .empty }
            let point = points[index]
            let incoming = edges[(index + edges.count - 1) % edges.count]
            let outgoing = edges[index]
            if (incoming.displacement - outgoing.displacement).isZero {
                shifted.append(point.translated(by: outgoing.displacement))
            } else if incoming.line.direction.angle(with: outgoing.line.direction) <= miterLimit.angle,
                      let intersection = incoming.line.intersection(with: outgoing.line)
            {
                shifted.append(point.withPosition(intersection))
            } else {
                shifted.append(point.translated(by: incoming.displacement))
                shifted.append(point.translated(by: outgoing.displacement))
            }
        }
        if isClosed, let start = shifted.first {
            shifted.append(start)
        } else if let end = points.last, let edge = edges.last {
            shifted.append(end.translated(by: edge.displacement))
        }
        return Path(shifted, windingRule: windingRule)
    }
}

extension Mesh {
    /// Weld precision cracks and add backfaces to consistently wound open surfaces.
    func repairingBoundaries(isCancelled: CancellationHandler) -> Mesh {
        guard !isEmpty, !isCancelled(), bounds.isFinite,
              let originalTopology = MeshTopology(polygons, isCancelled: isCancelled)
        else { return self }
        let (mesh, topology) = stitchingPrecisionCracks(in: originalTopology, isCancelled: isCancelled) ??
            (self, originalTopology)
        return mesh.addingBackfaces(to: topology, isCancelled: isCancelled)
    }

    /// Weld matching boundary edges within Float rounding precision.
    private func stitchingPrecisionCracks(
        in topology: MeshTopology,
        isCancelled: CancellationHandler
    ) -> (Mesh, MeshTopology)? {
        let originalUses = topology.edgeUses
        let boundary = originalUses.compactMap { edge, use -> LineSegment? in
            guard use.count == 1 else { return nil }
            return use.forward == 1 ? edge : edge.inverted()
        }.sorted()
        guard boundary.count > 1 else { return nil }

        let scale = (bounds.min.components + bounds.max.components).map(abs).max() ?? 0
        let tolerance = max(1e-8, 2 * Double(Float.ulpOfOne) * scale)
        func cell(_ point: Vector) -> Vector {
            let p = point / (2 * tolerance)
            return Vector(p.x.rounded(.down), p.y.rounded(.down), p.z.rounded(.down))
        }
        let byStart = Dictionary(grouping: boundary) { cell($0.start) }
        let offsets = (-1 ... 1).flatMap { x in
            (-1 ... 1).flatMap { y in
                (-1 ... 1).map { z in Vector(Double(x), Double(y), Double(z)) }
            }
        }
        var matches = [LineSegment: LineSegment]()
        for edge in boundary {
            guard !isCancelled() else { return nil }
            // Short edges near the tolerance are too ambiguous to weld.
            guard edge.length > 4 * tolerance else { continue }
            let endCell = cell(edge.end)
            var match: LineSegment?
            search: for offset in offsets {
                for other in byStart[endCell + offset] ?? [] where other != edge {
                    guard edge.end.distance(from: other.start) <= tolerance,
                          edge.start.distance(from: other.end) <= tolerance
                    else { continue }
                    if match != nil {
                        match = nil
                        break search
                    }
                    match = other
                }
            }
            matches[edge] = match
        }

        var positions = [Vector: Vector]()
        var stitchedEdges = Set<LineSegment>()
        for edge in boundary {
            guard !isCancelled() else { return nil }
            guard let other = matches[edge], edge < other, matches[other] == edge else { continue }
            for (a, b) in [(edge.start, other.end), (edge.end, other.start)] {
                let position = min(a, b)
                for point in [a, b] {
                    if let previous = positions.updateValue(position, forKey: point), previous != position {
                        return nil
                    }
                }
            }
            if let stitched = LineSegment(undirected: min(edge.start, other.end), min(edge.end, other.start)) {
                stitchedEdges.insert(stitched)
            }
        }
        guard !stitchedEdges.isEmpty else { return nil }

        var repaired = polygons
        for (index, polygon) in polygons.enumerated() {
            guard !isCancelled() else { return nil }
            guard polygon.vertices.contains(where: { vertex in
                positions[vertex.position].map { $0 != vertex.position } ?? false
            }) else { continue }
            let vertices = polygon.vertices.map {
                $0.withPosition(positions[$0.position] ?? $0.position)
            }
            guard polygon.isConvex, let moved = Polygon(vertices, material: polygon.material),
                  moved.isConvex, moved.plane.normal.dot(polygon.plane.normal) > 0
            else { return nil }
            repaired[index] = moved
        }
        guard let repairedTopology = MeshTopology(repaired, isCancelled: isCancelled) else { return nil }
        let repairedUses = repairedTopology.edgeUses
        guard repairedUses.values.lazy.filter({ $0.count == 1 }).count == boundary.count - 2 * stitchedEdges.count,
              stitchedEdges.allSatisfy({ repairedUses[$0]?.isJoined == true }),
              repairedUses.allSatisfy({ edge, use in
                  use.isManifold || originalUses[edge]?.hasSameCounts(as: use) == true
              })
        else { return nil }
        return (Mesh(repaired), repairedTopology)
    }

    private func addingBackfaces(to topology: MeshTopology, isCancelled: CancellationHandler) -> Mesh {
        var openComponents = Set<Int>()
        var inconsistentComponents = Set<Int>()
        for use in topology.edgeUses.values {
            guard !isCancelled() else { return self }
            let component = topology.components[use.firstPolygon]
            if use.count == 1 {
                openComponents.insert(component)
            } else if !use.isJoined {
                inconsistentComponents.insert(component)
            }
        }
        let components = openComponents.subtracting(inconsistentComponents)
        guard !components.isEmpty else { return self }

        var result = polygons
        for (index, polygon) in polygons.enumerated() where components.contains(topology.components[index]) {
            guard !isCancelled() else { return self }
            result.append(polygon.inverted())
        }
        return Mesh(result)
    }
}

private struct MeshEdgeUse {
    let firstPolygon: Int
    var forward = 0
    var backward = 0

    var count: Int { forward + backward }
    var isJoined: Bool { forward == 1 && backward == 1 }
    var isManifold: Bool { forward <= 1 && backward <= 1 }

    func hasSameCounts(as other: Self) -> Bool {
        forward == other.forward && backward == other.backward
    }
}

private struct MeshTopology {
    let edgeUses: [LineSegment: MeshEdgeUse]
    /// A surface's faces are connected by edges. Surfaces can touch at a vertex.
    let components: [Int]

    init?(_ polygons: [Polygon], isCancelled: CancellationHandler) {
        var parents = Array(polygons.indices)
        func root(of index: Int) -> Int {
            var index = index
            while parents[index] != index {
                parents[index] = parents[parents[index]]
                index = parents[index]
            }
            return index
        }
        var edgeUses = [LineSegment: MeshEdgeUse]()
        for (index, polygon) in polygons.enumerated() {
            guard !isCancelled() else { return nil }
            for edge in polygon.orderedEdges {
                let key = LineSegment(undirected: edge)
                var use = edgeUses[key] ?? MeshEdgeUse(firstPolygon: index)
                let a = root(of: index), b = root(of: use.firstPolygon)
                if a != b {
                    parents[max(a, b)] = min(a, b)
                }
                if key == edge {
                    use.forward += 1
                } else {
                    use.backward += 1
                }
                edgeUses[key] = use
            }
        }
        self.edgeUses = edgeUses
        self.components = polygons.indices.map(root)
    }
}

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

#if canImport(CoreText)

import CoreText

extension CTFont {
    static func familyNames(in list: String) -> [String] {
        list.split(separator: ",").map {
            unquotedFamilyName(String($0))
        }.filter { !$0.isEmpty }
    }

    static func unquotedFamilyName(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.count > 1, let quote = name.first, quote == "\"" || quote == "'", name.last == quote {
            return String(name.dropFirst().dropLast())
        }
        return name
    }

    static func matching(_ name: String, size: CGFloat) -> CTFont? {
        let name = switch name.lowercased() {
        case "serif": "Times"
        case "sans-serif": "Helvetica"
        case "monospace": "Courier"
        default: name
        }
        let font = CTFontCreateWithName(name as CFString, size, nil)
        let fullName = CTFontCopyFullName(font) as String
        // Core Text returns a fallback font if the requested name cannot be matched.
        let names = [fullName, CTFontCopyPostScriptName(font) as String, CTFontCopyFamilyName(font) as String]
        let lowercasedName = name.lowercased()
        return names.contains { $0.lowercased() == lowercasedName } ||
            fullName.lowercased().hasPrefix("\(lowercasedName) ") ? font : nil
    }

    func withTraits(_ traits: CTFontSymbolicTraits, mask: CTFontSymbolicTraits) -> CTFont? {
        let requested = traits.intersection(mask)
        if CTFontGetSymbolicTraits(self).intersection(mask) == requested {
            return self
        }
        guard let font = CTFontCreateCopyWithSymbolicTraits(self, 0, nil, traits, mask),
              CTFontGetSymbolicTraits(font).intersection(mask) == requested
        else {
            return nil
        }
        return font
    }
}

extension TextDecoration {
    var attribute: NSAttributedString.Key {
        switch self {
        case .underline: .underlineStyle
        case .overline: .euclidOverlineStyle
        case .strikethrough: .strikethroughStyle
        }
    }
}

struct TextGuide {
    let path: Path
    let startOffset: Double
    let stretchesGlyphs: Bool
    private let edges: [LineSegment]
    private let ends: [Double]

    init(path: Path, startOffset: Double = 0, stretchesGlyphs: Bool = false) {
        self.path = path
        self.startOffset = startOffset
        self.stretchesGlyphs = stretchesGlyphs
        self.edges = path.orderedEdges
        var distance = 0.0
        self.ends = edges.map {
            distance += $0.length
            return distance
        }
    }

    var length: Double { ends.last ?? 0 }
    var wraps: Bool { path.isClosed && path.subpaths.count == 1 }

    // Sampling an outline can extend beyond an endpoint even when the glyph midpoint is visible.
    func frame(at distance: Double) -> (point: Vector, tangent: Vector) {
        var distance = distance
        if wraps {
            distance = distance.truncatingRemainder(dividingBy: length)
            if distance < 0 { distance += length }
        }
        var low = 0, high = ends.count - 1
        while low < high {
            let mid = (low + high) / 2
            if ends[mid] <= distance {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let edge = edges[low]
        let tangent = edge.direction
        return (edge.start + tangent * (distance - (low == 0 ? 0 : ends[low - 1])), tangent)
    }
}

/// Lay out one column using the font's vertical glyph origins and advances.
func verticalTextColumn(
    _ line: CTLine,
    bottomToTop: Bool,
    spacing: Double = 1,
    detail: Int,
    color: Color? = nil,
    guide: TextGuide? = nil,
    offset: Vector = .zero,
    isCancelled: CancellationHandler
) -> (paths: [Path], advance: Double) {
    var advance = 0.0
    var paths = [Path]()
    let runs = CTLineGetGlyphRuns(line) as! [CTRun]
    let length = CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)
    let scale = length > 0 ? (guide?.length ?? length) / length : 1
    let normal = guide?.path.plane?.normal ?? .unitZ
    guard scale.isFinite, scale > 0 else { return ([], 0) }
    // Both directions start at the top of the column. Reverse the glyph order for BTT.
    for run in bottomToTop ? runs.reversed() : runs {
        let attributes = CTRunGetAttributes(run) as! [NSAttributedString.Key: Any]
        let font = attributes[.font] as! CTFont
        let color = color ?? (attributes[.foregroundColor] as? OSColor).map(Color.init)
        let offset = offset + (attributes[.euclidTextOffset] as? Vector ?? .zero)
        let count = CTRunGetGlyphCount(run)
        let decorations = TextDecoration.allCases.filter { attributes[$0.attribute] != nil }
        let tracking = (attributes[.init(kCTTrackingAttributeName as String)] as? Double ?? 0) * scale
        for i in 0 ..< count {
            if isCancelled() { return ([], 0) }
            let range = CFRange(location: bottomToTop ? count - 1 - i : i, length: 1)
            var glyph = CGGlyph()
            var step = CGSize.zero
            CTRunGetGlyphs(run, range, &glyph)
            CTRunGetAdvances(run, range, &step)
            let width = Double(step.height == 0 ? step.width : step.height) * scale * spacing
            // Tracking affects the next glyph's position, but the guide follows this glyph's center.
            let halfGlyph = (width - tracking) / 2
            let midpoint = advance + halfGlyph
            advance += width
            guard advance.isFinite, midpoint.isFinite, offset.isFinite else { return ([], 0) }
            let transform: Transform
            if let guide {
                let distance = midpoint + offset.x
                guard distance.isFinite, guide.wraps || (0 ... guide.length).contains(distance) else { continue }
                let frame = guide.frame(at: distance)
                let right = normal.cross(frame.tangent).normalized()
                let rotation = Rotation(forward: frame.tangent.cross(right), up: -frame.tangent) ?? .identity
                transform = Transform(
                    rotation: rotation,
                    translation: frame.point + right * offset.y + normal * offset.z
                )
            } else {
                transform = .translation(offset - [0, midpoint])
            }
            if let outline = CTFontCreatePathForGlyph(font, glyph, nil) {
                var origin = CGSize.zero
                CTFontGetVerticalTranslationsForGlyphs(font, &glyph, &origin, 1)
                let path = Path(outline, windingRule: .nonZero, detail: detail, color: color)
                let oriented = path.faceNormal.z > 0 ? path.inverted() : path
                let position = Vector(Double(origin.width) * scale, Double(origin.height) * scale + halfGlyph)
                paths.append(oriented.scaled(by: scale).translated(by: position).transformed(by: transform))
            }
            for decoration in decorations where width > 0 {
                let half = Double(CTFontGetSize(font) * CTFontGetMatrix(font).a) * scale / 2
                let x = switch decoration {
                case .underline: -half
                case .overline: half
                case .strikethrough: 0.0
                }
                let thickness = Double(CTFontGetUnderlineThickness(font)) * scale
                let height = advance < length * scale ? width : width - tracking
                guard height > 0 else { continue }
                let bar = Path.rectangle(width: thickness, height: height, color: color)
                paths.append(bar.inverted().translated(by: [x, halfGlyph - height / 2]).transformed(by: transform))
            }
        }
    }
    return (paths, advance)
}

extension NSAttributedString {
    func verticalText(
        along: Path?, offset: Vector, width: Double?, alignment: TextAlignment,
        direction: TextDirection, detail: Int, isCancelled: CancellationHandler
    ) -> [Path] {
        let guide = along.flatMap { path -> TextGuide? in
            let guide = TextGuide(path: path)
            return guide.length > 0 && guide.length.isFinite ? guide : nil
        }
        var paths = [Path]()
        var x = 0.0
        for line in textLines(width: width, isCancelled: isCancelled) {
            if isCancelled() { return [] }
            let column = verticalTextColumn(
                line, bottomToTop: direction == .btt, detail: detail, guide: guide,
                offset: guide == nil ? .zero : offset + [0, x], isCancelled: isCancelled
            )
            if guide == nil {
                let y = alignment.vertical.offset(minY: -column.advance, maxY: 0)
                paths += column.paths.translated(by: [x, y])
            } else {
                paths += column.paths
            }
            var ascent = CGFloat.zero, descent = CGFloat.zero, leading = CGFloat.zero
            CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            let start = CTLineGetStringRange(line).location
            let style = attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle
            x -= Double(ascent + descent + leading + (style?.lineSpacing ?? 0))
        }
        guard guide == nil, !paths.isEmpty else { return paths }
        let bounds = Bounds(paths)
        let shift = alignment.horizontal.offset(for: bounds.size.x) - bounds.min.x
        return paths.translated(by: offset + [shift, 0])
    }

    convenience init(_ text: [TextValue], direction: TextDirection = .natural) {
        let attributedString = NSMutableAttributedString()
        for text in text {
            var string = text.string
            if attributedString.length > 0, text.continuesLine != true {
                string = "\n\(string)"
            }
            attributedString.append(NSAttributedString(
                string: string,
                font: text.font,
                color: text.color,
                linespacing: text.linespacing,
                letterspacing: text.letterspacing,
                wordspacing: text.wordspacing,
                language: text.language,
                decorations: text.decorations,
                size: text.size,
                offset: text.offset,
                direction: direction
            ))
        }
        self.init(attributedString: attributedString)
    }

    func textLines(width: Double?, isCancelled: CancellationHandler) -> [CTLine] {
        let typesetter = CTTypesetterCreateWithAttributedString(self)
        var lines = [CTLine]()
        var start = 0
        while start < length {
            if isCancelled() { return [] }
            let count = CTTypesetterSuggestLineBreak(typesetter, start, width ?? .greatestFiniteMagnitude)
            guard count > 0 else { break }
            lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count)))
            start += count
        }
        return lines
    }

    convenience init(
        string: String,
        font: String?,
        color: Color?,
        linespacing: Double?,
        letterspacing: Double? = nil,
        wordspacing: Double? = nil,
        language: String? = nil,
        decorations: [TextDecoration]? = nil,
        size: Vector? = nil,
        offset: Vector? = nil,
        direction: TextDirection = .natural
    ) {
        var fontName = (font ?? "Helvetica") as CFString
        #if canImport(CoreGraphics)
        fontName = CGFont(fontName)?.postScriptName ?? fontName
        #endif
        let font: CTFont
        if let size {
            var transform = CGAffineTransform(scaleX: size.x, y: size.y)
            font = CTFontCreateWithName(fontName, 1, &transform)
        } else {
            font = CTFontCreateWithName(fontName, 1, nil)
        }
        var attributes = [NSAttributedString.Key.font: font as Any]
        if direction.isVertical {
            attributes[.init(kCTVerticalFormsAttributeName as String)] = true
        }
        if let language, !language.isEmpty {
            attributes[.init(kCTLanguageAttributeName as String)] = language
        }
        for decoration in decorations ?? [] {
            attributes[decoration.attribute] = 1
        }
        if let letterspacing, letterspacing != 0 {
            attributes[NSAttributedString.Key(kCTTrackingAttributeName as String)] = letterspacing
        }
        if let offset, offset != .zero {
            attributes[.euclidTextOffset] = offset
        }
        #if canImport(AppKit) || canImport(UIKit)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = CGFloat(linespacing ?? 0)
        if direction != .natural {
            paragraphStyle.alignment = .left
            paragraphStyle.baseWritingDirection = direction == .rtl ? .rightToLeft : .leftToRight
        }
        attributes[.paragraphStyle] = paragraphStyle
        attributes[.foregroundColor] = color.map(OSColor.init)
        #endif
        guard let wordspacing, wordspacing != 0 else {
            self.init(string: string, attributes: attributes)
            return
        }
        let result = NSMutableAttributedString(string: string, attributes: attributes)
        let tracking = NSAttributedString.Key(kCTTrackingAttributeName as String)
        let spacing = (letterspacing ?? 0) + wordspacing
        if spacing.isFinite {
            for (index, unit) in string.utf16.enumerated() where unit == 0x20 || unit == 0xA0 {
                result.addAttribute(tracking, value: spacing, range: NSRange(location: index, length: 1))
            }
        }
        self.init(attributedString: result)
    }
}

#endif

struct TextMetrics {
    var advance = 0.0
    var ascent = 0.0
    var descent = 0.0
    var leading = 0.0
    var lineheight: Double { ascent + descent + leading }

    init(
        _ text: [TextValue],
        direction: TextDirection = .natural,
        width: Double? = nil,
        along: Path? = nil,
        scale: Vector = .one,
        isCancelled: CancellationHandler
    ) {
        #if canImport(CoreText)
        let string = NSAttributedString(text, direction: direction)
        let fitWidth = along?.length ?? 0
        for line in string.textLines(width: width, isCancelled: isCancelled) {
            var a = CGFloat.zero, d = CGFloat.zero, l = CGFloat.zero
            let length = CTLineGetTypographicBounds(line, &a, &d, &l)
            var factor = 1.0
            if fitWidth > 0 {
                let visible = length - CTLineGetTrailingWhitespaceWidth(line)
                if visible > 0 { factor = fitWidth / visible }
            }
            self.advance = max(advance, length * factor * abs(direction.isVertical ? scale.y : scale.x))
            self.ascent = max(ascent, Double(a) * factor * abs(scale.y))
            self.descent = max(descent, Double(d) * factor * abs(scale.y))
            self.leading = max(leading, Double(l) * factor * abs(scale.y))
        }
        #endif
    }
}

extension TextAlignment {
    init(_ value: Value?) {
        let values = value?.values ?? []
        self.init(
            horizontal: Horizontal(scriptCase: values.first) ?? .left,
            vertical: Vertical(scriptCase: values.dropFirst().first) ?? .baseline
        )
    }
}

extension Path {
    /// Create an array of text paths
    static func text(
        _ text: [TextValue],
        along: Path? = nil,
        offset: Vector = .zero,
        width: Double? = nil,
        alignment: TextAlignment = .init(),
        direction: TextDirection = .natural,
        detail: Int = 2,
        isCancelled: CancellationHandler
    ) -> [Path] {
        #if canImport(CoreText)
        let attributedString = NSAttributedString(text, direction: direction)
        if direction.isVertical {
            return attributedString.verticalText(
                along: along, offset: offset, width: width, alignment: alignment, direction: direction, detail: detail,
                isCancelled: isCancelled
            )
        }
        return Path.text(
            attributedString,
            alignment: alignment,
            along: along,
            offset: offset,
            width: width,
            stretchToFit: along != nil,
            detail: detail,
            isCancelled: isCancelled
        )
        #else
        // TODO: throw error when CoreText not available
        return []
        #endif
    }
}
