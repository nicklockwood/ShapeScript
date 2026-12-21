//
//  Members.swift
//  ShapeScript Lib
//
//  Created by Nick Lockwood on 30/10/2023.
//  Copyright © 2023 Nick Lockwood. All rights reserved.
//

import Euclid

private struct MemberProperty: Sendable {
    let type: ValueType
    let isAvailable: @Sendable (Value) -> Bool
    let get: @Sendable (Value, @escaping CancellationHandler) -> Value?

    init(
        _ type: ValueType,
        isAvailable: @escaping @Sendable (Value) -> Bool = { _ in true },
        get: @escaping @Sendable (Value, @escaping CancellationHandler) -> Value?
    ) {
        self.type = type
        self.isAvailable = isAvailable
        self.get = get
    }
}

private typealias MemberProperties = [String: MemberProperty]

private extension MemberProperties {
    static func + (lhs: MemberProperties, rhs: MemberProperties) -> MemberProperties {
        lhs.merging(rhs) { $1 }
    }

    static let all = _merge(
        vector, size, rotation, color, texture, material, range, mesh,
        path, polygon, point, bounds, string, font, text
    )

    static let vector: MemberProperties = [
        "x": .init(.number) { value, _ in
            guard case let .vector(vector) = value else { return nil }
            return .number(vector.x)
        },
        "y": .init(.number) { value, _ in
            guard case let .vector(vector) = value else { return nil }
            return .number(vector.y)
        },
        "z": .init(.number) { value, _ in
            guard case let .vector(vector) = value else { return nil }
            return .number(vector.z)
        },
    ]

    static let size: MemberProperties = [
        "width": .init(.number) { value, _ in
            guard case let .size(size) = value else { return nil }
            return .number(size.x)
        },
        "height": .init(.number) { value, _ in
            guard case let .size(size) = value else { return nil }
            return .number(size.y)
        },
        "depth": .init(.number) { value, _ in
            guard case let .size(size) = value else { return nil }
            return .number(size.z)
        },
    ]

    static let rotation: MemberProperties = [
        "roll": .init(.halfturns) { value, _ in
            guard case let .rotation(rotation) = value else { return nil }
            return .halfturns(rotation.roll.halfturns)
        },
        "yaw": .init(.halfturns) { value, _ in
            guard case let .rotation(rotation) = value else { return nil }
            return .halfturns(rotation.yaw.halfturns)
        },
        "pitch": .init(.halfturns) { value, _ in
            guard case let .rotation(rotation) = value else { return nil }
            return .halfturns(rotation.pitch.halfturns)
        },
        "axis": .init(.vector) { value, _ in
            guard case let .rotation(rotation) = value else { return nil }
            return .vector(rotation.axis)
        },
        "angle": .init(.halfturns) { value, _ in
            guard case let .rotation(rotation) = value else { return nil }
            return .halfturns(rotation.angle.halfturns)
        },
    ]

    static let color: MemberProperties = [
        "red": .init(.number) { value, _ in
            guard case let .color(color) = value else { return nil }
            return .number(color.red)
        },
        "green": .init(.number) { value, _ in
            guard case let .color(color) = value else { return nil }
            return .number(color.green)
        },
        "blue": .init(.number) { value, _ in
            guard case let .color(color) = value else { return nil }
            return .number(color.blue)
        },
        "hue": .init(.number) { value, _ in
            guard case let .color(color) = value else { return nil }
            return .number(color.hue)
        },
        "saturation": .init(.number) { value, _ in
            guard case let .color(color) = value else { return nil }
            return .number(color.saturation)
        },
        "brightness": .init(.number) { value, _ in
            guard case let .color(color) = value else { return nil }
            return .number(color.brightness)
        },
        "alpha": .init(.number) { value, _ in
            guard case let .color(color) = value else { return nil }
            return .number(color.alpha)
        },
    ]

    static let texture: MemberProperties = [
        "intensity": .init(.number) { value, _ in
            guard case let .texture(texture) = value else { return nil }
            return .number(texture?.intensity ?? 0)
        },
    ]

    static let material: MemberProperties = [
        "opacity": .init(.number) { value, _ in
            guard case let .material(material) = value else { return nil }
            return material.opacity.map { .numberOrTexture($0) } ?? .number(1)
        },
        "color": .init(.color) { value, _ in
            guard case let .material(material) = value else { return nil }
            return .color(material.color ?? .white)
        },
        "texture": .init(.texture) { value, _ in
            guard case let .material(material) = value else { return nil }
            return .texture(material.texture)
        },
        "normals": .init(.texture) { value, _ in
            guard case let .material(material) = value else { return nil }
            return .texture(material.normals)
        },
        "metallicity": .init(.numberOrTexture) { value, _ in
            guard case let .material(material) = value else { return nil }
            return material.metallicity.map { .numberOrTexture($0) } ?? .number(0)
        },
        "roughness": .init(.numberOrTexture) { value, _ in
            guard case let .material(material) = value else { return nil }
            return material.roughness.flatMap { .numberOrTexture($0) } ?? .number(0)
        },
        "glow": .init(.colorOrTexture) { value, _ in
            guard case let .material(material) = value else { return nil }
            return material.glow.flatMap { .colorOrTexture($0) } ?? .color(.black)
        },
        "wrapmode": .init(Mesh.WrapMode.scriptType) { value, _ in
            guard case let .material(material) = value else { return nil }
            return (material.wrapMode ?? .default).scriptCase
        },
    ]

