//
//  Euclid+SVG.swift
//  Created by Nick Lockwood on 11/04/2022.
//
//  Copyright © 2022–2026 Nick Lockwood. All rights reserved.
//

import Euclid
import Foundation
import SVGPath

#if canImport(CoreText)
import CoreText
#endif

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

#if canImport(FoundationXML)
import FoundationXML
#endif

struct SVGImportOptions {
    var id: String?
    var layer: String?
    var center = false
    var dpi = 96.0
    var detail = 16
    var csg = false
    var segments: ((Double) throws -> Int)?
    var paintOverride: Color?
}

struct SVGGeometry {
    var path: Path?
    var id: String?
    var line: Int?
    var children: [SVGGeometry] = []

    var paths: [Path] {
        var paths = [Path]()
        func collect(_ shape: SVGGeometry) {
            if let path = shape.path { paths.append(path) }
            shape.children.forEach(collect)
        }
        collect(self)
        return paths
    }

    func mapPaths(_ transform: (Path) throws -> Path) rethrows -> Self {
        var shape = self
        shape.path = try path.map(transform)
        shape.children = try children.map { try $0.mapPaths(transform) }
        return shape
    }
}

enum SVGImportError: Error, LocalizedError {
    case invalidDocument(message: String, hint: String?, line: Int, column: Int)
    case missingElement(String, options: [String])

    init(message: String, hint: String? = nil, line: Int, column: Int = 1) {
        self = .invalidDocument(message: message, hint: hint, line: line, column: column)
    }

    // XMLParser reports libxml2 codes, but older swift-corelibs-foundation releases
    // assign different raw values to XMLParser.ErrorCode. Keep the wire values here.
    private enum XMLSyntaxErrorCode: Int {
        case emptyDocumentError = 4
        case prematureDocumentEndError = 5
        case entityReferenceWithoutNameError = 22
        case entityReferenceMissingSemiError = 23
        case undeclaredEntityError = 26
        case stringNotStartedError = 33
        case stringNotClosedError = 34
        case attributeNotStartedError = 39
        case attributeNotFinishedError = 40
        case attributeHasNoValueError = 41
        case attributeRedefinedError = 42
        case commentNotFinishedError = 45
        case gtRequiredError = 73
        case tagNameMismatchError = 76
        case unfinishedTagError = 77
    }

    init(parser: XMLParser, error: Error?) {
        let error = error as NSError?
        let message: String
        var hint: String?
        switch error.flatMap({ XMLSyntaxErrorCode(rawValue: $0.code) }) {
        case .emptyDocumentError:
            message = "SVG document is empty"
        case .prematureDocumentEndError, .unfinishedTagError:
            message = "Unexpected end of SVG document"
            hint = "A tag may be incomplete or missing its closing tag."
        case .tagNameMismatchError:
            message = "SVG opening and closing tags do not match"
        case .attributeNotStartedError, .stringNotStartedError:
            message = "SVG attribute values must be enclosed in quotes"
        case .attributeNotFinishedError, .stringNotClosedError:
            message = "SVG attribute value is missing its closing quote"
        case .attributeHasNoValueError:
            message = "SVG attribute is missing a value"
        case .attributeRedefinedError:
            message = "SVG element has a duplicate attribute"
        case .undeclaredEntityError:
            message = "Unknown XML entity in SVG"
            hint = "Use &amp; for a literal '&'."
        case .entityReferenceWithoutNameError, .entityReferenceMissingSemiError:
            message = "Invalid XML entity in SVG"
            hint = "Use &amp; for a literal '&'."
        case .commentNotFinishedError:
            message = "SVG comment is missing its closing '-->'"
        case .gtRequiredError:
            message = "SVG tag is missing its closing '>'"
        default:
            let detail = (error?.userInfo["NSXMLParserErrorMessage"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            message = detail.flatMap { $0.isEmpty ? nil : "Invalid SVG XML: " + $0 } ?? "Invalid SVG XML syntax"
        }
        self.init(message: message, hint: hint, line: parser.lineNumber, column: parser.columnNumber)
    }

    var message: String {
        switch self {
        case let .invalidDocument(message, _, _, _): message
        case let .missingElement(id, _): "SVG element '#\(id)' not found"
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case let .invalidDocument(_, hint, _, _): hint
        case .missingElement: nil
        }
    }

    var errorDescription: String? {
        switch self {
        case let .invalidDocument(message, _, line, _): "\(message) on line \(line)."
        case .missingElement: message
        }
    }
}

/// XML callbacks only collect nodes. Geometry conversion and reference resolution happen
/// after parse() returns: XMLParser must never be reentered from a delegate callback.
final class SVGDocument {
    private let root: SVGElement
    private let elementsByID: [String: SVGElement]

    init(data: Data, isCancelled: @escaping CancellationHandler) throws {
        let delegate = SVGXMLDelegate(isCancelled: isCancelled)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        let succeeded = parser.parse()
        if isCancelled() { throw CancellationError() }
        if let error = delegate.error { throw error }
        guard succeeded, let root = delegate.root else {
            throw SVGImportError(parser: parser, error: parser.parserError)
        }
        guard root.name == "svg" else {
            throw SVGImportError(message: "Expected an SVG document", line: root.line)
        }
        self.root = root
        self.elementsByID = delegate.elementsByID
    }

    func shapes(
        options: SVGImportOptions,
        isCancelled: @escaping CancellationHandler,
        warn: @escaping (String, Int) -> Void
    ) throws -> SVGGeometry {
        guard options.dpi.isFinite, options.dpi > 0 else {
            throw SVGImportError(message: "SVG DPI must be positive", line: root.line)
        }
        var foundSelection = options.id == nil && options.layer == nil
        func warning(_ message: String, _ element: SVGElement) {
            warn(message, element.line)
        }
        let page = try root.pageMatrix(dpi: options.dpi, csg: options.csg)
        let clipping = SVGClipping(
            elements: elementsByID,
            detail: options.detail,
            isCancelled: isCancelled,
            warn: warning
        )
        var hierarchy: [[SVGGeometry]] = [[]]
        func visit(
            _ element: SVGElement, matrix parentMatrix: SVGMatrix, style inherited: [String: String],
            selected parentSelected: Bool, inLayer parentInLayer: Bool, references: Set<String>, depth: Int
        ) throws {
            if isCancelled() { throw CancellationError() }
            guard depth < 256 else { throw SVGImportError(message: "SVG nesting is too deep", line: element.line) }
            let a = element.attributes
            var shapePaths: [Path]?
            var includeInHierarchy = options.id == nil
            hierarchy.append([])
            defer {
                let children = hierarchy.removeLast()
                if !includeInHierarchy {
                    // Ancestor transforms are already baked into the selected paths.
                    hierarchy[hierarchy.count - 1].append(contentsOf: children)
                } else if shapePaths != nil || !children.isEmpty {
                    let path = shapePaths.map { paths in
                        paths.count == 1 ? paths[0] : Path(subpaths: paths, windingRule: .nonZero)
                    }
                    hierarchy[hierarchy.count - 1].append(SVGGeometry(
                        path: path, id: a["id"], line: element.line, children: children
                    ))
                }
            }
            func build() throws {
                let style = element.style(inheriting: inherited)
                let inLayer = parentInLayer || (options.layer != nil && a["inkscape:label"] == options.layer)
                var selected = parentSelected ||
                    (options.id != nil && a["id"] == options.id && (options.layer == nil || inLayer)) ||
                    (options.id == nil && options.layer != nil && inLayer)
                includeInHierarchy = options.id == nil || selected
                if selected { foundSelection = true }
                if style["display"] == "none" || style["visibility"] == "hidden" { return }
                let matrix = try parentMatrix * SVGMatrix.parse(a["transform"] ?? "", line: element.line)
                if options.csg, style["clip-path"] != nil || style["mask"] != nil {
                    warning("SVG clipping and masking are not supported", element)
                } else if style["mask"] != nil {
                    warning("SVG masking is not supported", element)
                }
                switch element.name {
                case "defs", "symbol":
                    // Definitions are instantiated by <use>, or explicitly selected by ID.
                    if references.isEmpty {
                        guard let id = options.id else { return }
                        selected = a["id"] == id
                    }
                case "svg", "g", "a": break
                case "title", "desc", "metadata", "clipPath": return
                case "use":
                    guard selected else { return }
                    let href = a["href"] ?? a["xlink:href"] ?? ""
                    guard href.hasPrefix("#") else {
                        warning("External SVG references are not supported", element)
                        return
                    }
                    let id = String(href.dropFirst()).removingPercentEncoding ?? String(href.dropFirst())
                    guard !references.contains(id) else {
                        throw SVGImportError(message: "Circular SVG reference '#\(id)'", line: element.line)
                    }
                    guard let target = elementsByID[id] else {
                        warning("SVG element '#\(id)' not found", element)
                        return
                    }
                    let offset = try SVGMatrix.translation(element.length("x"), element.length("y"))
                    try visit(
                        target,
                        matrix: matrix * offset,
                        style: style,
                        selected: true,
                        inLayer: inLayer,
                        references: references.union([id]),
                        depth: depth + 1
                    )
                    return
                case "text":
                    guard selected else { return }
                    guard !options.csg else {
                        warning("Unsupported SVG element 'text'", element)
                        return
                    }
                    #if canImport(CoreText)
                    shapePaths = try element.textPaths(
                        style: style,
                        elements: elementsByID,
                        detail: options.detail,
                        isCancelled: isCancelled,
                        paintOverride: options.paintOverride,
                        warn: warning
                    ).map { path in
                        try clipping.transformed(path, by: matrix, element: element)
                    }
                    #else
                    warning("SVG text is not supported on this platform", element)
                    #endif
                    return
                case "path", "rect", "circle", "ellipse", "polygon", "polyline", "line":
                    guard selected else { return }
                    let path = try element.path(detail: options.detail, segments: options.segments)
                    let paths: [Path]
                    if options.csg {
                        var closed = [Path]()
                        for subpath in path.subpaths {
                            if subpath.isClosed {
                                closed.append(subpath)
                            } else {
                                let width = try SVGElement.length(style["stroke-width"] ?? "1", line: element.line)
                                closed += try svgStroke(
                                    subpath,
                                    width: width < 0.01 ? 1 : width,
                                    cap: style["stroke-linecap"] ?? "butt",
                                    join: style["stroke-linejoin"] ?? "miter",
                                    detail: options.segments?(width / 2) ?? options.detail,
                                    isCancelled: isCancelled
                                ).subpaths
                            }
                        }
                        // OpenSCAD fills each imported shape using even-odd before taking the union.
                        paths = [Path(subpaths: closed, windingRule: .evenOdd)]
                    } else {
                        let windingRule: Path.WindingRule = style["fill-rule"] == "evenodd" ? .evenOdd : .nonZero
                        paths = [Path(subpaths: path.subpaths.map { subpath in
                            subpath.withColor(SVGPaint.paint(
                                style: style,
                                closed: subpath.isClosed,
                                element: element,
                                paintOverride: options.paintOverride,
                                warn: warning
                            ))
                        }, windingRule: windingRule)]
                    }
                    shapePaths = try paths.filter { !$0.isEmpty }.map { path in
                        try clipping.transformed(path, by: matrix, element: element)
                    }
                    return
                default:
                    if selected { warning("Unsupported SVG element '\(element.name)'", element) }
                    return
                }
                for child in element.children {
                    try visit(
                        child,
                        matrix: matrix,
                        style: style,
                        selected: selected,
                        inLayer: inLayer,
                        references: references,
                        depth: depth + 1
                    )
                }
            }
            try build()
            if !options.csg, element.name != "clipPath", shapePaths != nil || !hierarchy.last!.isEmpty {
                let style = element.style(inheriting: inherited)
                if let value = style["clip-path"], value != "none" {
                    let localBounds = try Bounds(clipping.contents(
                        element, style: style, references: references, depth: depth, applyClips: false
                    ))
                    if let boundary = try clipping.region(
                        value,
                        bounds: localBounds,
                        element: element,
                        references: references,
                        depth: depth
                    ) {
                        let matrix = try parentMatrix * SVGMatrix.parse(a["transform"] ?? "", line: element.line)
                        let boundary = try clipping.transformed(boundary, by: matrix, element: element)
                        shapePaths = try shapePaths.map { try $0.map { try clipping.clip($0, to: boundary) } }
                        hierarchy[hierarchy.count - 1] = try hierarchy.last!.map { shape in
                            try shape.mapPaths { try clipping.clip($0, to: boundary) }
                        }
                    }
                }
            }
        }
        try visit(root, matrix: page, style: [:], selected: foundSelection, inLayer: false, references: [], depth: 0)
        if !foundSelection, let id = options.id {
            throw SVGImportError.missingElement(id, options: elementsByID.keys.sorted())
        }
        if !foundSelection {
            warning("SVG selection '\(options.id.map { "#" + $0 } ?? options.layer ?? "")' not found", root)
        }
        var geometry = hierarchy[0].first ?? SVGGeometry(id: root.attributes["id"])
        if options.center {
            let offset = -Bounds(geometry.paths).center
            geometry = geometry.mapPaths { $0.translated(by: offset) }
        }
        if options.csg {
            guard let union = Path.union(geometry.paths, isCancelled: isCancelled) else {
                throw SVGImportError(message: "Unable to combine SVG shapes", line: root.line)
            }
            geometry = SVGGeometry(path: union)
        }
        if isCancelled() { throw CancellationError() }
        return geometry
    }
}

/// Resolves clip definitions separately from scene selection, so fragment imports retain
/// ancestor clips and object bounds include unselected siblings.
private struct SVGClipping {
    let elements: [String: SVGElement]
    let detail: Int
    let isCancelled: CancellationHandler
    let warn: (String, SVGElement) -> Void

    func transformed(_ path: Path, by matrix: SVGMatrix, element: SVGElement) throws -> Path {
        guard path.points.allSatisfy({ matrix.apply($0.position).components.allSatisfy(\.isFinite) }) else {
            throw SVGImportError(message: "SVG transform overflow", line: element.line)
        }
        return path.mapPoints { $0.withPosition(matrix.apply($0.position)) }
    }

    func clip(_ path: Path, to boundary: Path) throws -> Path {
        if isCancelled() { throw CancellationError() }
        if boundary.isEmpty { return .empty }
        if path.hasColors, path.svgUniformColor == nil {
            // Preserve distinct solid paints when clipping creates new boundary edges.
            // Group matching contours so holes remain part of their filled region.
            var groups = [(color: Color?, paths: [Path])]()
            for subpath in path.subpaths {
                let color = subpath.svgUniformColor
                if let index = groups.firstIndex(where: { $0.color == color }) {
                    groups[index].paths.append(subpath)
                } else { groups.append((color, [subpath])) }
            }
            if groups.count > 1 {
                let paths = try groups.map { group in
                    try clip(Path(subpaths: group.paths, windingRule: path.windingRule), to: boundary)
                }
                return Path(subpaths: paths, windingRule: path.windingRule)
            }
        }
        let closed = Path(subpaths: path.subpaths.filter(\.isClosed), windingRule: path.windingRule)
        let open = Path(subpaths: path.subpaths.filter { !$0.isClosed })
        guard let region = closed.intersection(boundary, isCancelled: isCancelled),
              let fragments = open.split(along: boundary, isCancelled: isCancelled)
        else { throw SVGImportError(message: "Unable to clip SVG geometry", line: 1) }
        let result = Path(subpaths: region.subpaths + fragments.inside.subpaths, windingRule: path.windingRule)
        if path.hasColors, let color = path.svgUniformColor { return result.withColor(color) }
        return result
    }

    func region(
        _ value: String,
        bounds: Bounds,
        element: SVGElement,
        references: Set<String>,
        depth: Int
    ) throws -> Path? {
        if isCancelled() { throw CancellationError() }
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if value == "none" { return nil }
        guard value.hasPrefix("url("), value.hasSuffix(")") else {
            warn("Unsupported SVG clip-path '\(value)'", element)
            return nil
        }
        let reference = value.dropFirst(4).dropLast()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "\"'")))
        guard reference.hasPrefix("#") else {
            warn("External SVG clip references are not supported", element)
            return nil
        }
        let id = String(reference.dropFirst()).removingPercentEncoding ?? String(reference.dropFirst())
        guard !references.contains(id) else {
            throw SVGImportError(message: "Circular SVG clip reference '#\(id)'", line: element.line)
        }
        guard let target = elements[id], target.name == "clipPath" else {
            warn("SVG clipPath '#\(id)' not found", element)
            return nil
        }
        let units = target.attributes["clipPathUnits"] ?? "userSpaceOnUse"
        let matrix: SVGMatrix
        switch units {
        case "userSpaceOnUse": matrix = .identity
        case "objectBoundingBox":
            // SVG ignores object-bounding-box effects on zero-width or zero-height geometry.
            guard bounds.size.x > 0, bounds.size.y > 0 else { return nil }
            matrix = SVGMatrix(a: bounds.size.x, d: bounds.size.y, e: bounds.min.x, f: bounds.min.y)
        default:
            warn("Unsupported SVG clipPathUnits '\(units)'", target)
            return nil
        }
        var ancestors = [SVGElement]()
        var parent = target.parent
        while let element = parent {
            ancestors.append(element)
            parent = element.parent
        }
        let inherited = ancestors.reversed().reduce([String: String]()) { $1.style(inheriting: $0) }
        let paths = try elementPaths(
            target,
            inherited: inherited,
            references: references.union([id]),
            depth: depth + 1,
            applyClips: true
        )
        guard let path = Path.union(paths, isCancelled: isCancelled) else {
            throw SVGImportError(message: "Unable to combine SVG clip shapes", line: target.line)
        }
        return try transformed(path, by: matrix, element: target)
    }

