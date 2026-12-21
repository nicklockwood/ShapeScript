//
//  StandardLibrary.swift
//  ShapeScript
//
//  Created by Nick Lockwood on 18/12/2018.
//  Copyright © 2018 Nick Lockwood. All rights reserved.
//

import Euclid
import Foundation

#if canImport(SVGPath)
import SVGPath
#endif

/// Standard library symbols. Useful for syntax highlighting
public let stdlibSymbols: Set<String> = {
    var keys = Set<String>()
    for (key, symbol) in Symbols.all {
        keys.insert(key)
        switch symbol.setter {
        case let .block(type, _):
            keys.formUnion(type.options.keys)
        case .function, .property, .constant, .option, .placeholder, .enumeration:
            break
        }
    }
    return keys
}()

extension Symbols {
    static func + (lhs: Symbols, rhs: Symbols) -> Symbols {
        lhs.merging(rhs) { $1 }
    }

    static let transform: Symbols = [
        "position": .property(.finite(.vector), { parameter, context in
            context.state.transform.translation = parameter.vectorValue
        }, { context in
            .vector(context.state.transform.translation)
        }),
        "orientation": .property(.finite(.rotation), { parameter, context in
            context.state.transform.rotation = parameter.rotationValue
        }, { context in
            .rotation(context.state.transform.rotation)
        }),
        "size": .property(.finite(.size), { parameter, context in
            context.state.transform.scale = parameter.vectorValue
        }, { context in
            .size(context.state.transform.scale)
        }),
    ]

    static let childTransform: Symbols = [
        "translate": .command(.finite(.vector)) { parameter, context in
            let vector = parameter.vectorValue
            context.state.childTransform.translate(by: vector)
        },
        "rotate": .command(.finite(.rotation)) { parameter, context in
            let rotation = parameter.rotationValue
            context.state.childTransform.rotate(by: rotation)
        },
        "scale": .command(.finite(.size)) { parameter, context in
            let scale = parameter.vectorValue
            context.state.childTransform.scale(by: scale)
        },
    ]

    static let colors: Symbols = [
        "rgb": .function(.finite(.list(.number)), .color) { value, _ in
            let values = value.doublesValue
            guard values.count >= 3 else {
                throw RuntimeErrorType.missingArgument(for: "", index: values.count, type: .number)
            }
            guard values.count <= 4 else {
                throw RuntimeErrorType.unexpectedArgument(for: "", max: 4)
            }
            return .color(Color(
                red: values[0],
                green: values[1],
                blue: values[2],
                alpha: values.count > 3 ? values[3] : 1
            ))
        },
        "hsb": .function(.finite(.list(.number)), .color) { value, _ in
            let values = value.doublesValue
            guard values.count >= 3 else {
                throw RuntimeErrorType.missingArgument(for: "", index: values.count, type: .number)
            }
            guard values.count <= 4 else {
                throw RuntimeErrorType.unexpectedArgument(for: "", max: 4)
            }
            return try ShapeScript.Value.color(Color(
                hue: values[0],
                saturation: values[1],
                brightness: values[2],
                alpha: values.count > 3 ? values[3] : 1
            )).validatingIntrinsicFiniteness()
        },
        "white": .constant(.color(.white)),
        "black": .constant(.color(.black)),
        "gray": .constant(.color(.gray)),
        "red": .constant(.color(.red)),
        "green": .constant(.color(.green)),
        "blue": .constant(.color(.blue)),
        "yellow": .constant(.color(.yellow)),
        "cyan": .constant(.color(.cyan)),
        "magenta": .constant(.color(.magenta)),
        "orange": .constant(.color(.orange)),
        "purple": .constant(.color(.purple)),
    ]

    static let textures: Symbols = [
        "checkerboard": .constant(.texture(.checkerboard)),
    ]

    static let color: Symbols = colors + [
        "color": .property(.color, { parameter, context in
            context.state.material.albedo = parameter.colorOrTextureValue
        }, { context in
            .color(context.state.material.color ?? .white)
        }),
    ]