    static let range: MemberProperties = [
        "count": .init(.number) { value, _ in
            guard case let .range(range) = value, let count = range.count else { return nil }
            return .number(Double(count))
        },
        "start": .init(.number) { value, _ in
            guard case let .range(range) = value else { return nil }
            return .number(range.start)
        },
        "end": .init(.number) { value, _ in
            guard case let .range(range) = value else { return nil }
            return range.end.map(ShapeScript.Value.number)
        },
        "step": .init(.number) { value, _ in
            guard case let .range(range) = value else { return nil }
            return range.step.map(ShapeScript.Value.number)
        },
    ]

    static let fontMetrics: MemberProperties = [
        "ascent": .metric { $0.ascent },
        "descent": .metric { $0.descent },
        "leading": .metric { $0.leading },
        "lineheight": .metric { $0.lineheight },
    ]

    static let textMetrics: MemberProperties = _merge(fontMetrics, ["advance": .metric { $0.advance }])

    static let mesh: MemberProperties = _merge(textMetrics, [
        "name": .init(.string) { value, _ in
            guard case let .mesh(geometry) = value else { return nil }
            return .string(geometry.name ?? "")
        },
        "bounds": .init(.bounds) { value, isCancelled in
            guard case let .mesh(geometry) = value else { return nil }
            return .bounds(geometry.exactBounds(with: geometry.transform, isCancelled))
        },
        "polygons": .init(.list(.polygon), isAvailable: {
            guard case let .mesh(geometry) = $0 else { return false }
            return geometry.hasMesh
        }) { value, isCancelled in
            guard case let .mesh(geometry) = value, geometry.hasMesh else { return nil }
            return .list(geometry.polygons(isCancelled).map { .polygon($0) })
        },
        "triangles": .init(.list(.polygon), isAvailable: {
            guard case let .mesh(geometry) = $0 else { return false }
            return geometry.hasMesh
        }) { value, isCancelled in
            guard case let .mesh(geometry) = value, geometry.hasMesh else { return nil }
            return .list(geometry.triangles(isCancelled).map { .polygon($0) })
        },
        "material": .init(.material, isAvailable: {
            guard case let .mesh(geometry) = $0 else { return false }
            return geometry.hasMesh
        }) { value, _ in
            guard case let .mesh(geometry) = value, geometry.hasMesh else { return nil }
            return .material(geometry.material)
        },
        "volume": .init(.number, isAvailable: {
            guard case let .mesh(geometry) = $0 else { return false }
            return geometry.hasMesh
        }) { value, isCancelled in
            guard case let .mesh(geometry) = value, geometry.hasMesh else { return nil }
            return .number(geometry.volume(isCancelled))
        },
    ])

    static let path: MemberProperties = [
        "fillrule": .init(Path.WindingRule.scriptType) { value, _ in
            guard case let .path(path) = value else { return nil }
            return path.windingRule.scriptCase
        },
        "bounds": .init(.bounds) { value, _ in
            guard case let .path(path) = value else { return nil }
            return .bounds(path.bounds)
        },
        "length": .init(.number) { value, _ in
            guard case let .path(path) = value else { return nil }
            return .number(path.length)
        },
        "points": .init(.list(.point)) { value, _ in
            guard case let .path(path) = value else { return nil }
            return .list(path.points.map { .point($0) })
        },
        "color": .init(.optional(.color)) { value, _ in
            guard case let .path(path) = value else { return nil }
            return .optional(path.uniformVertexColor.map { .color($0) })
        },
    ]

    static let polygon: MemberProperties = [
        "bounds": .init(.bounds) { value, _ in
            guard case let .polygon(polygon) = value else { return nil }
            return .bounds(polygon.bounds)
        },
        "center": .init(.vector) { value, _ in
            guard case let .polygon(polygon) = value else { return nil }
            return .vector(polygon.centroid)
        },
        "points": .init(.list(.point)) { value, _ in
            guard case let .polygon(polygon) = value else { return nil }
            return .list(polygon.vertices.map { .point(PathPoint($0)) })
        },
        "triangles": .init(.list(.polygon)) { value, isCancelled in
            guard case let .polygon(polygon) = value else { return nil }
            return .list(polygon.triangulate(isCancelled: isCancelled).map { .polygon($0) })
        },
        "material": .init(.material) { value, _ in
            guard case let .polygon(polygon) = value else { return nil }
            return .material(polygon.material as? Material ?? .default)
        },
    ]