    func elementPaths(
        _ element: SVGElement,
        inherited: [String: String],
        references: Set<String>,
        depth: Int,
        applyClips: Bool
    ) throws -> [Path] {
        let style = element.style(inheriting: inherited)
        var paths = try contents(element, style: style, references: references, depth: depth, applyClips: applyClips)
        if applyClips, let value = style["clip-path"],
           let boundary = try region(
               value,
               bounds: Bounds(paths),
               element: element,
               references: references,
               depth: depth
           )
        {
            paths = try paths.map { try clip($0, to: boundary) }
        }
        let matrix = try SVGMatrix.parse(element.attributes["transform"] ?? "", line: element.line)
        return try paths.map { try transformed($0, by: matrix, element: element) }
    }

    /// Local-space geometry before the element's own transform or clip.
    func contents(
        _ element: SVGElement,
        style: [String: String],
        references: Set<String>,
        depth: Int,
        applyClips: Bool
    ) throws -> [Path] {
        if isCancelled() { throw CancellationError() }
        guard depth < 256 else { throw SVGImportError(message: "SVG nesting is too deep", line: element.line) }
        if style["display"] == "none" || style["visibility"] == "hidden" { return [] }
        switch element.name {
        case "clipPath", "svg", "g", "a", "symbol":
            return try element.children.flatMap { child in
                // Clip definitions are resources, never visible child geometry.
                if child.name == "clipPath" || child.name == "defs" { return [Path]() }
                return try elementPaths(
                    child,
                    inherited: style,
                    references: references,
                    depth: depth + 1,
                    applyClips: applyClips
                )
            }
        case "use":
            let href = element.attributes["href"] ?? element.attributes["xlink:href"] ?? ""
            guard href.hasPrefix("#") else {
                if applyClips { warn("External SVG references are not supported", element) }
                return []
            }
            let id = String(href.dropFirst()).removingPercentEncoding ?? String(href.dropFirst())
            guard !references.contains(id) else {
                throw SVGImportError(message: "Circular SVG reference '#\(id)'", line: element.line)
            }
            guard let target = elements[id] else {
                if applyClips { warn("SVG element '#\(id)' not found", element) }
                return []
            }
            let paths = try elementPaths(
                target,
                inherited: style,
                references: references.union([id]),
                depth: depth + 1,
                applyClips: applyClips
            )
            let matrix = try SVGMatrix.translation(element.length("x"), element.length("y"))
            return try paths.map { try transformed($0, by: matrix, element: element) }
        case "text":
            #if canImport(CoreText)
            return try element.textPaths(
                style: style,
                elements: elements,
                detail: detail,
                isCancelled: isCancelled,
                applyPaint: false, warn: applyClips ? warn : { _, _ in }
            )
            #else
            if applyClips { warn("SVG text is not supported on this platform", element) }
            return []
            #endif
        case "path", "rect", "circle", "ellipse", "polygon", "polyline", "line":
            let path = try element.path(detail: detail, segments: nil)
            guard applyClips else { return [path] }
            let rule = style["clip-rule"] ?? "nonzero"
            if rule != "nonzero", rule != "evenodd" {
                warn("Unsupported SVG clip-rule '\(rule)'", element)
            }
            let contours = path.subpaths.map { $0.closed() }.filter { $0.points.count > 3 && $0.isPlanar }
            return [Path(subpaths: contours, windingRule: rule == "evenodd" ? .evenOdd : .nonZero)]
        case "defs", "title", "desc", "metadata": return []
        default:
            if applyClips { warn("Unsupported SVG clip element '\(element.name)'", element) }
            return []
        }
    }
}

/// Solid paints only. Geometry import does not render separate fill/stroke layers.
private enum SVGPaint {
    static func opacity(_ value: String) -> Double? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let percentage = value.hasSuffix("%")
        guard let number = Double(percentage ? String(value.dropLast()) : value), number.isFinite else { return nil }
        return min(1, max(0, number / (percentage ? 100 : 1)))
    }

    static func color(_ value: String) -> Color? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let color = Color(svgColor: value) { return color }
        guard let start = value.firstIndex(of: "("), value.hasSuffix(")") else { return nil }
        let name = String(value[..<start])
        let components = value[value.index(after: start) ..< value.index(before: value.endIndex)]
            .split { $0.isWhitespace || $0 == "," || $0 == "/" }.map(String.init)
        guard components.count == 3 || components.count == 4,
              let alpha = components.count == 4 ? opacity(components[3]) : 1 else { return nil }
        if name == "rgb" || name == "rgba" {
            let rgb = components.prefix(3).compactMap { value -> Double? in
                if value.hasSuffix("%") { return opacity(value) }
                guard let number = Double(value), number.isFinite else { return nil }
                return min(1, max(0, number / 255))
            }
            guard rgb.count == 3 else { return nil }
            return Color(red: rgb[0], green: rgb[1], blue: rgb[2], alpha: alpha)
        }
        if name == "hsl" || name == "hsla" {
            var hue = components[0]
            var divisor = 360.0
            for (unit, scale) in [("deg", 360.0), ("grad", 400.0), ("rad", 2 * Double.pi), ("turn", 1.0)] {
                if hue.hasSuffix(unit) { hue = String(hue.dropLast(unit.count)); divisor = scale; break }
            }
            guard let h = Double(hue), h.isFinite, components[1].hasSuffix("%"), components[2].hasSuffix("%"),
                  let saturation = opacity(components[1]), let lightness = opacity(components[2])
            else { return nil }
            let normalized = (h / divisor).truncatingRemainder(dividingBy: 1)
            let sector = (normalized < 0 ? normalized + 1 : normalized) * 6
            let chroma = (1 - abs(2 * lightness - 1)) * saturation
            let secondary = chroma * (1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1))
            let rgb: (Double, Double, Double) = switch sector {
            case ..<1: (chroma, secondary, 0)
            case ..<2: (secondary, chroma, 0)
            case ..<3: (0, chroma, secondary)
            case ..<4: (0, secondary, chroma)
            case ..<5: (secondary, 0, chroma)
            default: (chroma, 0, secondary)
            }
            let offset = lightness - chroma / 2
            return Color(red: rgb.0 + offset, green: rgb.1 + offset, blue: rgb.2 + offset, alpha: alpha)
        }
        return nil
    }

    static func paint(
        style: [String: String], closed: Bool, element: SVGElement,
        paintOverride: Color? = nil, warn: (String, SVGElement) -> Void
    ) -> Color? {
        var key = closed ? "fill" : "stroke"
        if closed, style["fill"] == "none" { key = "stroke" }
        var value = style[key] ?? (key == "fill" ? "black" : "none")
        if value == "currentColor" { value = style["color"] ?? "black" }
        var color: Color?
        if value != "none" {
            color = Self.color(value)
            if color == nil { warn("Unsupported SVG paint '\(value)'", element) }
        }
        // The override replaces the source paint and its alpha before applying SVG opacity.
        if let paintOverride { color = paintOverride }
        let opacityKey = key + "-opacity"
        let paintOpacity = opacity(style[opacityKey] ?? "1") ?? 1
        for key in ["opacity", opacityKey] {
            if let value = style[key], opacity(value) == nil { warn("Invalid SVG \(key) '\(value)'", element) }
        }
        let alpha = paintOpacity * (Double(style["_svgOpacity"] ?? "") ?? 1)
        if color == nil, alpha < 1 { color = .white }
        color?.alpha *= alpha
        return color
    }
}