    static let material: Symbols = color + textures + [
        "opacity": .property(.numberOrTexture, { parameter, context in
            switch parameter {
            case let .number(opacity):
                let opacity = opacity * context.state.opacity
                guard opacity.isFinite else { throw RuntimeErrorType.nonFiniteValue }
                context.state.material.opacity = .color(.init(white: opacity, alpha: opacity))
            case let .texture(texture):
                guard let texture else { fallthrough }
                let opacity = texture.intensity * context.state.opacity
                guard opacity.isFinite else { throw RuntimeErrorType.nonFiniteValue }
                context.state.material.opacity = .texture(texture.withIntensity(opacity))
            default:
                let opacity = context.state.opacity
                context.state.material.opacity = .color(.init(white: opacity, alpha: opacity))
            }
        }, { context in
            // When inherited opacity is zero, there is no local multiplier to recover.
            let inheritedOpacity = context.state.opacity == 0 ? 1 : context.state.opacity
            switch context.state.material.opacity ?? .color(.white) {
            case let .color(color):
                return try ShapeScript.Value.number(color.alpha / inheritedOpacity).finiteValue
            case let .texture(texture):
                let opacity = texture.intensity / inheritedOpacity
                return try ShapeScript.Value.texture(texture.withIntensity(opacity)).validatingIntrinsicFiniteness()
            }
        }),
        "texture": .property(.texture, { parameter, context in
            context.state.material.albedo = parameter.colorOrTextureValue
        }, { context in
            .texture(context.state.material.texture)
        }),
        "normals": .property(.texture, { parameter, context in
            context.state.material.normals = parameter.value as? Texture
        }, { context in
            .texture(context.state.material.normals)
        }),
        "metallicity": .property(.numberOrTexture, { parameter, context in
            context.state.material.metallicity = parameter.numberOrTextureValue
        }, { context in
            .numberOrTexture(context.state.material.metallicity ?? .color(.black))
        }),
        "roughness": .property(.numberOrTexture, { parameter, context in
            context.state.material.roughness = parameter.numberOrTextureValue
        }, { context in
            .numberOrTexture(context.state.material.roughness ?? .color(.black))
        }),
        "glow": .property(.colorOrTexture, { parameter, context in
            context.state.material.glow = parameter.colorOrTextureValue
        }, { context in
            .colorOrTexture(context.state.material.glow ?? .color(.black))
        }),
        "wrapmode": .property(Mesh.WrapMode.scriptType, { parameter, context in
            context.state.material.wrapMode = Mesh.WrapMode(scriptCase: parameter)
        }, { context in
            (context.state.material.wrapMode ?? .default).scriptCase
        }),
        "material": .property(.finite(.material), { parameter, context in
            context.state.material = parameter.value as? Material ?? .default
        }, { context in
            .material(context.state.material)
        }),
    ]

    static let polygons: Symbols = [
        "polygon": .block(.init(.polygon, [:], .point, .list(.polygon))) { context in
            let path = Path(context.state.children.compactMap {
                $0.value as? PathPoint
            }).transformed(by: context.state.transform)
            let polygons = path.closed().facePolygons(
                material: context.state.material,
                isCancelled: context.isCancelled
            )
            return .tuple(polygons.map { .polygon($0) })
        },
    ]