    static let point: MemberProperties = [
        "x": .init(.number) { value, _ in
            guard case let .point(point, _) = value else { return nil }
            return .number(point.position.x)
        },
        "y": .init(.number) { value, _ in
            guard case let .point(point, _) = value else { return nil }
            return .number(point.position.y)
        },
        "z": .init(.number) { value, _ in
            guard case let .point(point, _) = value else { return nil }
            return .number(point.position.z)
        },
        "position": .init(.vector) { value, _ in
            guard case let .point(point, _) = value else { return nil }
            return .vector(point.position)
        },
        "orientation": .init(.optional(.rotation)) { value, _ in
            guard case let .point(point, _) = value else { return nil }
            return .optional(point.orientation.map { .rotation($0) })
        },
        "color": .init(.optional(.color)) { value, _ in
            guard case let .point(point, _) = value else { return nil }
            return .optional(point.color.map { .color($0) })
        },
        "isCurved": .init(.boolean) { value, _ in
            guard case let .point(point, _) = value else { return nil }
            return .boolean(point.isCurved)
        },
        "detail": .init(.optional(.number)) { value, _ in
            guard case let .point(_, detail) = value else { return nil }
            return .optional(detail.map { .number(Double($0)) })
        },
    ]

    static let bounds: MemberProperties = [
        "min": .init(.vector) { value, _ in
            guard case let .bounds(bounds) = value else { return nil }
            return .vector(bounds.min)
        },
        "max": .init(.vector) { value, _ in
            guard case let .bounds(bounds) = value else { return nil }
            return .vector(bounds.max)
        },
        "size": .init(.size) { value, _ in
            guard case let .bounds(bounds) = value else { return nil }
            return .size(bounds.size)
        },
        "center": .init(.vector) { value, _ in
            guard case let .bounds(bounds) = value else { return nil }
            return .vector(bounds.center)
        },
        "width": .init(.number) { value, _ in
            guard case let .bounds(bounds) = value else { return nil }
            return .number(bounds.size.x)
        },
        "height": .init(.number) { value, _ in
            guard case let .bounds(bounds) = value else { return nil }
            return .number(bounds.size.y)
        },
        "depth": .init(.number) { value, _ in
            guard case let .bounds(bounds) = value else { return nil }
            return .number(bounds.size.z)
        },
    ]

    static let string: MemberProperties = [
        "lines": .init(.list(.string)) { value, _ in
            guard case let .string(string) = value else { return nil }
            return .list(string.split { $0.isNewline }.map { .string("\($0)") })
        },
        "words": .init(.list(.string)) { value, _ in
            guard case let .string(string) = value else { return nil }
            return .list(string.split(omittingEmptySubsequences: true) {
                $0.isWhitespace || $0.isNewline
            }.map { .string("\($0)") })
        },
        "characters": .init(.list(.string)) { value, _ in
            guard case let .string(string) = value else { return nil }
            return .list(string.map { .string("\($0)") })
        },
    ]

    static let font: MemberProperties = _merge(fontMetrics, [
        "name": .init(.string) { value, _ in
            guard case let .font(font) = value else { return nil }
            return .string(font)
        },
    ])

    static let text: MemberProperties = _merge(textMetrics, [
        "string": .init(.string) { value, _ in
            guard case let .text(text) = value else { return nil }
            return .string(text.string)
        },
        "font": .init(.optional(.font)) { value, _ in
            guard case let .text(text) = value else { return nil }
            return .optional(text.font.map { .font($0) })
        },
        "color": .init(.optional(.color)) { value, _ in
            guard case let .text(text) = value else { return nil }
            return .optional(text.color.map { .color($0) })
        },
        "linespacing": .init(.optional(.number)) { value, _ in
            guard case let .text(text) = value else { return nil }
            return .optional(text.linespacing.map { .number($0) })
        },
        "letterspacing": .init(.optional(.number)) { value, _ in
            guard case let .text(text) = value else { return nil }
            return .optional(text.letterspacing.map { .number($0) })
        },
        "wordspacing": .init(.optional(.number)) { value, _ in
            guard case let .text(text) = value else { return nil }
            return .optional(text.wordspacing.map { .number($0) })
        },
        "language": .init(.optional(.string)) { value, _ in
            guard case let .text(text) = value else { return nil }
            return .optional(text.language.map { .string($0) })
        },
        "decoration": .init(.list(TextDecoration.scriptType)) { value, _ in
            guard case let .text(text) = value else { return nil }
            return .list(text.decorations?.map(\.scriptCase) ?? [])
        },
    ])
}

private extension MemberProperty {
    static func metric(_ get: @escaping @Sendable (TextMetrics) -> Double) -> Self {
        .init(.number, isAvailable: { value in
            if case let .mesh(geometry) = value {
                if case .text = geometry.type { return true }
                return false
            }
            return true
        }) { value, isCancelled in
            let metrics: TextMetrics
            switch value {
            case let .mesh(geometry):
                guard case let .text(label) = geometry.type else { return nil }
                metrics = TextMetrics(
                    label.text, direction: label.direction ?? .natural, width: label.wrapWidth,
                    along: label.along, scale: geometry.transform.scale, isCancelled: isCancelled
                )
            case let .text(run):
                metrics = TextMetrics([run], isCancelled: isCancelled)
            case let .font(font):
                metrics = TextMetrics([TextValue(string: " ", font: font)], isCancelled: isCancelled)
            default:
                return nil
            }
            return .number(get(metrics))
        }
    }
}