private final class SVGElement {
    let name: String
    let attributes: [String: String]
    let line: Int
    weak var parent: SVGElement?
    var children = [SVGElement]()
    var content = [Content]()

    enum Content {
        case text(String)
        case element(SVGElement)
    }

    init(name: String, attributes: [String: String], line: Int) {
        self.name = name.split(separator: ":").last.map(String.init) ?? name
        self.attributes = attributes
        self.line = line
    }

    /// Expand a font declaration in place so later longhands override it and omitted traits reset.
    private static func fontProperties(_ value: String) -> [String: String]? {
        if value == "inherit" || value == "unset" {
            return [
                "font-family": "inherit",
                "font-size": "inherit",
                "font-weight": "inherit",
                "font-style": "inherit",
                "line-height": "inherit",
            ]
        }
        var remaining = value.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        func token() -> String {
            let word = remaining.prefix { !$0.isWhitespace && $0 != "/" }
            remaining = remaining.dropFirst(word.count).drop(while: \.isWhitespace)
            return word.lowercased()
        }
        var weight = "normal", style = "normal"
        while !remaining.isEmpty {
            let word = token()
            switch word {
            case "normal": continue
            case "italic", "oblique": style = word
            case "bold", "bolder", "lighter": weight = word
            default:
                if let number = Double(word), (1 ... 1000).contains(number) {
                    weight = word
                    continue
                }
                guard isFontLength(word) else { return nil }
                var height = "normal"
                if remaining.first == "/" {
                    remaining = remaining.dropFirst().drop(while: \.isWhitespace)
                    height = token()
                    guard height == "normal" || isFontLength(height) else { return nil }
                }
                // Leave quotes, spaces and fallback families to the existing font resolver.
                guard !remaining.isEmpty else { return nil }
                return [
                    "font-family": String(remaining),
                    "font-size": word,
                    "font-weight": weight,
                    "font-style": style,
                    "line-height": height,
                ]
            }
        }
        return nil
    }

    private static func isFontLength(_ value: String) -> Bool {
        let size: Double? = if value.hasSuffix("em") {
            Double(value.dropLast(2))
        } else if value.hasSuffix("%") {
            Double(value.dropLast())
        } else {
            try? length(value, line: 0)
        }
        return size.map { $0.isFinite && $0 >= 0 } ?? false
    }

    func style(inheriting inherited: [String: String]) -> [String: String] {
        var style = inherited
        func set(_ key: String, _ value: String) {
            if key == "font" {
                if let properties = Self.fontProperties(value) {
                    style.merge(properties) { _, value in value }
                }
            } else if key == "text-decoration" {
                style["text-decoration-line"] = value
                style["text-decoration-style"] = nil
            } else {
                style[key] = value
            }
        }
        if let language = attributes["xml:lang"] ?? attributes["lang"] {
            style["lang"] = language
        }
        style.removeValue(forKey: "inline-size")
        style.removeValue(forKey: "clip-path")
        style.removeValue(forKey: "mask")
        style.removeValue(forKey: "opacity")
        for key in ["clip-path", "mask", "opacity"] {
            if let value = attributes[key] { style[key] = value }
        }
        for key in [
            "display",
            "visibility",
            "stroke-width",
            "stroke-linecap",
            "stroke-linejoin",
            "fill-rule",
            "clip-rule",
            "fill", "stroke", "color", "fill-opacity", "stroke-opacity",
            "font",
            "font-family",
            "font-size",
            "line-height",
            "inline-size",
            "font-weight",
            "font-style",
            "letter-spacing",
            "word-spacing",
            "text-anchor",
            "dominant-baseline",
            "alignment-baseline",
            "baseline-shift",
            "vertical-align",
            "text-decoration",
            "text-decoration-line",
            "text-decoration-style",
            "direction",
            "xml:space",
            "white-space",
            "writing-mode",
            "text-orientation",
        ] {
            if let value = attributes[key] { set(key, value) }
        }
        for declaration in (attributes["style"] ?? "").split(separator: ";") {
            let parts = declaration.split(separator: ":", maxSplits: 1)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if parts.count == 2 { set(parts[0], parts[1]) }
        }
        for (key, value) in style where value == "inherit" {
            style[key] = inherited[key]
        }
        if style["color"] == "currentColor" { style["color"] = inherited["color"] }
        let parentOpacity = Double(inherited["_svgOpacity"] ?? "") ?? 1
        style["_svgOpacity"] = String(parentOpacity * (SVGPaint.opacity(style["opacity"] ?? "1") ?? 1))
        return style
    }

    func length(_ name: String, default fallback: Double = 0) throws -> Double {
        try attributes[name].map { try Self.length($0, line: line) } ?? fallback
    }

    /// Converts explicit physical units to SVG user units (96 units per inch).
    static func length(_ text: String, line: Int) throws -> Double {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let units: [(String, Double)] = [
            ("px", 1),
            ("mm", 96 / 25.4),
            ("cm", 96 / 2.54),
            ("in", 96),
            ("pt", 96 / 72),
            ("pc", 16),
        ]
        for (suffix, scale) in units where text.hasSuffix(suffix) {
            guard let value = Double(text.dropLast(suffix.count)), value.isFinite else {
                throw SVGImportError(message: "Invalid SVG length '\(text)'", line: line)
            }
            return value * scale
        }
        guard let value = Double(text), value.isFinite else {
            throw SVGImportError(message: "Unsupported SVG length '\(text)'", line: line)
        }
        return value
    }

    func path(detail: Int, segments: ((Double) throws -> Int)?) throws -> Path {
        switch name {
        case "path":
            return try parsePath(attributes["d"] ?? "", detail: detail)
        case "line":
            return try .line([length("x1"), length("y1")], [length("x2"), length("y2")])
        case "polygon", "polyline":
            let numbers = try svgNumbers(attributes["points"] ?? "", line: line)
            guard numbers.count.isMultiple(of: 2)
            else { throw SVGImportError(message: "Invalid SVG points", line: line) }
            let path = Path(stride(from: 0, to: numbers.count, by: 2).map { .point(numbers[$0], numbers[$0 + 1]) })
            return name == "polygon" ? path.closed() : path
        case "circle", "ellipse":
            let rx = try length(name == "circle" ? "r" : "rx")
            let ry = try name == "circle" ? rx : length("ry")
            try validateNonNegativeLengths([rx, ry], subject: "SVG radius")
            if rx == 0 || ry == 0 { return .empty }
            return try .ellipse(width: rx * 2, height: ry * 2, segments: max(3, segments?(max(rx, ry)) ?? detail))
                .translated(by: [
                    length("cx"),
                    length("cy"),
                ])
        case "rect":
            let w = try length("width"), h = try length("height")
            try validateNonNegativeLengths([w, h], subject: "SVG dimensions")
            if w == 0 || h == 0 { return .empty }
            let x = try length("x"), y = try length("y")
            let rx = try min(w / 2, length("rx", default: length("ry")))
            let ry = try min(h / 2, length("ry", default: length("rx")))
            try validateNonNegativeLengths([rx, ry], subject: "SVG radius")
            if rx == 0 || ry == 0 { return .rectangle(width: w, height: h).translated(by: [x + w / 2, y + h / 2]) }
            let d = "M\(x + rx) \(y)H\(x + w - rx)A\(rx) \(ry) 0 0 1 \(x + w) \(y + ry)V\(y + h - ry)A\(rx) \(ry) 0 0 1 \(x + w - rx) \(y + h)H\(x + rx)A\(rx) \(ry) 0 0 1 \(x) \(y + h - ry)V\(y + ry)A\(rx) \(ry) 0 0 1 \(x + rx) \(y)Z"
            return try Path(SVGPath(string: d, with: .init(invertYAxis: false)), detail: max(1, detail / 4))
        default: return .empty
        }
    }

    private func validateNonNegativeLengths(_ lengths: [Double], subject: String) throws {
        let constraint = ValueConstraint.nonNegative(subject: subject)
        do {
            for length in lengths {
                _ = try constraint.validate(.number(length))
            }
        } catch let RuntimeErrorType.custom(message, _) {
            throw SVGImportError(message: message, line: line)
        }
    }

    private func parsePath(_ data: String, detail: Int) throws -> Path {
        do {
            return try Path(SVGPath(string: data, with: .init(invertYAxis: false)), detail: max(1, detail / 4))
        } catch {
            throw SVGImportError(message: "Invalid SVG path: \(error.localizedDescription)", line: line)
        }
    }

    func pageMatrix(dpi: Double, csg: Bool) throws -> SVGMatrix {
        let viewBox = try attributes["viewBox"].map { try svgNumbers($0, line: line) }
        if let viewBox, viewBox.count != 4 || viewBox[2] <= 0 || viewBox[3] <= 0 {
            throw SVGImportError(message: "Invalid SVG viewBox", line: line)
        }
        func dimension(_ name: String, fallback: Double) throws -> Double {
            guard let value = attributes[name] else { return fallback * 25.4 / dpi }
            if value.hasSuffix("%"), let percent = Double(value.dropLast()), percent.isFinite {
                return fallback * percent / 100 * 25.4 / dpi
            }
            let n = try Self.length(value, line: line)
            return n * 25.4 / (Double(value) == nil ? 96 : dpi)
        }
        let width = try dimension("width", fallback: viewBox?[2] ?? 0)
        let height = try dimension("height", fallback: viewBox?[3] ?? 0)
        try validateNonNegativeLengths([width, height], subject: "SVG dimensions")
        guard let v = viewBox else {
            // OpenSCAD leaves user coordinates unscaled when viewBox is absent.
            let scale = csg ? 1 : 25.4 / dpi
            return SVGMatrix(a: scale, d: -scale, f: height)
        }
        var sx = width / v[2], sy = height / v[3]
        var ax = 0.0, ay = 0.0
        let aspect = attributes["preserveAspectRatio"] ?? "xMidYMid meet"
        if !aspect.contains("none") {
            sx = aspect.contains("slice") ? max(sx, sy) : min(sx, sy)
            sy = sx
            ax = (width - v[2] * sx) * (aspect.contains("xMin") ? 0 : aspect.contains("xMax") ? 1 : 0.5)
            ay = (height - v[3] * sy) * (aspect.contains("YMin") ? 0 : aspect.contains("YMax") ? 1 : 0.5)
        }
        return SVGMatrix(a: sx, d: -sy, e: ax - sx * v[0], f: height - ay + sy * v[1] * (csg ? -1 : 1))
    }
}

#if canImport(CoreText)

private struct SVGTextLength {
    static let attribute = NSAttributedString.Key("SVGTextLengthScope")

    let width: Double
    let scalesGlyphs: Bool
    let parent: Int?
    var children = [Int]()
    var range: Range<Int>?
}

/// A decoration keeps the metrics and paint of the element that introduced it,
/// even when a descendant changes the font or fill.
private struct SVGTextDecoration: Equatable {
    static let attribute = NSAttributedString.Key("SVGTextDecorations")

    let line: TextDecoration
    let height: Double
    let thickness: Double
    let color: Color?

    init(_ line: TextDecoration, font: CTFont, color: Color?) {
        self.line = line
        self.color = color
        self.thickness = CTFontGetUnderlineThickness(font)
        self.height = switch line {
        case .underline: CTFontGetUnderlinePosition(font)
        case .overline: CTFontGetAscent(font) + thickness / 2
        case .strikethrough: CTFontGetXHeight(font) / 2
        }
    }