    static let meshes: Symbols = [
        // primitives
        "cone": .block(.shape) { context in
            .mesh(Geometry(type: .cone(segments: context.state.detail), in: context))
        },
        "cylinder": .block(.shape) { context in
            .mesh(Geometry(type: .cylinder(segments: context.state.detail), in: context))
        },
        "icosphere": .block(.shape) { context in
            let subdivisions = Int(log2(Double(Swift.max(4, context.state.detail))).rounded()) - 2
            return .mesh(Geometry(type: .icosphere(subdivisions: subdivisions), in: context))
        },
        "sphere": .block(.shape) { context in
            .mesh(Geometry(type: .sphere(segments: context.state.detail), in: context))
        },
        "cube": .block(.shape) { context in
            .mesh(Geometry(type: .cube, in: context))
        },
        // container
        "group": .block(.group) { context in
            .mesh(Geometry(type: .group, in: context))
        },
        // builders
        "extrude": .block(.init(_merge(.builder, miterLimit), [
            "along": .list(.path),
            "offset": .finite(.vector),
            "twist": .finite(.halfturns),
            "taper": .size,
            "alignment": Path.Alignment.scriptType,
            "axisAligned": .boolean,
        ], .path, .list(.mesh))) { context in
            let twist = try context.value(for: "twist")?.angleValue ?? .zero
            let size = context.value(for: "taper")?.value as? Vector ?? .one
            guard size.x.isFinite, size.x >= 0, size.y.isFinite, size.y >= 0 else {
                throw RuntimeErrorType.custom("Extrusion taper must use finite, nonnegative scale factors")
            }
            let taper = Vector(size.x, size.y, 1)
            let align = Path.Alignment(scriptCase: context.value(for: "alignment")) ??
                context.value(for: "axisAligned").map { $0.boolValue ? .axis : .tangent } ?? .default
            let along = context.value(for: "along")?.tupleValue as? [Path]
            let offset = context.value(for: "offset")?.vectorValue ?? .zero
            if along == nil {
                context.state.transform.translate(by: offset)
            }
            if along == nil, twist == .zero, taper == .one {
                // Fast path - can reuse meshes (good for text)
                return .mesh(Geometry(
                    type: .extrude(context.rawPaths, .default),
                    in: context
                ))
            }
            let paths = context.paths
            if taper != .one, !paths.allSatisfy(\.isPlanar) {
                throw RuntimeErrorType.custom("Extrusion taper requires planar profiles")
            }
            if let along {
                // shapes follow a common path
                // Sweeps require explicit profiles and cannot retain native CSG primitives.
                return .mesh(Geometry(type: .extrude(paths, .init(
                    along: along.map {
                        $0.offsetGuide(
                            by: offset,
                            miterLimit: context.state.miterLimit ?? .infinity,
                            isCancelled: context.isCancelled
                        ).withDetail(context.state.detail, forTwist: abs(twist))
                    },
                    twist: twist,
                    taper: taper == .one ? nil : taper,
                    align: align,
                    miterLimit: context.state.miterLimit
                )), in: context, children: []))
            }
            // Slow path, each calculated separately, no reuse
            return .tuple(paths.map {
                .mesh(Geometry(type: .extrude([$0], .init(
                    normal: $0.faceNormal,
                    twist: twist,
                    taper: taper == .one ? nil : taper,
                    detail: context.state.detail,
                    align: align
                )), in: context, children: []))
            })
        },
        "lathe": .block(.init(_merge(.builder, miterLimit), [
            "along": .list(.path),
            "offset": .finite(.vector),
            "sweep": .finite(.halfturns),
        ], .path, .list(.mesh))) { context in
            let along = (context.value(for: "along")?.tupleValue as? [Path]) ?? []
            let offset = context.value(for: "offset")?.vectorValue ?? .zero
            let angle = try context.value(for: "sweep")?.angleValue ?? .twoPi
            let sweep = Swift.min(.twoPi, Swift.max(-.twoPi, angle))
            guard along.isEmpty || sweep == .twoPi else {
                throw RuntimeErrorType.custom("A custom lathe sweep cannot be combined with 'along'")
            }
            let span = abs(sweep) / .twoPi
            let detail = context.state.detail
            let segments = span < 1 ? Int(ceil(span * Double(detail))) : detail
            if along.isEmpty {
                context.state.transform.translate(by: offset)
            }
            return .mesh(Geometry(
                type: .lathe(along.isEmpty ? context.rawPaths : context.paths, .init(
                    segments: segments,
                    sweep: sweep,
                    along: along.map {
                        $0.offsetGuide(
                            by: offset,
                            miterLimit: context.state.miterLimit ?? .infinity,
                            isCancelled: context.isCancelled
                        )
                    },
                    miterLimit: along.isEmpty ? .infinity : context.state.miterLimit ?? .infinity
                )),
                in: context,
                children: along.isEmpty ? nil : []
            ))
        },
        "loft": .block(.builder) { context in
            .mesh(Geometry(type: .loft(context.paths), in: context, children: []))
        },
        "fill": .block(.builder) { context in
            .mesh(Geometry(type: .fill(context.rawPaths), in: context))
        },
        "hull": .block(.hull) { context in
            let vertices = try context.state.children.flatMap { child -> [Vertex] in
                switch child {
                case let .point(point, _):
                    [Vertex(point)]
                case .path, .mesh:
                    []
                case .color, .texture, .material, .boolean, .number, .radians,
                     .halfturns, .vector, .size, .rotation, .string, .font, .text,
                     .polygon, .tuple, .range, .bounds, .object, .pretransformed, .list, .objectEntry, .enumCase:
                    throw RuntimeErrorType.unexpectedChild(ofType: "\(child.type)", in: "hull")
                }
            }
            let children = context.state.children.compactMap { child -> Geometry? in
                switch child {
                case let .mesh(geometry):
                    geometry
                case let .path(path):
                    Geometry(
                        type: .path(path),
                        name: nil,
                        transform: .identity,
                        material: context.state.material,
                        smoothing: context.state.smoothing,
                        children: [],
                        sourceLocation: context.sourceLocation,
                        cache: context.geometryCache
                    )
                case .color, .texture, .material, .boolean, .number, .radians,
                     .halfturns, .vector, .size, .rotation, .string, .font, .text,
                     .polygon, .point, .tuple, .range, .bounds, .object, .pretransformed, .list,
                     .objectEntry, .enumCase:
                    nil
                }
            }
            return .mesh(Geometry(type: .hull(vertices), in: context, children: children))
        },
        "minkowski": .block(.minkowski) { context in
            .mesh(Geometry(type: .minkowski, in: context))
        },
        // mesh
        "mesh": .block(.mesh) { context in
            let polygons = context.state.children.compactMap { $0.value as? Polygon }
            return .mesh(Geometry(type: .mesh(Mesh(polygons)), in: context))
        },
        // csg
        "union": .block(.group) { context in
            try context.booleanGeometry(.union)
        },
        "difference": .block(.group) { context in
            try context.booleanGeometry(.difference)
        },
        "intersection": .block(.group) { context in
            try context.booleanGeometry(.intersection)
        },
        "xor": .block(.group) { context in
            try context.booleanGeometry(.xor)
        },
        "stencil": .block(.group) { context in
            .mesh(Geometry(type: .stencil, in: context))
        },
        // lights
        "light": .block(.init(.node, [
            "position": .finite(.vector),
            "orientation": .finite(.rotation),
            "color": .color,
            "spread": .finite(.halfturns),
            "penumbra": .finite(.number),
            "shadow": .finite(.number),
        ], .void, .mesh)) { context in
            let position = context.value(for: "position")?.value as? Vector
            position.map { context.state.transform.translation = $0 }
            let orientation = context.value(for: "orientation")?.value as? Rotation
            orientation.map { context.state.transform.rotation = $0 }
            return try .mesh(Geometry(
                type: .light(Light(
                    position: position,
                    orientation: orientation,
                    color: context.value(for: "color")?.colorValue ?? Light.default.color,
                    spread: context.value(for: "spread")?.angleValue ?? Light.default.spread,
                    penumbra: context.value(for: "penumbra")?.doubleValue ?? Light.default.penumbra,
                    shadowOpacity: context.value(for: "shadow")?.doubleValue ?? Light.default.shadowOpacity
                )),
                in: context
            ))
        },
        // debug
        "debug": .block(.group) { context in
            for case let .mesh(geometry) in context.state.children {
                geometry.debug = true
            }
            if context.state.children.count == 1,
               case let .mesh(child) = context.state.children[0]
            {
                return .mesh(child)
            }
            return .tuple(context.state.children)
        },
        // focus
        "focus": .block(.group) { context in
            for case let .mesh(geometry) in context.state.children {
                geometry.isFocused = true
            }
            if context.state.children.count == 1,
               case let .mesh(child) = context.state.children[0]
            {
                return .mesh(child)
            }
            return .tuple(context.state.children)
        },
        // hide
        "hide": .block(.group) { context in
            for case let .mesh(geometry) in context.state.children {
                geometry.isHidden = true
            }
            if context.state.children.count == 1,
               case let .mesh(child) = context.state.children[0]
            {
                return .mesh(child)
            }
            return .tuple(context.state.children)
        },
    ]