private struct TupleMemberProperty: Sendable {
    let fallbackType: ValueType?
    let type: @Sendable ([ValueType]) -> ValueType?
    let isAvailable: @Sendable ([Value]) -> Bool
    let get: @Sendable (Value, [Value], @escaping CancellationHandler) -> Value?

    init(
        fallbackType: ValueType? = nil,
        type: @escaping @Sendable ([ValueType]) -> ValueType?,
        isAvailable: @escaping @Sendable ([Value]) -> Bool = { _ in true },
        get: @escaping @Sendable (Value, [Value], @escaping CancellationHandler) -> Value?
    ) {
        self.fallbackType = fallbackType
        self.type = type
        self.isAvailable = isAvailable
        self.get = get
    }

    init(
        _ type: ValueType,
        isAvailable: @escaping @Sendable ([Value]) -> Bool = { _ in true },
        get: @escaping @Sendable (Value, [Value], @escaping CancellationHandler) -> Value?
    ) {
        self.init(
            fallbackType: type,
            type: { _ in type },
            isAvailable: isAvailable,
            get: get
        )
    }
}

private typealias TupleMemberProperties = [String: TupleMemberProperty]

private extension TupleMemberProperties {
    static let all = _merge(
        structural, vector, size, rotation, string, color, bounds, aggregate, mesh
    )

    static let structural: TupleMemberProperties = [
        "last": .init(fallbackType: .any, type: { $0.last }, isAvailable: { !$0.isEmpty }) { _, values, _ in
            values.last
        },
        "count": .init(.number) { _, values, isCancelled in
            if values.count == 1 {
                let value = values[0].unwrapped(recursive: true)
                switch value {
                case .range, .list:
                    return value["count", isCancelled]
                default:
                    break
                }
            }
            return .number(Double(values.unwrapped(recursive: true).count))
        },
        "allButFirst": .init(fallbackType: .list(.any), type: { types in
            .list(.union(Set(types.dropFirst())).simplified())
        }) { _, values, _ in
            .list(Swift.Array(values.unwrapped(recursive: true).dropFirst()))
        },
        "allButLast": .init(fallbackType: .list(.any), type: { types in
            .list(.union(Set(types.dropLast())).simplified())
        }) { _, values, _ in
            .list(Swift.Array(values.unwrapped(recursive: true).dropLast()))
        },
    ]

    static let vector = forwarding(.vector, properties: .vector)
    static let size = forwarding(.size, properties: .size)
    static let rotation = forwarding(.rotation, properties: .rotation)
    static let string = forwarding(.string, properties: .string)
    static let color = forwarding(.color, properties: .color)
    static let bounds = forwarding(.bounds, properties: .bounds)

    static let aggregate: TupleMemberProperties = [
        "bounds": .init(.bounds, isAvailable: {
            $0.isEmpty || $0.flattened(recursive: true).contains {
                $0.value is Bounded || $0.value is Geometry
            }
        }) { _, values, isCancelled in
            .bounds(Bounds(values.flattened(recursive: true).compactMap {
                switch $0.value {
                case let bounded as Bounded:
                    bounded.bounds
                case let geometry as Geometry:
                    geometry.exactBounds(with: geometry.transform, isCancelled)
                default:
                    nil
                }
            }))
        },
    ]

    static let mesh: TupleMemberProperties = [
        "polygons": .init(.list(.polygon), isAvailable: {
            $0.isEmpty || $0.flattened(recursive: true).contains { value in
                value.type == .mesh || value.type == .polygon
            }
        }) { _, values, isCancelled in
            .list(values.flattened(recursive: true).flatMap { value in
                switch value {
                case let .mesh(geometry) where geometry.hasMesh:
                    let polygons = geometry.polygons(isCancelled)
                        .transformed(by: geometry.transform)
                    return polygons.map { ShapeScript.Value.polygon($0) }
                case let .polygon(polygon):
                    return [.polygon(polygon)]
                default:
                    return []
                }
            })
        },
        "triangles": .init(.list(.polygon), isAvailable: {
            $0.isEmpty || $0.flattened(recursive: true).contains { value in
                value.type == .mesh || value.type == .polygon
            }
        }) { _, values, isCancelled in
            .list(values.flattened(recursive: true).flatMap { value in
                switch value {
                case let .mesh(geometry) where geometry.hasMesh:
                    let triangles = geometry.triangles(isCancelled)
                        .transformed(by: geometry.transform)
                    return triangles.map { ShapeScript.Value.polygon($0) }
                case let .polygon(polygon):
                    return polygon.triangulate(isCancelled: isCancelled).map {
                        ShapeScript.Value.polygon($0)
                    }
                default:
                    return []
                }
            })
        },
        "volume": .init(.number, isAvailable: {
            $0.isEmpty || $0.flattened(recursive: true).contains { $0.type == .mesh }
        }) { _, values, isCancelled in
            .number(values.flattened(recursive: true).reduce(0) {
                switch $1 {
                case let .mesh(geometry) where geometry.hasMesh:
                    $0 + geometry.volume(isCancelled)
                default:
                    $0
                }
            })
        },
    ]