    /// Use the final advances, including gaps introduced by textLength.
    func paths(
        from start: Double,
        to end: Double,
        y: Double,
        rotation: Double,
        in chunk: SVGTextChunk,
        isCancelled: CancellationHandler
    ) throws -> [Path] {
        guard end > start, thickness > 0, (abs(start) + abs(end) + abs(y) + thickness).isFinite else { return [] }
        guard let guide = chunk.guide else {
            let line = Path.rectangle(width: end - start, height: thickness, color: color)
                .translated(by: [(end - start) / 2, -height])
            let angle = rotation * .pi / 180
            return [line.mapPoints {
                let p = $0.position
                return $0.withPosition([
                    start + cos(angle) * p.x - sin(angle) * p.y,
                    y + sin(angle) * p.x + cos(angle) * p.y,
                ])
            }]
        }
        let anchor = chunk.anchor.offset(for: guide.length, rightToLeft: chunk.rightToLeft)
        let origin = guide.wraps ? guide.startOffset + anchor : 0
        let lower = max(start, origin), upper = min(end, origin + guide.length)
        guard lower < upper else { return [] }
        var paths = [Path]()
        var distance = 0.0
        for subpath in guide.path.subpaths {
            if isCancelled() { throw CancellationError() }
            let length = subpath.length
            let a = guide.wraps ? lower : max(0, lower - distance)
            let b = guide.wraps ? upper : min(length, upper - distance)
            distance += length
            guard a < b else { continue }
            let segment = subpath.interpolated(from: a, to: b, isCancelled: isCancelled)
            let edges = segment.orderedEdges
            guard let first = edges.first, let last = edges.last else { continue }
            var top = [PathPoint](), bottom = [PathPoint]()
            func append(_ point: Vector, _ before: Vector, _ after: Vector) {
                let tangent = (before + after) / max(0.125, 1 + before.dot(after))
                let normal = Vector(tangent.y, -tangent.x)
                top.append(.point(point + normal * (height - y + thickness / 2), color: color))
                bottom.append(.point(point + normal * (height - y - thickness / 2), color: color))
            }
            var previous = segment.isClosed ? last.direction : first.direction
            for edge in edges {
                if isCancelled() { throw CancellationError() }
                append(edge.start, previous, edge.direction)
                previous = edge.direction
            }
            if segment.isClosed {
                paths.append(Path(top).closed())
                paths.append(Path(bottom.reversed()).closed())
            } else {
                append(last.end, previous, previous)
                paths.append(Path(top + bottom.reversed()).closed())
            }
        }
        return paths
    }
}

private enum SVGTextOrientation {
    // Unicode Vertical_Orientation values Upright and Transformed_Upright.
    static let upright = try? NSRegularExpression(pattern: #"[\p{vo=U}\p{vo=Tu}]"#)
    static let sideways = NSAttributedString.Key("SVGSideways")
}

private extension NSAttributedString {
    /// Measure styled text as a single paragraph, including words that span multiple tspans.
    func svgLineRanges(width: Double, isCancelled: CancellationHandler) -> [NSRange] {
        let typesetter = CTTypesetterCreateWithAttributedString(self)
        let string = string as NSString
        let breaks = CFStringTokenizerCreate(
            nil, string, CFRange(location: 0, length: length), kCFStringTokenizerUnitLineBreak, nil
        )
        var start = 0
        var lines = [NSRange]()
        while start < length {
            if isCancelled() { return [] }
            let count = CTTypesetterSuggestLineBreak(typesetter, start, width)
            var end = min(length, start + max(1, count))
            // Core Text splits a word that exceeds the entire line. SVG lets it overflow.
            if end < length, let breaks, !CFStringTokenizerGoToTokenAtIndex(breaks, end - 1).isEmpty {
                let token = CFStringTokenizerGetCurrentTokenRange(breaks)
                if token.location + token.length > end {
                    end = token.location > start ? token.location : token.location + token.length
                }
            }
            var visibleEnd = end
            while visibleEnd > start, string.character(at: visibleEnd - 1) == 0x20 {
                visibleEnd -= 1
            }
            if visibleEnd > start {
                lines.append(NSRange(location: start, length: visibleEnd - start))
            }
            start = end
        }
        return lines
    }
}

private struct SVGTextRun {
    static let baseline = NSAttributedString.Key("SVGBaseline")
    static let lineHeight = NSAttributedString.Key("SVGLineHeight")

    let text: NSAttributedString
    let line: CTLine
    let x: Double
    let y: Double
    let rotation: Double
}

private struct SVGTextChunk {
    let runs: [SVGTextRun]
    let start: Double
    let firstX: Double
    let advance: Double
    let anchor: TextAlignment.Horizontal
    let rightToLeft: Bool
    let guide: TextGuide?
}

private struct SVGTextGlyph {
    let outline: CGPath?
    let color: Color?
    let decorations: [SVGTextDecoration]
    let scope: Int?
    let cluster: Int
    let rotation: Double
    let y: Double
    var x: Double
    var advance: Double
    var scale = 1.0

    func path(at x: Double, in chunk: SVGTextChunk, detail: Int) -> Path? {
        guard let outline, scale.isFinite, scale > 0, advance.isFinite else { return nil }
        let bounds = outline.boundingBox
        let margin = max(abs(bounds.minX), abs(bounds.maxX)) * scale + max(abs(bounds.minY), abs(bounds.maxY))
        guard (abs(x) + abs(y) + abs(advance) + margin).isFinite else { return nil }
        let angle = rotation * .pi / 180
        let c = cos(angle), s = sin(angle)
        let midpoint = x + advance / 2
        let frame: (point: Vector, tangent: Vector)
        if let guide = chunk.guide {
            guard midpoint.isFinite else { return nil }
            if guide.wraps {
                let phase = midpoint - guide.startOffset
                let anchor = chunk.anchor.offset(for: guide.length, rightToLeft: chunk.rightToLeft)
                guard phase >= anchor, phase < anchor + guide.length else { return nil }
            } else if midpoint < 0 || midpoint > guide.length {
                return nil
            }
            frame = guide.frame(at: midpoint)
        } else {
            frame = ([midpoint, 0], .unitX)
        }

        func position(_ point: CGPoint) -> CGPoint {
            let dx = c * point.x * scale + s * point.y
            let rise = -s * point.x * scale + c * point.y - y
            if let guide = chunk.guide, guide.stretchesGlyphs {
                let frame = guide.frame(at: x + dx)
                return CGPoint(frame.point + Vector(frame.tangent.y, -frame.tangent.x) * rise)
            }
            let normal = Vector(frame.tangent.y, -frame.tangent.x)
            return CGPoint(frame.point + frame.tangent * (dx - advance / 2) + normal * rise)
        }

        let projected = CGMutablePath()
        var previous = CGPoint.zero, start = CGPoint.zero
        func addLine(to point: CGPoint) {
            if let guide = chunk.guide, guide.stretchesGlyphs, guide.length > 0 {
                let span = abs(c * (point.x - previous.x) * scale + s * (point.y - previous.y))
                let steps = Int(min(64, ceil(span / guide.length * Double(detail) * 8)))
                if steps > 1 {
                    for step in 1 ..< steps {
                        let t = Double(step) / Double(steps)
                        projected.addLine(to: position(CGPoint(
                            x: previous.x + (point.x - previous.x) * t,
                            y: previous.y + (point.y - previous.y) * t
                        )))
                    }
                }
            }
            projected.addLine(to: position(point))
            previous = point
        }
        outline.applyWithBlock {
            let element = $0.pointee
            let points = element.points
            switch element.type {
            case .moveToPoint:
                projected.move(to: position(points[0]))
                start = points[0]
                previous = start
            case .addLineToPoint:
                addLine(to: points[0])
            case .addQuadCurveToPoint:
                projected.addQuadCurve(to: position(points[1]), control: position(points[0]))
                previous = points[1]
            case .addCurveToPoint:
                projected.addCurve(
                    to: position(points[2]),
                    control1: position(points[0]),
                    control2: position(points[1])
                )
                previous = points[2]
            case .closeSubpath:
                if chunk.guide?.stretchesGlyphs == true, previous != start { addLine(to: start) }
                projected.closeSubpath()
            @unknown default: break
            }
        }
        let path = Path(projected, windingRule: .nonZero, detail: detail, color: color)
        return path.faceNormal.dot(.unitZ) < 0 ? path.inverted() : path
    }
}

private struct SVGTextLayout {
    var glyphs = [SVGTextGlyph]()
    var lengths: [SVGTextLength]
    var chunkRanges = [Range<Int>]()

    init(chunks: [SVGTextChunk], lengths: [SVGTextLength], isCancelled: CancellationHandler) throws {
        self.lengths = lengths
        var origin = 0.0
        var character = 0
        for chunk in chunks {
            let start = glyphs.count
            for run in chunk.runs {
                if isCancelled() { throw CancellationError() }
                var shaped = [SVGTextGlyph]()
                let string = run.text.string as NSString
                for runGlyphs in CTLineGetGlyphRuns(run.line) as! [CTRun] {
                    let attributes = CTRunGetAttributes(runGlyphs) as! [NSAttributedString.Key: Any]
                    guard let fontValue = attributes[.font] else { continue }
                    let font = fontValue as! CTFont
                    let scope = attributes[SVGTextLength.attribute] as? Int
                    let decorations = attributes[SVGTextDecoration.attribute] as? [SVGTextDecoration] ?? []
                    let color = (attributes[.foregroundColor] as? OSColor).map(Color.init)
                    let matrix = CTRunGetTextMatrix(runGlyphs)
                    for index in 0 ..< CTRunGetGlyphCount(runGlyphs) {
                        if index.isMultiple(of: 256), isCancelled() { throw CancellationError() }
                        let range = CFRangeMake(index, 1)
                        var glyph = CGGlyph(), position = CGPoint.zero, advance = CGSize.zero, stringIndex = 0
                        CTRunGetGlyphs(runGlyphs, range, &glyph)
                        CTRunGetPositions(runGlyphs, range, &position)
                        CTRunGetAdvances(runGlyphs, range, &advance)
                        CTRunGetStringIndices(runGlyphs, range, &stringIndex)
                        position = position.applying(matrix)
                        if stringIndex >= 0, stringIndex < string.length {
                            stringIndex = string.rangeOfComposedCharacterSequence(at: stringIndex).location
                        }
                        var outline = CTFontCreatePathForGlyph(font, glyph, nil)
                        if attributes[.init(kCTVerticalFormsAttributeName as String)] as? Bool == true {
                            // Keep the pen on the column axis for anchoring, length adjustment and decorations.
                            // Apply the vertical origin and the run rotation to the outline instead.
                            var translation = CGSize.zero
                            CTFontGetVerticalTranslationsForGlyphs(font, &glyph, &translation, 1)
                            let delta = CGPoint(x: translation.width, y: translation.height).applying(matrix)
                            position.x -= delta.x
                            position.y -= delta.y
                            var transform = matrix
                            transform.tx = delta.x
                            transform.ty = delta.y
                            outline = outline?.copy(using: &transform)
                        } else if attributes[SVGTextOrientation.sideways] != nil {
                            let center = (CTFontGetAscent(font) - CTFontGetDescent(font)) / 2
                            var transform = CGAffineTransform(translationX: 0, y: -center)
                            outline = outline?.copy(using: &transform)
                        }
                        shaped.append(SVGTextGlyph(
                            outline: outline, color: color,
                            decorations: decorations, scope: scope,
                            cluster: character + stringIndex, rotation: run.rotation, y: run.y - position.y,
                            x: origin + run.x - chunk.start + position.x, advance: advance.width
                        ))
                    }
                }
                for glyph in shaped.sorted(by: { $0.cluster < $1.cluster }) {
                    var scope = glyph.scope
                    while let index = scope {
                        let start = self.lengths[index].range?.lowerBound ?? glyphs.count
                        self.lengths[index].range = start ..< (glyphs.count + 1)
                        scope = self.lengths[index].parent
                    }
                    glyphs.append(glyph)
                }
                character += string.length
            }
            chunkRanges.append(start ..< glyphs.count)
            origin += chunk.advance
        }
        let roots = lengths.indices.filter { lengths[$0].parent == nil }
        try applyChildren(roots, in: glyphs.indices, isCancelled: isCancelled)
    }

    private func bounds(of range: Range<Int>) -> ClosedRange<Double> {
        var lower = Double.infinity, upper = -Double.infinity
        for glyph in glyphs[range] {
            lower = min(lower, glyph.x, glyph.x + glyph.advance)
            upper = max(upper, glyph.x, glyph.x + glyph.advance)
        }
        return lower ... upper
    }

    private mutating func applyChildren(
        _ children: [Int],
        in range: Range<Int>,
        isCancelled: CancellationHandler
    ) throws {
        var shift = 0.0
        var start = range.lowerBound
        for child in children {
            guard let childRange = lengths[child].range else { continue }
            for index in start ..< childRange.lowerBound { glyphs[index].x += shift }
            let adjustment = try adjust(child, in: childRange, isCancelled: isCancelled)
            for index in childRange { glyphs[index].x += shift }
            shift += adjustment
            start = childRange.upperBound
        }
        for index in start ..< range.upperBound { glyphs[index].x += shift }
    }