    static let paths: Symbols = [
        "path": .block(.path) { context in
            let length = context.value(for: "length")?.doubleValue
            let size = context.value(for: "size")?.vectorValue
            if length != nil, size != nil {
                throw RuntimeErrorType.custom("Path cannot have both length and size")
            }
            size.map { context.state.transform.scale = $0 }
            var subpaths = [Path]()
            var points = [PathPoint]()
            var detailOverrides = [Int: Int]()
            let defaultDetail = context.state.detail / 4
            func endPath() {
                if !points.isEmpty {
                    if detailOverrides.isEmpty {
                        subpaths.append(.curve(points, detail: defaultDetail))
                    } else {
                        subpaths.append(.curve(points) { detailOverrides[$0] ?? defaultDetail })
                    }
                }
                points.removeAll()
                detailOverrides.removeAll()
            }
            // This operation constructs a new path, so materialize primitive outlines.
            let children = context.state.children.flatMap { child -> [ShapeScript.Value] in
                if case let .mesh(geometry) = child {
                    return geometry.paths(pretransformed: true).map(ShapeScript.Value.path)
                }
                return [child]
            }
            for i in children.indices {
                let child = children[i]
                switch child {
                case let .point(point, detail):
                    if point.isCurved, let detail, detail / 4 != defaultDetail {
                        detailOverrides[points.count] = detail / 4
                    }
                    points.append(point)
                case let .path(path):
                    if !path.isClosed, let start = path.points.first, let first = points.first {
                        if let previous = subpaths.last, !previous.isClosed,
                           previous.points.last?.position == first.position,
                           points.allSatisfy({ ($0.position - start.position).isZero })
                        {
                            // Let Euclid join the paths without a tiny connector at the seam.
                            points.removeAll()
                        } else {
                            points.append(start.curved(false))
                        }
                    }
                    endPath()
                    subpaths.append(path)
                    if !path.isClosed, children.indices.contains(i + 1), {
                        switch children[i + 1] {
                        case .point: true
                        case let .path(path): !path.isClosed
                        case .color, .texture, .material, .boolean, .number, .radians,
                             .halfturns, .vector, .size, .rotation, .string, .font, .text,
                             .polygon, .mesh, .tuple, .range, .bounds, .object, .pretransformed, .list,
                             .objectEntry, .enumCase:
                            false
                        }
                    }(), let point = path.points.last {
                        points.append(point.curved(false))
                    }
                case .tuple:
                    // Special case due to tuple type returning element type
                    throw RuntimeErrorType.unexpectedChild(ofType: "tuple", in: "path")
                case .color, .texture, .material, .boolean, .number, .radians,
                     .halfturns, .vector, .size, .rotation, .string, .font, .text,
                     .polygon, .mesh, .range, .bounds, .object, .pretransformed, .list, .objectEntry, .enumCase:
                    throw RuntimeErrorType.unexpectedChild(ofType: child.errorDescription, in: "path")
                }
            }
            endPath()
            var path = subpaths.count == 1 ? subpaths[0] : Path(subpaths: subpaths)
            if let rule = Path.WindingRule(scriptCase: context.value(for: "fillrule")) {
                path.windingRule = rule
            }
            return context.pathValue(length.map(path.withLength) ?? path)
        },
        "arc": .block(.init(_merge(.polygon, .name), [
            "angle": .finite(.halfturns),
        ], .void, .list(.point))) { context in
            let angle = try context.value(for: "angle")?.angleValue ?? .pi
            let span = Swift.max(0, Swift.min(1, abs(angle.radians) / (2 * .pi)))
            var segments = Int(ceil(span * Double(context.state.detail)))
            switch span {
            case 0 ..< 0.5:
                segments = Swift.max(1, segments)
            case 0.5 ..< 1:
                segments = Swift.max(2, segments)
            default:
                segments = Swift.max(3, segments)
            }
            return context.pathValue(Path.arc(
                angle: angle,
                segments: segments,
                color: context.state.material.color,
                isCancelled: context.isCancelled
            ))
        },
        "circle": .block(.pathShape) { context in
            .mesh(Geometry(type: .circle(segments: context.state.detail), in: context))
        },
        "square": .block(.pathShape) { context in
            .mesh(Geometry(type: .square, in: context))
        },
        "polygon": .block(.init(_merge(.polygon, .name), [
            "sides": .finite(.number),
        ], .optional(.point), .union([.path, .list(.polygon)]))) { context in
            let sides = context.value(for: "sides")?.intValue
            let points = context.state.children.compactMap { $0.value as? PathPoint }
            if !points.isEmpty {
                if sides != nil {
                    throw RuntimeErrorType.custom("Polygon cannot have both sides and points")
                }
                let path = Path(points)
                    .transformed(by: context.state.name.isEmpty ? context.state.transform : .identity)
                let polygons = path.closed().facePolygons(
                    material: context.state.material,
                    isCancelled: context.isCancelled
                )
                if !context.state.name.isEmpty {
                    return .mesh(Geometry(type: .mesh(Mesh(polygons)), in: context, children: []))
                }
                return .tuple(polygons.map { .polygon($0) })
            }
            return context.pathValue(Path.polygon(
                sides: sides ?? 5,
                color: context.state.material.color
            ))
        },
        "roundrect": .block(.init(.pathShape, [
            "radius": .finite(.number),
            "size": .finite(.size),
        ], .void, .path)) { context in
            let size = context.value(for: "size")?.value as? Vector ?? .one
            let scale = Swift.min(size.x, size.y)
            let radius = (context.value(for: "radius")?.doubleValue ?? 0.25) * scale
            return context.pathValue(Path.roundedRectangle(
                width: size.x,
                height: size.y,
                radius: radius,
                detail: context.state.detail / 4,
                color: context.state.material.color
            ))
        },
        "text": .block(.init(
            .pathShape,
            .textStyle.merging([
                "along": .path,
                "offset": .finite(.vector),
                "wrapwidth": .optional(.constrained(.number, .nonNegative(subject: "Wrap width"))),
                "direction": TextDirection.scriptType,
                "alignment": .tuple([
                    TextAlignment.Horizontal.scriptType,
                    .optional(TextAlignment.Vertical.scriptType),
                ]),
            ]) { $1 },
            .text, .list(.path)
        )) { context in
            let along = context.value(for: "along")?.value as? Path
            let width = context.value(for: "wrapwidth")?.optionalValue?.doubleValue
            return .mesh(Geometry(type: .text(TextPath(
                text: context.textValues,
                along: along,
                offset: context.value(for: "offset")?.vectorValue ?? .zero,
                wrapWidth: width == .infinity ? nil : width,
                alignment: TextAlignment(context.value(for: "alignment")),
                direction: TextDirection(scriptCase: context.value(for: "direction")) ?? .natural,
                detail: context.state.detail / 8,
                isCancelled: context.isCancelled
            )), in: context, children: []))
        },
        "svgpath": .block(.init(.pathShape, [:], .string, .path)) { context in
            let text = context.state.children.map(\.stringValue).joined(separator: "\n")
            let svgPath: SVGPath
            do {
                svgPath = try SVGPath(string: text)
            } catch let error as SVGError {
                throw RuntimeErrorType.custom(error.message)
            }
            return context.pathValue(Path(
                svgPath,
                detail: context.state.detail / 4,
                color: context.state.material.color
            ))
        },
        "inset": .function(
            .tuple([.list(.union([.path, .mesh])), .finite(.number)]),
            .union([.path, .mesh])
        ) { value, context in
            guard case let .tuple(values) = value else { preconditionFailure() }
            let inset = values[1].doubleValue
            func process(_ value: ShapeScript.Value) -> [ShapeScript.Value] {
                switch value {
                case let .pretransformed(value):
                    return process(value).map { $0.pretransformed() }
                case let .path(path):
                    return [.path(path.inset(
                        by: inset,
                        isCancelled: context.isCancelled
                    ).transformed(by: context.state.transform))]
                case let .mesh(geometry):
                    let geometry = geometry.insetByRewritingPrimitives(
                        by: inset,
                        sourceLocation: context.sourceLocation,
                        isCancelled: context.isCancelled
                    )
                    return [.mesh(geometry.transformed(by: context.state.transform))]
                case let .tuple(values), let .list(values):
                    return values.flatMap(process)
                default:
                    return []
                }
            }
            let results = process(values[0])
            return results.count == 1 ? results[0] : .tuple(results)
        },
    ]