    private static func forwarding(
        _ valueType: ValueType,
        properties: MemberProperties
    ) -> TupleMemberProperties {
        Dictionary(uniqueKeysWithValues: properties.map { name, property in
            (
                name,
                TupleMemberProperty(
                    property.type,
                    isAvailable: { ShapeScript.Value.tuple($0).as(valueType) != nil },
                    get: { _, values, isCancelled in
                        ShapeScript.Value.tuple(values).as(valueType)?[name, isCancelled]
                    }
                )
            )
        })
    }

    var fallbackTypes: [String: ValueType] {
        .init(
            compactMap { name, property in
                property.fallbackType.map { (name, $0) }
            },
            uniquingKeysWith: { lhs, _ in lhs }
        )
    }
}

private struct MemberwiseConstructor: Sendable {
    var isSelected: @Sendable ([String: Value]) -> Bool = { _ in true }
    let make: @Sendable ([String: Value]) throws -> Value?
}

private extension MemberwiseConstructor {
    static let vector = MemberwiseConstructor { values in
        .vector(.init(
            values["x"]?.doubleValue ?? 0,
            values["y"]?.doubleValue ?? 0,
            values["z"]?.doubleValue ?? 0
        ))
    }

    static let size = MemberwiseConstructor { values in
        .size(.init(
            values["width"]?.doubleValue ?? 1,
            values["height"]?.doubleValue ?? 1,
            values["depth"]?.doubleValue ?? 1
        ))
    }

    static let mesh = MemberwiseConstructor { values in
        let polygons = values["polygons"]?.tupleValue as? [Polygon] ?? []
        let material = values["material"]?.value as? Material
        let mesh = material.map { Mesh(polygons).withMaterial($0) } ?? Mesh(polygons)
        return .mesh(Geometry(
            type: .mesh(mesh),
            name: values["name"]?.stringValue,
            transform: .identity,
            material: material ?? .default,
            smoothing: nil,
            children: [],
            sourceLocation: nil
        ))
    }

    static let polygon = MemberwiseConstructor { values in
        let points = values["points"]?.tupleValue as? [PathPoint] ?? []
        let material = values["material"]?.value as? Material
        return Polygon(points.map(Vertex.init), material: material).map(Value.polygon)
    }

    static let path = MemberwiseConstructor { values in
        let points = values["points"]?.tupleValue as? [PathPoint] ?? []
        let rule = Path.WindingRule(scriptCase: values["fillrule"]) ?? .default
        let path = Path(points, windingRule: rule)
        return .path(values["color"]?.optionalValue.map { path.withColor($0.colorValue) } ?? path)
    }

    static let point = MemberwiseConstructor { values in
        var position = values["position"]?.vectorValue ?? .zero
        position.x = values["x"]?.doubleValue ?? position.x
        position.y = values["y"]?.doubleValue ?? position.y
        position.z = values["z"]?.doubleValue ?? position.z
        let color = values["color"]?.optionalValue?.colorValue
        let point = values["isCurved"]?.boolValue == true
            ? PathPoint.curve(position, color: color)
            : PathPoint.point(position, color: color)
        let detail = values["detail"]?.optionalValue.map { max(0, $0.intValue) }
        return .point(point, detail: detail)
    }

    static let material = MemberwiseConstructor { values in
        .material(.init(
            opacity: values["opacity"]?.numberOrTextureValue,
            albedo: (values["color"] ?? values["texture"])?.colorOrTextureValue,
            normals: values["normals"]?.value as? Texture,
            metallicity: values["metallicity"]?.numberOrTextureValue,
            roughness: values["roughness"]?.numberOrTextureValue,
            glow: values["glow"]?.colorOrTextureValue,
            wrapMode: Mesh.WrapMode(scriptCase: values["wrapmode"])
        ))
    }

    static let colorHSB = MemberwiseConstructor(isSelected: {
        $0["hue"] ?? $0["saturation"] ?? $0["brightness"] != nil
    }) { values in
        guard values["red"] ?? values["green"] ?? values["blue"] == nil else {
            throw RuntimeErrorType.custom(
                "Color initializer cannot mix red/green/blue with hue/saturation/brightness"
            )
        }
        return .color(.init(
            hue: values["hue"]?.doubleValue ?? 0,
            saturation: values["saturation"]?.doubleValue ?? 0,
            brightness: values["brightness"]?.doubleValue ?? 0,
            alpha: values["alpha"]?.doubleValue ?? 1
        ))
    }

    static let colorRGB = MemberwiseConstructor { values in
        .color(.init(
            red: values["red"]?.doubleValue ?? 0,
            green: values["green"]?.doubleValue ?? 0,
            blue: values["blue"]?.doubleValue ?? 0,
            alpha: values["alpha"]?.doubleValue ?? 1
        ))
    }