    private mutating func adjust(
        _ scope: Int, in range: Range<Int>, isCancelled: CancellationHandler
    ) throws -> Double {
        if isCancelled() { throw CancellationError() }
        let originalEnd = bounds(of: range).upperBound
        let spec = lengths[scope]
        try applyChildren(spec.children, in: range, isCancelled: isCancelled)
        let extent = bounds(of: range)
        let width = extent.upperBound - extent.lowerBound

        // A resolved descendant moves as one unit and keeps its own glyph dimensions.
        let children = spec.children.compactMap { lengths[$0].range }
        var groups = [(range: Range<Int>, extent: ClosedRange<Double>, fixed: Bool)]()
        var index = range.lowerBound, child = 0
        while index < range.upperBound {
            if isCancelled() { throw CancellationError() }
            let fixed = child < children.count && index == children[child].lowerBound
            var end = index + 1
            if fixed {
                end = children[child].upperBound
                child += 1
            } else {
                while end < range.upperBound, glyphs[end].cluster == glyphs[index].cluster,
                      glyphs[end].scope == glyphs[index].scope
                { end += 1 }
            }
            groups.append((index ..< end, bounds(of: index ..< end), fixed))
            index = end
        }
        groups.sort { $0.extent.lowerBound < $1.extent.lowerBound }
        if spec.scalesGlyphs {
            let fixedWidth = groups.lazy.filter(\.fixed)
                .reduce(0.0) { $0 + $1.extent.upperBound - $1.extent.lowerBound }
            if width > fixedWidth {
                let scale = max(0, spec.width - fixedWidth) / (width - fixedWidth)
                var fixedBefore = 0.0
                for group in groups {
                    let start = group.extent.lowerBound
                    let adjusted = extent.lowerBound + fixedBefore + (start - extent.lowerBound - fixedBefore) * scale
                    for index in group.range {
                        if group.fixed {
                            glyphs[index].x += adjusted - start
                        } else {
                            glyphs[index].x = adjusted + (glyphs[index].x - start) * scale
                            glyphs[index].advance *= scale
                            glyphs[index].scale *= scale
                        }
                    }
                    if group.fixed { fixedBefore += group.extent.upperBound - start }
                }
            }
        } else if groups.count > 1 {
            let spacing = (spec.width - width) / Double(groups.count - 1)
            for (index, group) in groups.enumerated() {
                for glyph in group.range { glyphs[glyph].x += Double(index) * spacing }
            }
        }
        return bounds(of: range).upperBound - originalEnd
    }

    func paths(chunks: [SVGTextChunk], detail: Int, isCancelled: CancellationHandler) throws -> [Path] {
        var paths = [Path]()
        for (chunk, range) in zip(chunks, chunkRanges) where !range.isEmpty {
            let extent = bounds(of: range)
            let advance = extent.upperBound - extent.lowerBound
            let x = chunk.firstX - extent.lowerBound + chunk.anchor.offset(for: advance, rightToLeft: chunk.rightToLeft)
            for glyph in glyphs[range] {
                if isCancelled() { throw CancellationError() }
                if let path = glyph.path(at: glyph.x + x, in: chunk, detail: detail) {
                    paths.append(path)
                }
            }
            // A single line can span several Core Text runs, including spaces.
            for line in TextDecoration.allCases {
                var index = range.lowerBound
                while index < range.upperBound {
                    let first = glyphs[index]
                    index += 1
                    guard let decoration = first.decorations.first(where: { $0.line == line }) else { continue }
                    let start = index - 1
                    while index < range.upperBound, first.rotation == 0, glyphs[index].rotation == 0,
                          glyphs[index].y == first.y, glyphs[index].decorations.contains(decoration)
                    {
                        index += 1
                    }
                    let span = bounds(of: start ..< index)
                    paths += try decoration.paths(
                        from: span.lowerBound + x, to: span.upperBound + x, y: first.y,
                        rotation: first.rotation, in: chunk, isCancelled: isCancelled
                    )
                }
            }
        }
        return paths
    }
}

private extension SVGElement {
    /// Resolves a text baseline in the text element's own coordinate system.
    func textGuide(
        elements: [String: SVGElement],
        detail: Int,
        font: CTFont,
        warn: (String, SVGElement) -> Void
    ) throws -> TextGuide? {
        let path: Path
        var declaredLength: Double?
        if let data = attributes["path"] {
            path = try parsePath(data, detail: detail)
        } else {
            let href = attributes["href"] ?? attributes["xlink:href"] ?? ""
            guard href.hasPrefix("#") else {
                warn(
                    href.isEmpty ? "SVG textPath is missing a path" : "External SVG references are not supported",
                    self
                )
                return nil
            }
            let fragment = String(href.dropFirst())
            let id = fragment.removingPercentEncoding ?? fragment
            guard let target = elements[id] else {
                warn("SVG element '#\(id)' not found", self)
                return nil
            }
            guard ["path", "rect", "circle", "ellipse", "polygon", "polyline", "line"].contains(target.name) else {
                warn("Unsupported SVG textPath target '\(target.name)'", self)
                return nil
            }
            if let rawLength = target.style(inheriting: [:])["path-length"] ?? target.attributes["pathLength"],
               rawLength != "none"
            {
                let length = try Self.length(rawLength, line: target.line)
                guard length.isFinite, length >= 0 else {
                    throw SVGImportError(message: "Invalid SVG pathLength", line: target.line)
                }
                declaredLength = length
            }
            var guide = try target.path(detail: detail, segments: nil)
            if !guide.isEmpty {
                switch target.name {
                case "circle", "ellipse":
                    // SVG starts at the rightmost point and proceeds clockwise in screen coordinates.
                    let rx = try target.length(target.name == "circle" ? "r" : "rx")
                    let ry = try target.name == "circle" ? rx : target.length("ry")
                    guide = try .circle(radius: 1, segments: detail).rotated(by: .roll(.halfPi))
                        .scaled(by: [rx, ry, 1]).translated(by: [target.length("cx"), target.length("cy")])
                case "rect" where guide.points.count == 5:
                    let corners = guide.points.dropFirst()
                    guide = Path(Array(corners) + [corners[corners.startIndex]])
                default: break
                }
            }
            let matrix = try SVGMatrix.parse(target.attributes["transform"] ?? "", line: target.line)
            let positions = guide.points.map { matrix.apply($0.position) }
            guard positions.allSatisfy({ $0.components.allSatisfy(\.isFinite) }) else {
                throw SVGImportError(message: "SVG transform overflow", line: target.line)
            }
            path = guide.mapPoints { $0.withPosition(matrix.apply($0.position)) }
        }

        let length = path.length
        guard length.isFinite, length > 0 else { return nil }
        let rawOffset = (attributes["startOffset"] ?? "0").trimmingCharacters(in: .whitespacesAndNewlines)
        let startOffset: Double
        if rawOffset.hasSuffix("%"), let fraction = Double(rawOffset.dropLast()) {
            startOffset = fraction / 100 * length
        } else {
            let offset = try textLength(rawOffset, font: font)
            startOffset = offset == 0 ? 0 : offset * (length / (declaredLength ?? length))
        }
        guard startOffset.isFinite else {
            if declaredLength == 0 { return nil }
            throw SVGImportError(message: "Invalid SVG textPath startOffset", line: line)
        }
        if let method = attributes["method"], method != "align", method != "stretch" {
            warn("Unsupported SVG textPath method '\(method)'", self)
        }
        let guide = attributes["side"] == "right" ? Path(
            subpaths: path.subpaths.reversed().map { $0.inverted() }, windingRule: path.windingRule
        ) : path
        return TextGuide(path: guide, startOffset: startOffset, stretchesGlyphs: attributes["method"] == "stretch")
    }