    static let points: Symbols = [
        "point": .function(.finite(.point), .point) { parameter, context in
            context.pathPoint(parameter)
        },
    ]

    static let pathPoints: Symbols = _merge(points, [
        "curve": .command(.finite(.point)) { parameter, context in
            try context.addValue(context.pathPoint(parameter, curved: true))
        },
    ])

    static let functions: Symbols = [
        // Empty tuple
        "none": .constant(.void),
        // Preview
        "preview": .getter(.boolean) { context in
            .boolean(context.preview)
        },
        // Debug
        "print": .command(.list(.any)) { value, context in
            try context.debugLog(value.printArguments)
        },
        "assert": .command(.tuple([.boolean, .optional(.string)])) { value, _ in
            let values = value.tupleValue
            if values[0] as? Bool == false {
                throw RuntimeErrorType.assertionFailure(
                    values.count == 2 ? values[1] as? String ?? "" : ""
                )
            }
        },
        // Logic
        "true": .constant(.boolean(true)),
        "false": .constant(.boolean(false)),
        "not": .function(.boolean, .boolean) { value, _ in
            .boolean(!value.boolValue)
        },
        // Unbounded range
        "from": .function(.finite(.number), .range) { value, _ in
            .range(.init(from: value.doubleValue, to: nil))
        },
        // Randomness
        "rnd": .function(.void, .number) { _, context in
            .number(context.random.next())
        },
        "seed": .property(.finite(.number), { value, context in
            context.random = RandomSequence(seed: value.doubleValue)
        }, { context in
            .number(Double(context.random.seed))
        }),
        // Math
        "infinity": .constant(.number(.infinity)),
        "abs": .function(.numberOrAngle, .numberOrAngle) { value, _ in
            value.mapNumber(\.magnitude)
        },
        "sign": .function(.number, .number) { value, _ in
            switch value.doubleValue {
            case 0: .number(0)
            case ..<0: .number(-1)
            default: .number(1)
            }
        },
        "ceil": .function(.numberOrAngle, .numberOrAngle) { value, _ in
            value.mapNumber { $0.rounded(.up) }
        },
        "floor": .function(.numberOrAngle, .numberOrAngle) { value, _ in
            value.mapNumber { $0.rounded(.down) }
        },
        "round": .function(.numberOrAngle, .numberOrAngle) { value, _ in
            value.mapNumber { $0.rounded() }
        },
        "max": .function(.list(.number), .number) { value, _ in
            .number(value.doublesValue.max() ?? 0)
        },
        "min": .function(.list(.number), .number) { value, _ in
            .number(value.doublesValue.min() ?? 0)
        },
        "sum": .function(.list(.list(.number)), .list(.number)) { value, _ in
            let values = value.values.map(\.doublesValue)
            if values.count == 1 {
                return .number(values[0].reduce(0, +))
            }
            // Vector sum
            var columns = values.reduce(0) { Swift.max($0, $1.count) }
            var sums = [Double](repeating: 0, count: columns)
            for vector in values {
                for i in vector.indices {
                    sums[i] += vector[i]
                }
            }
            return sums.isEmpty ? 0 : .tuple(sums.map { .number($0) })
        },
        "sqrt": .function(.number, .number) { value, _ in
            .number(sqrt(value.doubleValue))
        },
        "pow": .function(.numberPair, .number) { value, _ in
            let values = value.doublesValue
            return .number(pow(values[0], values[1]))
        },
        // Trigonometry
        "cos": .function(.radians, .number) { value, _ in
            .number(cos(value.doubleValue))
        },
        "acos": .function(.number, .radians) { value, _ in
            .radians(acos(value.doubleValue))
        },
        "sin": .function(.radians, .number) { value, _ in
            .number(sin(value.doubleValue))
        },
        "asin": .function(.number, .radians) { value, _ in
            .radians(asin(value.doubleValue))
        },
        "tan": .function(.radians, .number) { value, _ in
            .number(tan(value.doubleValue))
        },
        "atan": .function(.number, .radians) { value, _ in
            .radians(atan(value.doubleValue))
        },
        "atan2": .function(.numberPair, .radians) { value, _ in
            let values = value.doublesValue
            return .radians(atan2(values[0], values[1]))
        },
        "pi": .constant(.radians(.pi)),
        // Linear algebra
        "dot": .function(.tuple([.list(.number), .list(.number)]), .number) { value, _ in
            let values = value.values.map(\.doublesValue)
            return .number(zip(values[0], values[1]).map { $0 * $1 }.reduce(0, +))
        },
        "cross": .function(.tuple([.vector, .vector]), .list(.number)) { value, _ in
            let values = value.tupleValue as! [Vector]
            return .tuple(values[0].cross(values[1]).components.map { .number($0) })
        },
        "rotation": .function(.finite(.rotation), .rotation) { value, _ in
            value
        },
        "length": .function(.list(.number), .number) { value, _ in
            let values = value.tupleValue as! [Double]
            return .number(sqrt(values.map { $0 * $0 }.reduce(0, +)))
        },
        "normalize": .function(.list(.number), .list(.number)) { value, _ in
            let values = value.tupleValue as! [Double]
            let length = sqrt(values.map { $0 * $0 }.reduce(0, +))
            return .tuple(values.map { .number(length > 0 ? $0 / length : 0) })
        },
        // Strings
        "split": .function(.tuple([.string, .string]), .list(.string)) { value, _ in
            let string = value.tupleValue[0] as! String
            let separator = value.tupleValue[1] as! String
            return .list(
                string
                    .components(separatedBy: separator)
                    .map { .string($0) }
            )
        },
        "join": .function(.tuple([.list(.any), .optional(.string)]), .string) { value, _ in
            guard case let .tuple(args) = value, let items = args.first else {
                throw RuntimeErrorType.custom("Invalid arguments to join function")
            }
            let separator = args.dropFirst().first?.stringValue ?? ""
            let strings = try items.values.map { try $0.displayValue.stringValue }
            return .string(strings.joined(separator: separator))
        },
        "trim": .function(.string, .string) { value, _ in
            .string(value.stringValue.trimmingCharacters(
                in: .whitespacesAndNewlines
            ))
        },
        // Fonts
        "fonts": .function(.void, .list(.string)) { _, context in
            .list(context.fontNames.map { .string($0) })
        },
        // Object
        "object": .block(.init([:], ["*": .any], .void, .any)) { context in
            var result = [String: ShapeScript.Value]()
            for name in context.options.keys {
                result[name] = context.value(for: name)
            }
            return .object(result)
        },
    ]