    static let rotationAxisAngle = MemberwiseConstructor(isSelected: {
        $0["axis"] ?? $0["angle"] != nil
    }) { values in
        guard values["roll"] ?? values["yaw"] ?? values["pitch"] == nil else {
            throw RuntimeErrorType.custom(
                "Rotation initializer cannot mix roll/yaw/pitch with axis/angle"
            )
        }
        let axis = values["axis"]?.vectorValue ?? .unitZ
        let angle = try values["angle"]?.angleValue ?? .zero
        guard let rotation = Rotation(axis: axis, angle: angle) else {
            throw RuntimeErrorType.zeroAxisVector
        }
        return .rotation(rotation)
    }

    static let rotationEuler = MemberwiseConstructor { values in
        let roll = try values["roll"]?.angleValue ?? .zero
        let yaw = try values["yaw"]?.angleValue ?? .zero
        let pitch = try values["pitch"]?.angleValue ?? .zero
        return .rotation(.init(roll: roll, yaw: yaw, pitch: pitch))
    }
}

extension ValueType {
    /// Create an instance from a dictionary of memberwise values
    /// Note: this function assumes values have already been validated and cast to correct types
    func instance(with values: [String: Value]) throws -> Value? {
        switch self {
        case .object:
            return .object(values)
        case let .constrained(type, constraint):
            return try type.instance(with: values).map(constraint.validate)
        default:
            guard let constructor = memberwiseConstructors.first(where: { $0.isSelected(values) }) else {
                return nil
            }
            guard values.values.allSatisfy(\.isFinite) else { throw RuntimeErrorType.nonFiniteValue }
            return try constructor.make(values)?.validatingIntrinsicFiniteness()
        }
    }

    var memberTypes: [String: ValueType] {
        switch self {
        case let .constrained(type, .finite):
            type.memberTypes.mapValues { .finite($0) }
        case let .constrained(type, _):
            type.memberTypes
        case let .object(members):
            members
        case let .enumCase(enumeration):
            ["name": .string, "value": enumeration.valueType]
        case .color:
            memberProperties.mapValues { .finite($0.type) }
        case .material, .rotation, .mesh, .polygon, .point, .range, .partialRange:
            memberProperties.mapValues(\.type)
        case .texture, .boolean, .font, .number, .radians, .halfturns,
             .vector, .size, .string, .text, .path,
             .bounds, .union, .tuple, .list:
            Self.knownMemberTypes
        case .any:
            [:]
        }
    }

    private var memberwiseConstructors: [MemberwiseConstructor] {
        switch self {
        case .vector: [.vector]
        case .size: [.size]
        case .mesh: [.mesh]
        case .polygon: [.polygon]
        case .path: [.path]
        case .point: [.point]
        case .material: [.material]
        case .color: [.colorHSB, .colorRGB]
        case .rotation: [.rotationAxisAngle, .rotationEuler]
        case .constrained, .texture, .boolean, .font, .number, .radians, .halfturns,
             .string, .text, .bounds, .range, .partialRange,
             .object, .union, .tuple, .list, .any, .enumCase:
            []
        }
    }

    func memberType(_ name: String) -> ValueType? {
        _memberType(name) ?? EvaluationContext.altNames[name].flatMap { _memberType($0) }
    }

    private func _memberType(_ name: String) -> ValueType? {
        if name == "isFinite", supportsFiniteness {
            return .boolean
        }
        switch self {
        case let .enumCase(enumeration):
            switch name {
            case "name": return .string
            case "value": return enumeration.valueType
            default: return nil
            }
        case let .constrained(type, _):
            return type.memberType(name)
        case let .list(type):
            if name.isOrdinal || name == "last" { return type }
            if name == "allButFirst" || name == "allButLast" { return self }
            return TupleMemberProperties.all[name]?.type([type]) ?? type.memberType(name)
        case let .tuple(types):
            if let index = name.ordinalIndex {
                return types.indices.contains(index) ? types[index] : nil
            }
            if let type = tupleMemberProperties[name]?.type(types) {
                return type
            }
            return types.count <= 1 ? types.first?.memberType(name) : Self.knownMemberTypes[name]
        case let .union(types):
            let types = Set(types.compactMap { $0.memberType(name) })
            return types.isEmpty ? nil : ValueType.union(types).simplified()
        case .color:
            return memberProperties[name]?.type
        case .texture, .material, .boolean, .font, .number, .radians, .halfturns,
             .vector, .size, .rotation, .string, .text, .path, .mesh, .polygon, .point,
             .range, .partialRange, .bounds, .object:
            return memberTypes[name]
        case .any:
            return nil
        }
    }

    private var tupleMemberProperties: TupleMemberProperties {
        guard case .tuple = self else {
            return [:]
        }
        return .all
    }