    func textLengths(_ value: String, font: CTFont, vertical: Bool) throws -> [Double] {
        let scanner = Scanner(string: value)
        scanner.locale = Locale(identifier: "en_US_POSIX")
        scanner.charactersToBeSkipped = nil
        let separators = CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ","))
        var values = [Double]()
        while true {
            _ = scanner.scanCharacters(from: separators)
            if scanner.isAtEnd { return values }
            guard let number = scanner.scanDouble(), number.isFinite else {
                throw SVGImportError(message: "Invalid SVG text position list", line: line)
            }
            let unit = scanner.scanString("%") ?? scanner.scanCharacters(from: .letters) ?? ""
            try values.append(textLength(String(number) + unit, font: font, vertical: vertical))
        }
    }

    func textLength(_ rawValue: String, font: CTFont, vertical: Bool = false) throws -> Double {
        let result = try resolveTextLength(rawValue, font: font, vertical: vertical)
        guard result.isFinite else { throw SVGImportError(message: "Invalid SVG text length", line: line) }
        return result
    }

    private func resolveTextLength(_ rawValue: String, font: CTFont, vertical: Bool) throws -> Double {
        let size = CTFontGetSize(font)
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasSuffix("%"), let fraction = Double(value.dropLast()) {
            var viewport = parent
            while let element = viewport {
                if element.name == "svg" {
                    if let viewBox = element.attributes["viewBox"],
                       let dimension = try svgNumbers(viewBox, line: element.line).dropFirst(vertical ? 3 : 2).first
                    {
                        return fraction / 100 * dimension
                    }
                    if let dimension = element.attributes[vertical ? "height" : "width"], !dimension.hasSuffix("%") {
                        return try fraction / 100 * Self.length(dimension, line: element.line)
                    }
                }
                viewport = element.parent
            }
            return fraction / 100 * (vertical ? 150 : 300)
        }
        for (unit, scale) in [("em", size), ("ex", CTFontGetXHeight(font))] where value.hasSuffix(unit) {
            if let amount = Double(value.dropLast(unit.count)) { return amount * scale }
        }
        if value.hasSuffix("ch"), let amount = Double(value.dropLast(2)) {
            var zero: UniChar = 0x30, glyph = CGGlyph(), advance = CGSize.zero
            if CTFontGetGlyphsForCharacters(font, &zero, &glyph, 1) {
                CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
                return amount * advance.width
            }
            return amount * size / 2
        }
        return try Self.length(value, line: line)
    }

    /// SVG Y coordinates increase downwards, so the alphabetic baseline is below the top edge.
    func baselineOffset(
        style: [String: String],
        font: CTFont,
        warn: (String, SVGElement) -> Void
    ) -> Double {
        let alignment = style["alignment-baseline"] ?? style["dominant-baseline"] ?? "auto"
        switch alignment {
        case "auto", "alphabetic", "baseline", "use-script", "no-change", "reset-size": return 0
        case "middle": return CTFontGetXHeight(font) / 2
        case "central": return (CTFontGetAscent(font) - CTFontGetDescent(font)) / 2
        case "text-before-edge", "text-top", "before-edge": return CTFontGetAscent(font)
        case "text-after-edge", "text-bottom", "after-edge", "ideographic": return -CTFontGetDescent(font)
        case "hanging": return CTFontGetAscent(font) * 0.8
        case "mathematical": return CTFontGetXHeight(font) / 2
        default:
            warn("Unsupported SVG baseline '\(alignment)'", self)
            return 0
        }
    }

    /// Shifts accumulate across nested spans but never change the pen position of a sibling.
    func baselineShift(
        _ declaration: [String: String],
        font: CTFont,
        warn: (String, SVGElement) -> Void
    ) throws -> Double {
        guard let value = declaration["baseline-shift"] ?? declaration["vertical-align"] else { return 0 }
        let size = CTFontGetSize(font)
        switch value {
        case "baseline", "initial", "unset": return 0
        case "super": return size * 0.4
        case "sub": return -size * 0.2
        default:
            if value.hasSuffix("%"), let percent = Double(value.dropLast()) {
                return percent / 100 * size
            }
            if let offset = try? textLength(value, font: font) { return offset }
            warn("Unsupported SVG baseline shift '\(value)'", self)
            return 0
        }
    }

    func textPaths(
        style: [String: String],
        elements: [String: SVGElement],
        detail: Int,
        isCancelled: @escaping CancellationHandler,
        applyPaint: Bool = true,
        paintOverride: Color? = nil,
        warn: (String, SVGElement) -> Void
    ) throws -> [Path] {
        // Reuse horizontal layout in inline and block coordinates, then rotate back to SVG coordinates.
        let mode = style["writing-mode"] ?? "horizontal-tb"
        let vertical = ["vertical-rl", "vertical-lr", "tb", "tb-rl"].contains(mode)
        if !vertical, !["horizontal-tb", "lr", "lr-tb", "rl", "rl-tb"].contains(mode) {
            warn("Unsupported SVG writing mode '\(mode)'", self)
        }
        let text = NSMutableAttributedString(string: "")
        var previousWasSpace = true
        var lineStart: Double?
        var inlineSize: Double?
        var x = 0.0, y = 0.0
        var chunkStart = 0.0
        var chunkFirstX = 0.0
        var chunkAlignment: (anchor: TextAlignment.Horizontal, rightToLeft: Bool)?
        var chunks = [SVGTextChunk]()
        var runs = [SVGTextRun]()
        var lengths = [SVGTextLength]()
        var hasDecoratedSpans = false
        var guide: TextGuide?
        var preserveSpace = false
        var rotation = 0.0
        var runBaseline = 0.0
        struct PositionList {
            var values: [String: [Double]]
            var index = 0
        }
        var positions = [PositionList]()
        func position(_ name: String) -> Double? {
            for list in positions.reversed() {
                guard let values = list.values[name], !values.isEmpty else { continue }
                if list.index < values.count { return values[list.index] }
                if name == "rotate" { return values.last }
            }
            return nil
        }
        func appendRun(_ string: NSAttributedString, baseline: Double) {
            guard string.length > 0 else { return }
            let line = CTLineCreateWithAttributedString(string)
            runs.append(SVGTextRun(text: string, line: line, x: x, y: y + baseline, rotation: rotation))
            x += CTLineGetTypographicBounds(line, nil, nil, nil)
        }
        func flushRun() {
            appendRun(NSAttributedString(attributedString: text), baseline: runBaseline)
            text.deleteCharacters(in: NSRange(location: 0, length: text.length))
        }
        func flushChunk() {
            guard let alignment = chunkAlignment else { return }
            func finishLine() {
                chunks.append(SVGTextChunk(
                    runs: runs, start: chunkStart, firstX: chunkFirstX, advance: x - chunkStart,
                    anchor: alignment.anchor, rightToLeft: alignment.rightToLeft, guide: guide
                ))
                runs.removeAll()
            }
            if !preserveSpace, text.string.hasSuffix(" ") {
                text.deleteCharacters(in: NSRange(location: text.length - 1, length: 1))
            }
            if let inlineSize, guide == nil {
                var step = 0.0
                for range in text.svgLineRanges(width: inlineSize, isCancelled: isCancelled) {
                    if isCancelled() { return }
                    x = chunkFirstX
                    y += mode == "vertical-lr" ? -step : step
                    step = 0
                    text.enumerateAttribute(SVGTextRun.lineHeight, in: range) { value, _, _ in
                        step = max(step, value as? Double ?? 0)
                    }
                    text.enumerateAttribute(SVGTextRun.baseline, in: range) { baseline, subrange, _ in
                        appendRun(text.attributedSubstring(from: subrange), baseline: baseline as? Double ?? 0)
                    }
                    finishLine()
                }
                text.deleteCharacters(in: NSRange(location: 0, length: text.length))
            } else {
                flushRun()
                finishLine()
            }
            chunkAlignment = nil
        }
        func append(
            _ node: SVGElement,
            style inherited: [String: String],
            size parentSize: Double,
            scope parentScope: Int?,
            decorations inheritedLines: [SVGTextDecoration],
            baselineShift: Double = 0
        ) throws {
            if isCancelled() { throw CancellationError() }
            var style = node === self ? inherited : node.style(inheriting: inherited)
            if style["display"] == "none" || style["visibility"] == "hidden" { return }
            let size: Double = if let value = style["font-size"] {
                if value.hasSuffix("%"), let percent = Double(value.dropLast()) {
                    parentSize * percent / 100
                } else if value.hasSuffix("em"), let factor = Double(value.dropLast(2)) {
                    parentSize * factor
                } else {
                    try Self.length(value, line: node.line)
                }
            } else { parentSize }
            guard size.isFinite, size >= 0 else {
                throw SVGImportError(message: "Invalid SVG font size", line: node.line)
            }
            // Resolve relative sizes once before passing the computed style to children.
            style["font-size"] = String(size)
            let families = CTFont.familyNames(in: style["font-family"] ?? "serif")
            let pointSize = max(size, 0.001)
            let matchedFont = families.lazy.compactMap { CTFont.matching($0, size: pointSize) }.first
            var font = matchedFont ?? CTFontCreateWithName("Times" as CFString, pointSize, nil)
            if matchedFont == nil {
                warn("Unknown SVG font '\(families.joined(separator: ", "))'", node)
            }
            var traits: CTFontSymbolicTraits = []
            let weight = style["font-weight"] ?? "normal"
            if weight == "bold" || weight == "bolder" || (Double(weight) ?? 400) >= 600 {
                traits.insert(.traitBold)
            }
            if ["italic", "oblique"].contains(style["font-style"] ?? "") { traits.insert(.traitItalic) }
            font = font.withTraits(traits, mask: [.traitBold, .traitItalic]) ?? font
            var lineHeight = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
            if let height = style["line-height"], height != "normal" {
                let resolved: Double? = if let multiplier = Double(height) {
                    multiplier * size
                } else if height.hasSuffix("%"), let percent = Double(height.dropLast()) {
                    percent / 100 * size
                } else {
                    try? node.textLength(height, font: font)
                }
                if let resolved, resolved.isFinite, resolved >= 0 {
                    lineHeight = resolved
                    // Only unitless multipliers scale with a descendant's own font size.
                    if Double(height) == nil { style["line-height"] = "\(resolved)px" }
                } else {
                    warn("Unsupported SVG line height '\(height)'", node)
                    style["line-height"] = "normal"
                }
            }
            if node === self, let value = style["inline-size"], value != "auto",
               style["white-space"] != "pre", style["white-space"] != "nowrap"
            {
                if let width = try? node.textLength(value, font: font, vertical: vertical), width >= 0 {
                    inlineSize = width > 0 ? width : nil
                } else {
                    warn("Unsupported SVG inline size '\(value)'", node)
                }
            }
            var baseline: TextGuide?
            if node.name == "textPath" {
                guard let source = try node.textGuide(elements: elements, detail: detail, font: font, warn: warn) else {
                    return
                }
                let path = vertical ? TextGuide(
                    path: source.path.mapPoints { $0.withPosition([$0.position.y, -$0.position.x]) },
                    startOffset: source.startOffset, stretchesGlyphs: source.stretchesGlyphs
                ) : source
                baseline = path
                flushChunk()
                guide = path
                x = path.startOffset
                y = 0
                chunkStart = x
                rotation = 0
                previousWasSpace = true
            }
            defer {
                if let baseline {
                    flushChunk()
                    guide = nil
                    let endpoint = baseline.path.isClosed && baseline.path.subpaths.count == 1 ?
                        baseline.path.interpolatedPoint(at: baseline.startOffset) : baseline.path.points.last
                    x = endpoint?.position.x ?? 0
                    y = endpoint?.position.y ?? 0
                    chunkStart = x
                    rotation = 0
                }
            }
            var lists = [String: [Double]]()
            for key in ["x", "y", "dx", "dy", "rotate"] {
                if let value = node.attributes[key] {
                    lists[key] = try key == "rotate" ? svgNumbers(value, line: node.line) :
                        node.textLengths(value, font: font, vertical: key.hasSuffix("y"))
                }
            }
            if vertical {
                for (inline, block) in [("x", "y"), ("dx", "dy")] {
                    let original = lists[inline]
                    lists[inline] = lists[block]
                    lists[block] = original?.map { -$0 }
                }
            }
            positions.append(PositionList(values: lists))
            defer { positions.removeLast() }
            if lists["x"]?.isEmpty == false || lists["y"]?.isEmpty == false {
                previousWasSpace = true
            }
            var attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
            ]
            let localStyle = node.style(inheriting: [:])
            let declaration = node === self ? style : localStyle
            let shift = try baselineShift + node.baselineShift(declaration, font: font, warn: warn)
            let baselineOffset = node.baselineOffset(style: style, font: font, warn: warn) - shift
            guard baselineOffset.isFinite
            else { throw SVGImportError(message: "Invalid SVG baseline", line: node.line) }
            let wrapping = inlineSize != nil && guide == nil
            if wrapping {
                // Defer baseline changes until after line breaking so a shift never splits a word.
                attributes[SVGTextRun.baseline] = baselineOffset
                attributes[SVGTextRun.lineHeight] = lineHeight
            }
            var scope = parentScope
            if let value = localStyle["textLength"] ?? node.attributes["textLength"] {
                let width = try node.textLength(value, font: font)
                guard width.isFinite, width >= 0 else {
                    throw SVGImportError(message: "Invalid SVG textLength", line: node.line)
                }
                let mode = localStyle["lengthAdjust"] ?? node.attributes["lengthAdjust"] ?? "spacing"
                if mode != "spacing", mode != "spacingAndGlyphs" {
                    warn("Unsupported SVG lengthAdjust '\(mode)'", node)
                }
                let index = lengths.count
                lengths.append(SVGTextLength(
                    width: width,
                    scalesGlyphs: mode == "spacingAndGlyphs",
                    parent: parentScope
                ))
                if let parentScope { lengths[parentScope].children.append(index) }
                scope = index
            }
            attributes[SVGTextLength.attribute] = scope
            if let language = style["lang"], !language.isEmpty {
                attributes[.init(kCTLanguageAttributeName as String)] = language
            }
            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.alignment = .left
            paragraphStyle.baseWritingDirection = style["direction"] == "rtl" ? .rightToLeft : .leftToRight
            attributes[.paragraphStyle] = paragraphStyle
            if let spacing = style["letter-spacing"], spacing != "normal" {
                let amount = try node.textLength(spacing, font: font)
                attributes[NSAttributedString.Key(kCTKernAttributeName as String)] = amount
                style["letter-spacing"] = String(amount)
            }
            var wordSpacing: Double?
            if let spacing = style["word-spacing"], spacing != "normal" {
                let amount = try node.textLength(spacing, font: font)
                let kern = NSAttributedString.Key(kCTKernAttributeName as String)
                let total = amount + (attributes[kern] as? Double ?? 0)
                guard total.isFinite else { throw SVGImportError(message: "Invalid SVG word spacing", line: node.line) }
                wordSpacing = total
                style["word-spacing"] = String(amount)
            }
            let color = applyPaint ? SVGPaint.paint(
                style: style,
                closed: true,
                element: node,
                paintOverride: paintOverride,
                warn: warn
            ) : nil
            #if canImport(UIKit)
            attributes[.foregroundColor] = color.map(UIColor.init)
            #elseif canImport(AppKit)
            attributes[.foregroundColor] = color.map(NSColor.init)
            #endif
            var decorations = inheritedLines
            if !inheritedLines.isEmpty { hasDecoratedSpans = true }
            if let value = declaration["text-decoration-line"] {
                for token in value.lowercased().split(whereSeparator: \.isWhitespace) {
                    let line: TextDecoration
                    switch token {
                    case "underline": line = .underline
                    case "overline": line = .overline
                    case "line-through": line = .strikethrough
                    case "none", "initial", "unset", "solid": continue
                    default:
                        warn("Unsupported SVG text decoration '\(token)'", node)
                        continue
                    }
                    decorations.removeAll { $0.line == line }
                    decorations.append(SVGTextDecoration(line, font: font, color: color))
                }
            }
            if let style = declaration["text-decoration-style"], style != "solid" {
                warn("Unsupported SVG text decoration style '\(style)'", node)
            }
            if !decorations.isEmpty {
                attributes[SVGTextDecoration.attribute] = decorations
                for decoration in decorations { attributes[decoration.line.attribute] = 1 }
            }
            for item in node.content {
                switch item {
                case let .text(value):
                    let whitespace = style["white-space"]
                    let preserve = whitespace.map { ["pre", "pre-wrap", "break-spaces"].contains($0) }
                        ?? (style["xml:space"] == "preserve")
                    let breakLines = whitespace != nil && (preserve || whitespace == "pre-line")
                    for var scalar in value.unicodeScalars {
                        if scalar == "\n" || scalar == "\r" {
                            if breakLines {
                                flushChunk()
                                x = lineStart ?? position("x") ?? 0
                                chunkStart = x
                                y += mode == "vertical-lr" ? -lineHeight : lineHeight
                                previousWasSpace = true
                                continue
                            }
                            if whitespace == nil, !preserve, !wrapping { continue }
                            scalar = " "
                        } else if scalar == "\t" {
                            scalar = " "
                        }
                        if !preserve, scalar == " ", previousWasSpace { continue }
                        previousWasSpace = scalar == " "
                        if isCancelled() { throw CancellationError() }
                        // Only the initial text position applies to automatically wrapped SVG text.
                        let positioned = !wrapping || lineStart == nil
                        let absoluteX = positioned ? position("x") : nil
                        let absoluteY = positioned && guide == nil ? position("y") : nil
                        let dx = wrapping ? nil : position("dx"), dy = wrapping ? nil : position("dy")
                        let angle = wrapping ? 0 : position("rotate") ?? 0
                        if absoluteX != nil || absoluteY != nil {
                            flushChunk()
                            if let absoluteX { x = absoluteX }
                            if let absoluteY { y = absoluteY }
                            x += dx ?? 0
                            y += dy ?? 0
                            chunkStart = x
                        } else if !wrapping,
                                  dx != nil || dy != nil || angle != 0 || rotation != 0 || runBaseline !=
                                  baselineOffset
                        {
                            // Keep unpositioned text in one shaped run. Explicit character
                            // adjustments and rotations require a new glyph origin.
                            flushRun()
                            x += dx ?? 0
                            y += dy ?? 0
                        }
                        rotation = angle
                        runBaseline = baselineOffset
                        if size > 0 {
                            if chunkAlignment == nil {
                                let anchor: TextAlignment.Horizontal = switch style["text-anchor"] {
                                case "middle": .center
                                case "end": .trailing
                                default: .leading
                                }
                                chunkAlignment = (anchor, style["direction"] == "rtl")
                                chunkFirstX = x
                                if lineStart == nil { lineStart = x }
                            }
                            var characterAttributes = attributes
                            if vertical {
                                let upright: Bool
                                switch style["text-orientation"] {
                                case "upright": upright = true
                                case "sideways", "sideways-right": upright = false
                                default:
                                    let character = String(scalar)
                                    upright = SVGTextOrientation.upright?.firstMatch(
                                        in: character, range: NSRange(location: 0, length: character.utf16.count)
                                    ) != nil
                                }
                                if upright {
                                    characterAttributes[.init(kCTVerticalFormsAttributeName as String)] = true
                                } else {
                                    characterAttributes[SVGTextOrientation.sideways] = true
                                }
                            }
                            if let wordSpacing, scalar == " " || scalar == "\u{A0}" {
                                characterAttributes[NSAttributedString.Key(kCTKernAttributeName as String)] =
                                    wordSpacing
                            }
                            text.append(NSAttributedString(string: String(scalar), attributes: characterAttributes))
                            preserveSpace = preserve
                        }
                        // Ancestor lists count descendant characters too.
                        // Child values override only the corresponding entries in those lists
                        for index in positions.indices {
                            positions[index].index += 1
                        }
                    }
                case let .element(child):
                    guard child.name == "tspan" || (child.name == "textPath" && node === self) else {
                        warn("Unsupported SVG text element '\(child.name)'", child)
                        continue
                    }
                    if child.name == "tspan", child.attributes["transform"] != nil {
                        warn("SVG tspan transforms are not supported", child)
                    }
                    try append(
                        child, style: style, size: size, scope: scope,
                        decorations: decorations, baselineShift: shift
                    )
                }
            }
        }
        try append(self, style: style, size: 16, scope: nil, decorations: [])
        flushChunk()
        let glyphDetail = max(1, detail / 8)
        if vertical || hasDecoratedSpans || !lengths.isEmpty || chunks
            .contains(where: { $0.guide?.stretchesGlyphs == true })
        {
            let paths = try SVGTextLayout(chunks: chunks, lengths: lengths, isCancelled: isCancelled).paths(
                chunks: chunks, detail: glyphDetail, isCancelled: isCancelled
            )
            guard vertical else { return paths }
            return paths.map { path in
                path.mapPoints { $0.withPosition([-$0.position.y, $0.position.x]) }
            }
        }
        var paths = [Path]()
        for chunk in chunks {
            let offset = chunk.anchor.offset(for: chunk.advance, rightToLeft: chunk.rightToLeft)
            let guide = chunk.guide?.path.scaled(by: [1, -1, 1])
            for run in chunk.runs {
                if let guide {
                    paths += Path.text(
                        run.text, along: guide,
                        offset: [run.x + offset, -run.y, 0], rotation: .degrees(run.rotation),
                        detail: glyphDetail, isCancelled: isCancelled
                    ).map { $0.scaled(by: [1, -1, 1]) }
                } else {
                    let angle = run.rotation * .pi / 180
                    paths += Path.text(run.text, detail: glyphDetail, isCancelled: isCancelled).map { path in
                        path.mapPoints {
                            let p = $0.position
                            return $0.withPosition([
                                run.x + offset + cos(angle) * p.x + sin(angle) * p.y,
                                run.y + sin(angle) * p.x - cos(angle) * p.y,
                                0,
                            ])
                        }
                    }
                }
            }
        }
        return paths
    }
}