    static let name: Symbols = [
        "name": .property(.string, { parameter, context in
            context.state.name = parameter.stringValue
        }, { context in
            .string(context.state.name)
        }),
    ]

    static let background: Symbols = [
        "background": .getter(.colorOrTexture) { context in
            .colorOrTexture(context.background ?? .color(.clear))
        },
    ]

    static let font: Symbols = [
        "font": .property(.font, { parameter, context in
            context.state.font = parameter.stringValue
        }, { context in
            .font(context.state.font)
        }),
    ]

    static let inlineText: SymbolPair = .block(.init(.color, .inlineTextStyle, .text, .list(.text))) { context in
        .list(context.textValues.enumerated().map { index, text in
            var text = text
            text.continuesLine = index == 0 || text.continuesLine == true
            return .text(text)
        })
    }

    static let detail: Symbols = [
        "detail": .property(.finite(.number), { parameter, context in
            // TODO: throw error if min/max detail level exceeded
            context.state.detail = Swift.max(0, parameter.intValue)
        }, { context in
            .number(Double(context.state.detail))
        }),
    ]

    static let smoothing: Symbols = [
        "smoothing": .property(.optional(.finite(.halfturns)), { parameter, context in
            // TODO: find a better way to represent null/auto
            let angle = try parameter.optionalValue.map { try Swift.min(.pi, $0.angleValue) } ?? .zero
            context.state.smoothing = angle < .zero ? nil : angle
        }, { context in
            .halfturns(context.state.smoothing.map(\.halfturns) ?? -1)
        }),
    ]