    private static let knownMemberTypes = Dictionary(
        MemberProperties.all.map { ($0.key, $0.value.type) },
        uniquingKeysWith: { lhs, _ in lhs }
    ).merging(TupleMemberProperties.all.fallbackTypes) { _, rhs in rhs }
        .merging(["color": .optional(.color)]) { _, rhs in rhs }
}

private extension ValueType {
    var memberProperties: MemberProperties {
        switch self {
        case let .constrained(type, _): type.memberProperties
        case .vector: .vector
        case .size: .size
        case .rotation: .rotation
        case .color: .color
        case .texture: .texture
        case .material: .material
        case .range, .partialRange: .range
        case .mesh: .mesh
        case .path: .path
        case .polygon: .polygon
        case .point: .point
        case .bounds: .bounds
        case .string: .string
        case .font: .font
        case .text: .text
        case .boolean, .number, .radians, .halfturns,
             .object, .union, .tuple, .list, .any, .enumCase:
            [:]
        }
    }

    var supportsFiniteness: Bool {
        let components: [ValueType]
        switch self {
        case .number, .radians, .halfturns, .vector, .size:
            return true
        case let .constrained(type, _):
            return type.supportsFiniteness
        case let .tuple(types):
            components = types
        case let .list(type):
            components = [type]
        default:
            return false
        }
        return !components.isEmpty && components.allSatisfy { !$0.isOptional && $0.isSubtype(of: .numberOrAngle) }
    }
}

private func _merge<T>(_ dictionaries: [String: T]...) -> [String: T] {
    var result = [String: T]()
    for dictionary in dictionaries {
        result.merge(dictionary) { $1 }
    }
    return result
}

private extension [String] {
    mutating func appendUnique(contentsOf names: [String]) {
        for name in names where !contains(name) {
            append(name)
        }
    }
}

extension Value {
    var members: [String] {
        var names = baseMembers
        if type.supportsFiniteness {
            names.appendUnique(contentsOf: ["isFinite"])
        }
        return names
    }

    private var baseMembers: [String] {
        switch self {
        case let .list(values):
            var members = Array(String.ordinals(upTo: values.count))
            members.appendUnique(contentsOf: ["count", "allButFirst", "allButLast"])
            if !values.isEmpty { members.appendUnique(contentsOf: ["last"]) }
            members.appendUnique(contentsOf: TupleMemberProperties.all.compactMap {
                $0.value.isAvailable(values) ? $0.key : nil
            })
            if values.count == 1 { members.appendUnique(contentsOf: values[0].members) }
            return members
        case let .tuple(values):
            var members = Array(String.ordinals(upTo: values.count))
            members.appendUnique(contentsOf: TupleMemberProperties.all.compactMap {
                $0.value.isAvailable(values) ? $0.key : nil
            })
            if ShapeScript.Value.tuple(values).as(.size) != nil {
                members.appendUnique(contentsOf: Array(MemberProperties.size.keys))
            }
            if values.count == 1 {
                members.appendUnique(contentsOf: values[0].members)
            }
            return members
        case .vector, .size, .rotation, .color, .texture, .material,
             .range, .mesh, .path, .polygon, .point, .bounds, .font, .text:
            return type.memberProperties.compactMap { $0.value.isAvailable(self) ? $0.key : nil }
        case .string:
            var members = Array(type.memberProperties.keys)
            if let color = self.as(.color) {
                members += color.members
            }
            return members
        case let .object(values):
            return values.keys.sorted()
        case let .objectEntry(entry):
            return entry.tuple.members + ["name", "value"]
        case .enumCase:
            return ["name", "value"]
        case let .pretransformed(value):
            return value.members
        case .boolean, .number, .radians, .halfturns:
            return []
        }
    }

    func hasMember(_ name: String) -> Bool {
        members.contains(name) || EvaluationContext
            .altNames[name].map { members.contains($0) } ?? false
    }

    func member(_ name: String, isCancelled: @escaping CancellationHandler) throws -> Value? {
        if case let .pretransformed(value) = self {
            return try value.member(name, isCancelled: isCancelled).map { $0.pretransformed() }
        }
        if name == "value", case let .enumCase(value) = unwrapped(recursive: true) {
            return try value.memberValue
        }
        if case let .objectEntry(entry) = unwrapped(recursive: true) {
            switch name {
            case "name": return .string(entry.name)
            case "value": return entry.value
            default: break
            }
        }
        // Materializing a label as a list of outlines loses its typographic metrics.
        if MemberProperties.textMetrics[name] != nil, let metric = self[name, isCancelled] {
            return metric
        }
        let materialized = materializedPathValue
        if let member = materialized[name, isCancelled] {
            return member
        }
        switch self {
        case let .tuple(values) where values.count == 1,
             let .list(values) where values.count == 1:
            return try values[0].member(name, isCancelled: isCancelled)
        default:
            break
        }
        guard case let .mesh(geometry) = self else { return nil }
        // Path materialization discards the geometry name, but it remains accessible.
        if name == "name" { return .string(geometry.name ?? "") }
        let (matches, names) = try Geometry.findNamedElements(
            name, in: [geometry], isCancelled: isCancelled
        )
        guard let selected = matches.first else {
            throw RuntimeErrorType.unknownMember(
                name, of: errorDescription, options: materialized.members + names.sorted()
            )
        }
        guard matches.count == 1 else {
            throw RuntimeErrorType.custom(
                "Geometry '\(name)' is ambiguous",
                hint: "More than one geometry has this name. Give each geometry a unique name."
            )
        }
        return .mesh(selected)
    }