#endif

private final class SVGXMLDelegate: NSObject, XMLParserDelegate {
    let isCancelled: CancellationHandler
    var root: SVGElement?
    var error: SVGImportError?
    var elementsByID = [String: SVGElement]()
    private var stack = [SVGElement]()

    init(isCancelled: @escaping CancellationHandler) {
        self.isCancelled = isCancelled
    }

    func parser(
        _ parser: XMLParser,
        didStartElement name: String,
        namespaceURI _: String?,
        qualifiedName _: String?,
        attributes: [String: String]
    ) {
        guard !isCancelled() else { return parser.abortParsing() }
        guard stack.count < 256 else {
            error = SVGImportError(message: "SVG nesting is too deep", line: parser.lineNumber)
            parser.abortParsing()
            return
        }
        let node = SVGElement(name: name, attributes: attributes, line: parser.lineNumber)
        if let parent = stack.last {
            node.parent = parent
            parent.children.append(node)
            parent.content.append(.element(node))
        } else { root = node }
        if let id = attributes["id"] { elementsByID[id] = node }
        stack.append(node)
    }

    func parser(_: XMLParser, foundCharacters string: String) {
        guard let node = stack.last else { return }
        if case let .text(previous)? = node.content.last {
            node.content[node.content.count - 1] = .text(previous + string)
        } else {
            node.content.append(.text(string))
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let string = String(data: CDATABlock, encoding: .utf8) {
            self.parser(parser, foundCharacters: string)
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        // Keep the original diagnostic: parserError may later become a generic "parsing stopped" error.
        if error == nil { error = SVGImportError(parser: parser, error: parseError) }
    }

    func parser(_: XMLParser, didEndElement _: String, namespaceURI _: String?, qualifiedName _: String?) {
        stack.removeLast()
    }
}

/// SVG matrices include skew, so cannot in general be represented by Euclid.Transform.
private struct SVGMatrix {
    var a = 1.0, b = 0.0, c = 0.0, d = 1.0, e = 0.0, f = 0.0
    static let identity = Self()
    static func translation(_ x: Double, _ y: Double) -> Self { .init(e: x, f: y) }
    func apply(_ p: Vector) -> Vector { [a * p.x + c * p.y + e, b * p.x + d * p.y + f, p.z] }
    static func * (l: Self, r: Self) -> Self {
        .init(
            a: l.a * r.a + l.c * r.b,
            b: l.b * r.a + l.d * r.b,
            c: l.a * r.c + l.c * r.d,
            d: l.b * r.c + l.d * r.d,
            e: l.a * r.e + l.c * r.f + l.e,
            f: l.b * r.e + l.d * r.f + l.f
        )
    }

    static func parse(_ text: String, line: Int) throws -> Self {
        var result = Self.identity
        var remaining = text[...]
        while !remaining.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ","))).isEmpty {
            guard let open = remaining.firstIndex(of: "("), let close = remaining.firstIndex(of: ")"),
                  open < close
            else {
                throw SVGImportError(message: "Invalid SVG transform", line: line)
            }
            let name = remaining[..<open]
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ",")))
            let n = try svgNumbers(String(remaining[remaining.index(after: open) ..< close]), line: line)
            let matrix: Self
            switch (name, n.count) {
            case ("matrix", 6): matrix = .init(a: n[0], b: n[1], c: n[2], d: n[3], e: n[4], f: n[5])
            case ("translate", 1), ("translate", 2): matrix = .translation(n[0], n.count == 2 ? n[1] : 0)
            case ("scale", 1), ("scale", 2): matrix = .init(a: n[0], d: n.count == 2 ? n[1] : n[0])
            case ("rotate", 1), ("rotate", 3):
                let r = n[0] * .pi / 180
                let rotation = Self(a: cos(r), b: sin(r), c: -sin(r), d: cos(r))
                matrix = n.count == 3 ? .translation(n[1], n[2]) * rotation * .translation(-n[1], -n[2]) : rotation
            case ("skewX", 1): matrix = .init(c: tan(n[0] * .pi / 180))
            case ("skewY", 1): matrix = .init(b: tan(n[0] * .pi / 180))
            default: throw SVGImportError(message: "Invalid SVG transform '\(name)'", line: line)
            }
            result = result * matrix
            remaining = remaining[remaining.index(after: close)...]
        }
        return result
    }
}

private func svgNumbers(_ text: String, line: Int) throws -> [Double] {
    let scanner = Scanner(string: text)
    scanner.charactersToBeSkipped = .whitespacesAndNewlines.union(.init(charactersIn: ","))
    scanner.locale = Locale(identifier: "en_US_POSIX")
    var numbers = [Double]()
    while !scanner.isAtEnd {
        guard let number = scanner.scanDouble(), number.isFinite else {
            throw SVGImportError(message: "Invalid SVG number list", line: line)
        }
        numbers.append(number)
    }
    return numbers
}

private func svgStroke(
    _ path: Path,
    width: Double,
    cap: String,
    join: String,
    detail: Int,
    isCancelled: CancellationHandler
) throws -> Path {
    let points = path.points.map(\.position)
    guard points.count > 1 else { return .empty }
    let radius = width / 2
    var pieces = [Path]()
    var directions = [Vector]()
    for (a, b) in zip(points, points.dropFirst()) {
        if isCancelled() { throw CancellationError() }
        let delta = b - a
        guard delta.length > 0 else { continue }
        let direction = delta / delta.length
        directions.append(direction)
        let normal = Vector(-direction.y, direction.x) * radius
        let start = cap == "square" && a == points.first ? a - direction * radius : a
        let end = cap == "square" && b == points.last ? b + direction * radius : b
        pieces.append(Path([start + normal, end + normal, end - normal, start - normal].map { PathPoint($0) }).closed())
    }
    if cap == "round" {
        for p in [points[0], points[points.count - 1]] {
            pieces.append(.circle(radius: radius, segments: max(8, detail)).translated(by: p))
        }
    }
    if directions.count == points.count - 1, points.count > 2 {
        for i in 1 ..< points.count - 1 {
            let p = points[i], a = directions[i - 1], b = directions[i]
            if join == "round" {
                pieces.append(.circle(radius: radius, segments: max(8, detail)).translated(by: p))
                continue
            }
            let cross = a.x * b.y - a.y * b.x
            if abs(cross) < 1e-10 { continue }
            let signedRadius = cross > 0 ? -radius : radius
            let n1 = Vector(-a.y, a.x).scaled(by: signedRadius)
            let n2 = Vector(-b.y, b.x).scaled(by: signedRadius)
            let q1 = p + n1, q2 = p + n2
            let delta = q2 - q1
            let tip = q1 + a * ((delta.x * b.y - delta.y * b.x) / cross)
            var corner = [p, q1]
            if join == "miter", (tip - p).length <= radius * 2 { corner.append(tip) }
            corner.append(q2)
            pieces.append(Path(corner.map { PathPoint($0) }).closed())
        }
    }
    return Path.union(pieces, isCancelled: isCancelled) ?? .empty
}

public extension SVGPoint {
    /// Creates an `SVGPoint` from a Euclid `Vector`.
    /// - Parameter point: A Euclid vector.
    init(_ point: Vector) {
        self.init(x: point.x, y: point.y)
    }
}

public extension SVGPath {
    /// Creates an `SVGPath` from a Euclid `Path`.
    /// - Parameter path: The `Path` to convert.
    init(_ path: Path) {
        self.init(commands: path.subpaths.flatMap { path -> [SVGCommand] in
            guard let start = path.points.first?.position else { return [] }
            var commands: [SVGCommand] = [.moveTo(SVGPoint(start))]
            for point in path.points.dropFirst() {
                commands.append(.lineTo(.init(point.position)))
            }
            commands.append(.end)
            return commands
        })
    }
}

public extension Vector {
    /// Creates a `Vector` from an `SVGPoint`.
    /// - Parameter svgPoint: An SVG point.
    init(_ svgPoint: SVGPoint) {
        self.init(svgPoint.x, svgPoint.y)
    }
}