    static let miterLimit: Symbols = [
        "miterLimit": .property(
            .optional(.constrained(.number, .nonNegative(subject: "Miter limit"))),
            { parameter, context in
                context.state.miterLimit = parameter.optionalValue.map { .ratio($0.doubleValue) }
            },
            { context in
                .optional(context.state.miterLimit.map { .number($0.ratio) })
            }
        ),
    ]

    static let root: Symbols = _merge(global, font, detail, smoothing, miterLimit, material, childTransform, [
        "camera": .block(.init(.node, [
            "position": .finite(.vector),
            "orientation": .finite(.rotation),
            "size": .finite(.size),
            "background": .colorOrTexture,
            "antialiased": .boolean,
            "projection": Camera.Projection.scriptType,
            "fov": .finite(.halfturns),
            "width": .finite(.number),
            "height": .finite(.number),
        ], .void, .mesh)) { context in
            func dimension(for name: String) throws -> Int? {
                guard let value = context.value(for: name)?.doubleValue else { return nil }
                guard let dimension = Int(exactly: value.rounded()) else {
                    throw RuntimeErrorType.custom("Camera \(name) is out of range")
                }
                return dimension
            }
            let projection = Camera.Projection(scriptCase: context.value(for: "projection"))
            let fov = try context.value(for: "fov")?.angleValue
            if projection == .perspective, let fov, fov <= .zero || fov >= .pi {
                throw RuntimeErrorType.custom("Perspective camera fov must be greater than 0 and less than 1")
            }
            let position = context.value(for: "position")?.value as? Vector
            position.map { context.state.transform.translation = $0 }
            let orientation = context.value(for: "orientation")?.value as? Rotation
            orientation.map { context.state.transform.rotation = $0 }
            let scale = context.value(for: "size")?.value as? Vector
            scale.map { context.state.transform.scale = $0 }
            return try .mesh(Geometry(
                type: .camera(Camera(
                    position: position,
                    orientation: orientation,
                    scale: scale,
                    background: context.value(for: "background")?.colorOrTextureValue,
                    antialiased: context.value(for: "antialiased")?.boolValue ?? Camera.default.antialiased,
                    projection: projection,
                    fov: fov,
                    width: dimension(for: "width"),
                    height: dimension(for: "height")
                )),
                in: context
            ))
        },
        "background": .property(.colorOrTexture, { parameter, context in
            context.background = MaterialProperty(parameter.value)
        }, { context in
            .colorOrTexture(context.background ?? .color(.clear))
        }),
    ])