    subscript(name: String) -> Value? {
        self[name, { false }]
    }

    subscript(name: String, isCancelled: @escaping CancellationHandler) -> Value? {
        _member(name, isCancelled) ?? EvaluationContext
            .altNames[name].flatMap { _member($0, isCancelled) }
    }

    private func _member(_ name: String, _ isCancelled: @escaping CancellationHandler) -> Value? {
        if name == "isFinite", type.supportsFiniteness {
            return .boolean(isFinite)
        }
        switch self {
        case let .enumCase(value):
            switch name {
            case "name": return .string(value.name)
            case "value": return try? value.memberValue
            default: return nil
            }
        case let .list(values):
            switch name {
            case "count": return .number(Double(values.count))
            case "last": return values.last
            case "allButFirst": return .list(Array(values.dropFirst()))
            case "allButLast": return .list(Array(values.dropLast()))
            default:
                if let index = name.ordinalIndex {
                    return values.indices.contains(index) ? values[index] : nil
                }
                return TupleMemberProperties.all[name]?.get(self, values, isCancelled) ??
                    (values.count == 1 ? values[0][name, isCancelled] : nil)
            }
        case let .tuple(values):
            if values.count == 1, case .list = values[0].type {
                return values[0][name, isCancelled]
            }
            if let value = TupleMemberProperties.all[name]?.get(self, values, isCancelled) {
                return value
            }
            if MemberProperties.size[name] != nil {
                return ShapeScript.Value.tuple(values).as(.size)?[name, isCancelled]
            }
            let values = values.unwrapped(recursive: true)
            if let index = name.ordinalIndex {
                return index < values.count ? values[index] : nil
            }
            if values.count == 1 {
                return values[0][name, isCancelled]
            }
            return nil
        case .string where ValueType.color.memberProperties[name] != nil:
            return self.as(.color)?[name, isCancelled]
        case .vector, .size, .rotation, .color, .texture, .material,
             .range, .mesh, .path, .polygon, .point, .bounds, .string, .font, .text:
            return type.memberProperties[name]?.get(self, isCancelled)
        case let .object(values):
            return values[name]
        case let .objectEntry(entry):
            switch name {
            case "name": return .string(entry.name)
            case "value": return entry.value
            default: return entry.tuple[name, isCancelled]
            }
        case let .pretransformed(value):
            return value._member(name, isCancelled).map { $0.pretransformed() }
        case .boolean, .number, .radians, .halfturns:
            return nil
        }
    }

    var indices: Range<Int> {
        switch self {
        case .vector, .size:
            return -3 ..< 3
        case .color:
            return -4 ..< 4
        case let .tuple(values):
            if values.count == 1, case .range = values[0].unwrapped(recursive: true) {
                return values[0].unwrapped(recursive: true).indices
            }
            return -values.endIndex ..< values.endIndex
        case let .list(values):
            return -values.endIndex ..< values.endIndex
        case let .objectEntry(entry):
            return entry.tuple.indices
        case let .range(range):
            guard let count = range.count else { fallthrough }
            return -count ..< count
        case .boolean, .texture, .number, .radians, .halfturns, .material, .rotation,
             .string, .font, .text, .path, .mesh, .polygon, .point, .bounds, .object, .enumCase:
            return 0 ..< 0
        case let .pretransformed(value):
            return value.indices
        }
    }

    subscript(index: Int) -> Value? {
        switch self {
        case let .vector(vector), let .size(vector):
            switch index {
            case 0, -3: return .number(vector.x)
            case 1, -2: return .number(vector.y)
            case 2, -1: return .number(vector.z)
            default: return nil
            }
        case let .color(color):
            switch index {
            case 0, -4: return .number(color.red)
            case 1, -3: return .number(color.green)
            case 2, -2: return .number(color.blue)
            case 3, -1: return .number(color.alpha)
            default: return nil
            }
        case let .list(values):
            let index = index < 0 ? values.count + index : index
            return values.indices.contains(index) ? values[index] : nil
        case let .tuple(values):
            if values.count == 1, let result = values[0][index] { return result }
            let index = index < 0 ? values.count + index : index
            return values.indices.contains(index) ? values[index] : nil
        case let .objectEntry(entry):
            return entry.tuple[index]
        case let .range(range):
            return range[index].map(Value.number)
        case let .pretransformed(value):
            return value[index].map { $0.pretransformed() }
        case .boolean, .texture, .number, .radians, .halfturns, .material, .rotation,
             .string, .font, .text, .path, .mesh, .polygon, .point, .bounds, .object, .enumCase:
            return nil
        }
    }
}