public extension Path {
    /// Creates a `Path` from an `SVGPath`.
    /// - Parameters:
    ///   - svgPath: The `SVGPath` to convert.
    ///   - windingRule: The fill rule to apply. Defaults to SVG's nonzero rule.
    ///   - detail: The detail level to apply when converting curves to line segments.
    ///   - color: An optional `Color` to apply to the path.
    init(_ svgPath: SVGPath, windingRule: WindingRule = .nonZero, detail: Int = 4, color: Color? = nil) {
        var paths = [Path]()
        var points = [PathPoint]()
        var startingPoint = Vector.zero
        var firstCommand: SVGCommand?
        var lastCommand: SVGCommand?
        func endPath() {
            if points.count > 1 {
                if points.count > 2, points.first == points.last,
                   let firstCommand
                {
                    updateLastPoint(nextCommand: firstCommand)
                }
                paths.append(Path(points))
            }
            points.removeAll()
            firstCommand = nil
        }
        func updateLastPoint(nextCommand: SVGCommand) {
            if points.isEmpty {
                points.append(.point(startingPoint, color: color))
                return
            }
            guard let lastElement = lastCommand else {
                return
            }
            let p0, p1, p2: Vector, isCurved: Bool
            switch nextCommand {
            case .moveTo:
                points[points.count - 1].isCurved = false
                return
            case .end:
                if let firstElement = firstCommand {
                    updateLastPoint(nextCommand: firstElement)
                }
                return
            case let .lineTo(point):
                p2 = Vector(point)
                isCurved = false
            case let .quadratic(control, _), let .cubic(control, _, _):
                p2 = Vector(control)
                isCurved = true
            case .arc:
                preconditionFailure()
            }
            switch lastElement {
            case .moveTo, .end:
                return
            case let .lineTo(point):
                guard points.count > 1, isCurved else {
                    return
                }
                p0 = points[points.count - 2].position
                p1 = Vector(point)
            case let .quadratic(control, point), let .cubic(_, control, point):
                p0 = Vector(control)
                p1 = Vector(point)
            case .arc:
                preconditionFailure()
            }
            let d0 = (p1 - p0).normalized()
            let d1 = (p2 - p1).normalized()
            let isTangent = abs(d0.dot(d1)) > 0.99
            points[points.count - 1].isCurved = isTangent
        }
        func addCommand(_ command: SVGCommand) {
            switch command {
            case let .moveTo(point):
                endPath()
                startingPoint = Vector(point)
            case let .lineTo(point):
                updateLastPoint(nextCommand: command)
                points.append(.point(Vector(point), color: color))
            case let .quadratic(p1, p2):
                updateLastPoint(nextCommand: command)
                let p0 = points.last?.position ?? startingPoint
                if bezierIsLinear(from: p0, controls: [Vector(p1)], to: Vector(p2)) {
                    points.append(.point(Vector(p2), color: color))
                    break
                }
                guard detail > 0 else {
                    points.append(.curve(Vector(p1), color: color))
                    points.append(.point(Vector(p2), color: color))
                    break
                }
                let detail = max(detail, 2)
                var t = 0.0
                let step = 1 / Double(detail)
                for _ in 1 ..< detail {
                    t += step
                    points.append(.curve(
                        quadraticBezier(p0.x, p1.x, p2.x, t),
                        quadraticBezier(p0.y, p1.y, p2.y, t),
                        color: color
                    ))
                }
                points.append(.point(Vector(p2), color: color))
            case let .cubic(p1, p2, p3):
                updateLastPoint(nextCommand: command)
                let p0 = points.last?.position ?? startingPoint
                if bezierIsLinear(from: p0, controls: [Vector(p1), Vector(p2)], to: Vector(p3)) {
                    points.append(.point(Vector(p3), color: color))
                    break
                }
                guard detail > 0 else {
                    points.append(.curve(Vector(p1), color: color))
                    points.append(.curve(Vector(p2), color: color))
                    points.append(.point(Vector(p3), color: color))
                    break
                }
                let detail = max(detail * 2, 3)
                var t = 0.0
                let step = 1 / Double(detail)
                for _ in 1 ..< detail {
                    t += step
                    points.append(.curve(
                        cubicBezier(p0.x, p1.x, p2.x, p3.x, t),
                        cubicBezier(p0.y, p1.y, p2.y, p3.y, t),
                        color: color
                    ))
                }
                points.append(.point(Vector(p3), color: color))
            case let .arc(arc):
                let p0 = points.last?.position ?? startingPoint
                arc.asBezierPath(from: SVGPoint(p0)).forEach(addCommand)
                return
            case .end:
                if points.last?.position != points.first?.position {
                    points.append(points[0])
                }
                startingPoint = points.first?.position ?? .zero
                endPath()
            }
            switch command {
            case .moveTo, .end:
                break
            default:
                firstCommand = command
            }
            lastCommand = command
        }
        svgPath.commands.forEach(addCommand)
        endPath()
        self.init(subpaths: paths, windingRule: windingRule)
    }
}

/// Returns true when a Bezier follows a straight line from start to end without doubling back.
/// Such curves need no intermediate samples when converted to a Euclid path.
private func bezierIsLinear(from start: Vector, controls: [Vector], to end: Vector) -> Bool {
    let linearityTolerance = 1e-8
    let direction = end - start
    let lengthSquared = direction.lengthSquared
    guard lengthSquared > 0 else {
        return false
    }
    var previousT = 0.0
    for control in controls {
        let offset = control - start
        let t = offset.dot(direction) / lengthSquared
        guard t >= previousT, t <= 1,
              offset.cross(direction).lengthSquared <=
              linearityTolerance * linearityTolerance * lengthSquared
        else {
            return false
        }
        previousT = t
    }
    return true
}

private func quadraticBezier(_ p0: Double, _ p1: Double, _ p2: Double, _ t: Double) -> Double {
    let oneMinusT = 1 - t
    let c0 = oneMinusT * oneMinusT * p0
    let c1 = 2 * oneMinusT * t * p1
    let c2 = t * t * p2
    return c0 + c1 + c2
}

private func cubicBezier(_ p0: Double, _ p1: Double, _ p2: Double, _ p3: Double, _ t: Double) -> Double {
    let oneMinusT = 1 - t
    let oneMinusTSquared = oneMinusT * oneMinusT
    let c0 = oneMinusTSquared * oneMinusT * p0
    let c1 = 3 * oneMinusTSquared * t * p1
    let c2 = 3 * oneMinusT * t * t * p2
    let c3 = t * t * t * p3
    return c0 + c1 + c2 + c3
}

private extension Path {
    var svgUniformColor: Color? {
        let color = points.first?.color ?? .white
        return points.allSatisfy { ($0.color ?? .white) == color } ? color : nil
    }
}

extension Color {
    static let svgColorNames = svgNamedColors.keys.sorted()

    init?(svgColor: String, allowBareHex: Bool = true) {
        if let hex = Self.svgNamedColors[svgColor.lowercased()] {
            self.init(hexString: hex)
        } else {
            guard allowBareHex || svgColor.hasPrefix("#") else { return nil }
            self.init(hexString: svgColor)
        }
    }

    // CSS Color Module Level 4 named colors, plus transparent.
    // https://www.w3.org/TR/css-color-4/#named-colors
    private static let svgNamedColors: [String: String] = [
        "aliceblue": "#F0F8FF",
        "antiquewhite": "#FAEBD7",
        "aqua": "#00FFFF",
        "aquamarine": "#7FFFD4",
        "azure": "#F0FFFF",
        "beige": "#F5F5DC",
        "bisque": "#FFE4C4",
        "black": "#000000",
        "blanchedalmond": "#FFEBCD",
        "blue": "#0000FF",
        "blueviolet": "#8A2BE2",
        "brown": "#A52A2A",
        "burlywood": "#DEB887",
        "cadetblue": "#5F9EA0",
        "chartreuse": "#7FFF00",
        "chocolate": "#D2691E",
        "coral": "#FF7F50",
        "cornflowerblue": "#6495ED",
        "cornsilk": "#FFF8DC",
        "crimson": "#DC143C",
        "cyan": "#00FFFF",
        "darkblue": "#00008B",
        "darkcyan": "#008B8B",
        "darkgoldenrod": "#B8860B",
        "darkgray": "#A9A9A9",
        "darkgreen": "#006400",
        "darkgrey": "#A9A9A9",
        "darkkhaki": "#BDB76B",
        "darkmagenta": "#8B008B",
        "darkolivegreen": "#556B2F",
        "darkorange": "#FF8C00",
        "darkorchid": "#9932CC",
        "darkred": "#8B0000",
        "darksalmon": "#E9967A",
        "darkseagreen": "#8FBC8F",
        "darkslateblue": "#483D8B",
        "darkslategray": "#2F4F4F",
        "darkslategrey": "#2F4F4F",
        "darkturquoise": "#00CED1",
        "darkviolet": "#9400D3",
        "deeppink": "#FF1493",
        "deepskyblue": "#00BFFF",
        "dimgray": "#696969",
        "dimgrey": "#696969",
        "dodgerblue": "#1E90FF",
        "firebrick": "#B22222",
        "floralwhite": "#FFFAF0",
        "forestgreen": "#228B22",
        "fuchsia": "#FF00FF",
        "gainsboro": "#DCDCDC",
        "ghostwhite": "#F8F8FF",
        "gold": "#FFD700",
        "goldenrod": "#DAA520",
        "gray": "#808080",
        "green": "#008000",
        "greenyellow": "#ADFF2F",
        "grey": "#808080",
        "honeydew": "#F0FFF0",
        "hotpink": "#FF69B4",
        "indianred": "#CD5C5C",
        "indigo": "#4B0082",
        "ivory": "#FFFFF0",
        "khaki": "#F0E68C",
        "lavender": "#E6E6FA",
        "lavenderblush": "#FFF0F5",
        "lawngreen": "#7CFC00",
        "lemonchiffon": "#FFFACD",
        "lightblue": "#ADD8E6",
        "lightcoral": "#F08080",
        "lightcyan": "#E0FFFF",
        "lightgoldenrodyellow": "#FAFAD2",
        "lightgray": "#D3D3D3",
        "lightgreen": "#90EE90",
        "lightgrey": "#D3D3D3",
        "lightpink": "#FFB6C1",
        "lightsalmon": "#FFA07A",
        "lightseagreen": "#20B2AA",
        "lightskyblue": "#87CEFA",
        "lightslategray": "#778899",
        "lightslategrey": "#778899",
        "lightsteelblue": "#B0C4DE",
        "lightyellow": "#FFFFE0",
        "lime": "#00FF00",
        "limegreen": "#32CD32",
        "linen": "#FAF0E6",
        "magenta": "#FF00FF",
        "maroon": "#800000",
        "mediumaquamarine": "#66CDAA",
        "mediumblue": "#0000CD",
        "mediumorchid": "#BA55D3",
        "mediumpurple": "#9370DB",
        "mediumseagreen": "#3CB371",
        "mediumslateblue": "#7B68EE",
        "mediumspringgreen": "#00FA9A",
        "mediumturquoise": "#48D1CC",
        "mediumvioletred": "#C71585",
        "midnightblue": "#191970",
        "mintcream": "#F5FFFA",
        "mistyrose": "#FFE4E1",
        "moccasin": "#FFE4B5",
        "navajowhite": "#FFDEAD",
        "navy": "#000080",
        "oldlace": "#FDF5E6",
        "olive": "#808000",
        "olivedrab": "#6B8E23",
        "orange": "#FFA500",
        "orangered": "#FF4500",
        "orchid": "#DA70D6",
        "palegoldenrod": "#EEE8AA",
        "palegreen": "#98FB98",
        "paleturquoise": "#AFEEEE",
        "palevioletred": "#DB7093",
        "papayawhip": "#FFEFD5",
        "peachpuff": "#FFDAB9",
        "peru": "#CD853F",
        "pink": "#FFC0CB",
        "plum": "#DDA0DD",
        "powderblue": "#B0E0E6",
        "purple": "#800080",
        "rebeccapurple": "#663399",
        "red": "#FF0000",
        "rosybrown": "#BC8F8F",
        "royalblue": "#4169E1",
        "saddlebrown": "#8B4513",
        "salmon": "#FA8072",
        "sandybrown": "#F4A460",
        "seagreen": "#2E8B57",
        "seashell": "#FFF5EE",
        "sienna": "#A0522D",
        "silver": "#C0C0C0",
        "skyblue": "#87CEEB",
        "slateblue": "#6A5ACD",
        "slategray": "#708090",
        "slategrey": "#708090",
        "snow": "#FFFAFA",
        "springgreen": "#00FF7F",
        "steelblue": "#4682B4",
        "tan": "#D2B48C",
        "teal": "#008080",
        "thistle": "#D8BFD8",
        "tomato": "#FF6347",
        "turquoise": "#40E0D0",
        "violet": "#EE82EE",
        "wheat": "#F5DEB3",
        "white": "#FFFFFF",
        "whitesmoke": "#F5F5F5",
        "yellow": "#FFFF00",
        "yellowgreen": "#9ACD32",
        "transparent": "#00000000",
    ]
}