    private static let enumerations: Symbols = Dictionary(uniqueKeysWithValues: [
        TextAlignment.Horizontal.scriptEnum,
        TextAlignment.Vertical.scriptEnum,
        TextDirection.scriptEnum,
        TextDecoration.scriptEnum,
        Mesh.WrapMode.scriptEnum,
        Path.WindingRule.scriptEnum,
        Path.Alignment.scriptEnum,
        Camera.Projection.scriptEnum,
    ].map { ($0.identity.name, SymbolPair(getter: .enumeration($0))) })

    static let global: Symbols = _merge(functions, colors, textures, meshes, paths, points, enumerations)
    static let node: Symbols = _merge(transform, name, background)
    static let shape: Symbols = _merge(node, detail, smoothing, material)
    static let group: Symbols = _merge(shape, miterLimit, childTransform, font)
    static let user: Symbols = _merge(shape, miterLimit, font)
    static let builder: Symbols = _merge(shape, childTransform, font)
    static let hull: Symbols = _merge(group, points)
    static let polygon: Symbols = _merge(transform, childTransform, points, color)
    static let mesh: Symbols = _merge(node, smoothing, miterLimit, color, childTransform, polygons)
    static let pathShape: Symbols = _merge(node, detail, color)
    static let path: Symbols = _merge(pathShape, childTransform, font, pathPoints)
    static let definition: Symbols = _merge(root, pathPoints)
    static let all: Symbols = _merge(definition, shape, path)
}

extension EvaluationContext {
    func pathValue(_ path: Path) -> Value {
        if !state.name.isEmpty {
            return .mesh(Geometry(type: .path(path), in: self, children: []))
        }
        return .path(path.transformed(by: state.transform))
    }

    var paths: [Path] {
        state.children.flatMap { value -> [Path] in
            switch value {
            case let .path(path):
                [path]
            case let .mesh(geometry):
                geometry.paths(pretransformed: true)
            case .color, .texture, .material, .boolean, .number, .radians,
                 .halfturns, .vector, .size, .rotation, .string, .font, .text,
                 .polygon, .point, .tuple, .range, .bounds, .object, .pretransformed, .list,
                 .objectEntry, .enumCase:
                []
            }
        }
    }

    var rawPaths: [Path] {
        state.children.compactMap { $0.value as? Path }
    }
}

private extension EvaluationContext {
    func pathPoint(_ value: Value, curved: Bool = false) -> Value {
        if case let .pretransformed(value) = value {
            return pathPoint(value, curved: curved).pretransformed()
        }
        guard case .point(var point, let detail) = value else {
            preconditionFailure("Expected a point")
        }
        point.color = point.color ?? state.material.color
        if curved { point.isCurved = true }
        return .point(point, detail: detail)
    }

    var textValues: [TextValue] {
        state.children.compactMap { value in
            if case let .text(text) = value.unpretransformed() { return text }
            return nil
        }
    }

    func booleanGeometry(_ type: GeometryType) throws -> Value {
        let geometry = Geometry(type: type, in: self)
        let operands = geometry.visibleChildren
        // Closed XY operands can be built later, as usual. Validate other path
        // operands with the same operation that computes their outline.
        if !operands.allSatisfy(\.hasClosedXYPaths), operands.allSatisfy(\.isPath),
           geometry.path(isCancelled: isCancelled) == nil
        {
            let invalidOperand = geometry.invalidPathOperand(isCancelled: isCancelled)
            if isCancelled() { throw EvaluationCancelled() }
            let location = invalidOperand?.geometry.sourceLocation
            if invalidOperand?.isOpen == true {
                throw runtimeError(.custom(
                    "2D '\(type.logDescription)' requires closed paths",
                    hint: "Make the first and last points of each outline meet."
                ), at: location)
            }
            throw runtimeError(.custom(
                "2D '\(type.logDescription)' requires paths to be on the same plane",
                hint: "Put the paths on the same plane, or use 'group' to keep them separate."
            ), at: location)
        }
        return .mesh(geometry)
    }
}

extension Geometry {
    convenience init(
        type: GeometryType,
        in context: EvaluationContext,
        children: [Geometry]? = nil
    ) {
        self.init(
            type: type,
            name: context.state.name,
            transform: context.state.transform,
            material: context.state.material,
            smoothing: context.state.smoothing,
            children: children ?? context.state.children.compactMap { $0.value as? Geometry },
            sourceLocation: context.sourceLocation,
            cache: context.geometryCache
        )
    }
}

private extension Options {
    static let textStyle: Options = [
        "font": .font,
        "linespacing": .finite(.number),
        "letterspacing": .finite(.number),
        "wordspacing": .finite(.number),
        "language": .optional(.string),
        "decoration": .list(TextDecoration.scriptType),
    ]

    static let inlineTextStyle = textStyle.merging([
        "size": .finite(.size),
        "offset": .finite(.vector),
    ]) { $1 }
}

private func _merge(_ symbols: Symbols...) -> Symbols {
    var result = Symbols()
    for symbols in symbols {
        result.merge(symbols) { $1 }
    }
    return result
}
