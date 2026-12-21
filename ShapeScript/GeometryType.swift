//
//  GeometryType.swift
//  ShapeScript Lib
//
//  Created by Nick Lockwood on 12/08/2021.
//  Copyright © 2021 Nick Lockwood. All rights reserved.
//

import Euclid

public struct Camera: Hashable, Sendable, Codable {
    public enum Projection: String, CaseIterable, Hashable, Sendable, Codable {
        case perspective
        case orthographic
    }

    public var position: Vector?
    public var orientation: Rotation?
    public var scale: Vector?
    public var background: MaterialProperty?
    public var antialiased: Bool
    public var projection: Projection?
    public var fov: Angle?
    public var width: Int?
    public var height: Int?

    public static let `default`: Self = .init(antialiased: true)
}

public extension Camera {
    var hasPosition: Bool { position != nil }
    var hasOrientation: Bool { orientation != nil }
    var hasScale: Bool { scale != nil }

    var isOrthographic: Bool? {
        if let projection { return projection == .orthographic }
        return fov.map { $0 <= .zero }
    }
}

public struct Light: Hashable, Sendable, Codable {
    public var position: Vector?
    public var orientation: Rotation?
    public var color: Color
    public var spread: Angle
    public var penumbra: Double
    public var shadowOpacity: Double

    public static let `default`: Self = .init(
        color: .white,
        spread: .pi / 4,
        penumbra: 1,
        shadowOpacity: 0
    )
}

public extension Light {
    var hasPosition: Bool { position != nil }
    var hasOrientation: Bool { orientation != nil }
    var isAmbient: Bool { !hasPosition && !hasOrientation }
}

public struct ExtrudeOptions: Hashable, Sendable, Codable {
    public var along: [Path]
    public var twist: Angle
    public private(set) var taper: Vector?
    private var straightTaperDepth: Double?
    public var align: Path.Alignment
    public var miterLimit: MiterLimit

    public static let `default`: Self = .init(
        along: [],
        twist: .zero,
        align: nil,
        miterLimit: nil
    )

    init(along: [Path], twist: Angle, taper: Vector? = nil, align: Path.Alignment?, miterLimit: MiterLimit?) {
        self.along = along
        self.twist = twist
        self.taper = taper
        self.align = (along.isEmpty ? nil : align) ?? .default
        self.miterLimit = miterLimit ?? .infinity
    }

    init(
        depth: Double = 1,
        normal: Vector = .unitZ,
        twist: Angle = .zero,
        taper: Vector? = nil,
        sections: Int? = nil,
        detail: Int = 16,
        align: Path.Alignment = .default
    ) {
        let vector = normal * depth / 2
        let along: Path
        if let sections {
            let sections = max(1, sections)
            along = Path((0 ... sections).map { .point(vector * (2 * Double($0) / Double(sections) - 1)) })
        } else {
            along = Path.line(-vector, vector).withDetail(detail, forTwist: abs(twist))
        }
        self.init(along: [along], twist: twist, taper: taper, align: align, miterLimit: nil)
        self.straightTaperDepth = taper.map { _ in depth }
    }

    var taperedExtrusion: (depth: Double, taper: Vector, sections: Int)? {
        guard let taper, let straightTaperDepth, let guide = along.first else { return nil }
        return (straightTaperDepth, taper, max(1, guide.points.count - 1))
    }
}

public struct TextPath: Hashable, Sendable, Codable {
    public let text: [TextValue]
    public let along: Path?
    public let wrapWidth: Double?
    var direction: TextDirection?
    public let detail: Int
    let paths: [Path]
}

public extension TextPath {
    init(text: [TextValue], along: Path? = nil, wrapWidth: Double?, detail: Int, isCancelled: CancellationHandler) {
        self.init(
            text: text,
            along: along,
            wrapWidth: wrapWidth,
            alignment: .init(),
            detail: detail,
            isCancelled: isCancelled
        )
    }
}

extension TextPath {
    init(
        text: [TextValue],
        along: Path?,
        offset: Vector = .zero,
        wrapWidth: Double?,
        alignment: TextAlignment,
        direction: TextDirection = .natural,
        detail: Int,
        isCancelled: CancellationHandler
    ) {
        self.init(
            text: text,
            along: along,
            wrapWidth: wrapWidth,
            direction: direction == .natural ? nil : direction,
            detail: detail,
            paths: Path.text(
                text, along: along, offset: offset, width: wrapWidth, alignment: alignment, direction: direction,
                detail: detail, isCancelled: isCancelled
            )
        )
    }
}

public struct LatheOptions: Hashable, Sendable, Codable {
    public var segments: Int
    public var sweep: Angle
    public var along: [Path]
    public var miterLimit: MiterLimit

    public init(
        segments: Int,
        sweep: Angle = .twoPi,
        along: [Path] = [],
        miterLimit: MiterLimit = .infinity
    ) {
        self.segments = segments
        self.sweep = sweep
        self.along = along
        self.miterLimit = miterLimit
    }

    private enum CodingKeys: String, CodingKey {
        case segments, sweep, along, miterLimit
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.segments = try container.decode(Int.self, forKey: .segments)
        self.sweep = try container.decodeIfPresent(Angle.self, forKey: .sweep) ?? .twoPi
        self.along = try container.decodeIfPresent([Path].self, forKey: .along) ?? []
        self.miterLimit = try container.decodeIfPresent(MiterLimit.self, forKey: .miterLimit) ?? .infinity
    }

    var isZeroSweep: Bool {
        along.isEmpty && sweep.isZero
    }

    // Unit-diameter angular samples for bounds, matching the straight-axis lathe.
    fileprivate var ringPoints: [Vector] {
        guard !sweep.isZero else { return [] }
        if abs(sweep) >= .twoPi {
            return Path.circle(segments: segments)
                .rotated(by: .roll(-.halfPi))
                .rotated(by: .pitch(.halfPi))
                .pointPositions
        }
        let slices = max(abs(sweep) >= .pi ? 2 : 1, segments)
        return (0 ... slices).map {
            let angle = Double($0) / Double(slices) * sweep
            return Vector(-cos(angle) / 2, 0, sin(angle) / 2)
        }
    }

    fileprivate func ringDiameter(for x: Double) -> Double {
        let diameter = abs(x) * 2
        // Preserve the minimum scale used by Path.circle for full turns.
        return abs(sweep) >= .twoPi ? Transform(scale: diameter).scale.x : diameter
    }
}

public enum GeometryType: Hashable, Sendable, Codable {
    case group(implicitUnion: Bool?)
    // primitives
    case cone(segments: Int)
    case cylinder(segments: Int)
    case icosphere(subdivisions: Int)
    case sphere(segments: Int)
    case cube
    // path primitives
    case circle(segments: Int)
    case square
    case text(TextPath)
    // builders
    case extrude([Path], ExtrudeOptions)
    case lathe([Path], LatheOptions)
    case loft([Path])
    case fill([Path])
    case hull([Vertex])
    case minkowski
    // csg
    case union
    case difference
    case intersection
    case xor
    case stencil
    // shapes
    case path(Path)
    case mesh(Mesh)
    // special
    case camera(Camera)
    case light(Light)
}

public extension GeometryType {
    /// A plain group (no implicit union applied)
    static let group: Self = .group(implicitUnion: nil)

    var path: Path? {
        switch self {
        case let .circle(segments):
            .circle(segments: segments)
        case .square:
            .square()
        case let .text(text):
            Path(subpaths: text.paths, windingRule: .nonZero)
        case let .path(path):
            path
        case .group, .cone, .cylinder, .icosphere, .sphere, .cube,
             .extrude, .lathe, .loft, .fill, .hull, .minkowski,
             .union, .difference, .intersection, .xor, .stencil,
             .mesh, .camera, .light:
            nil
        }
    }

    /// Returns `true` if the type is inerently empty, or `false` if it has intrinstic content
    /// - Note: children are not taken into account, so this always returns true for container types like group or union
    var isEmpty: Bool {
        switch self {
        case .union, .xor, .difference, .intersection, .stencil, .group, .minkowski, .camera, .light:
            true
        case .cone, .cylinder, .icosphere, .sphere, .cube, .circle, .square:
            false
        case let .text(text):
            text.paths.allSatisfy { $0.points.count < 2 }
        case let .lathe(_, options) where options.isZeroSweep:
            true
        case let .extrude(shapes, _),
             let .lathe(shapes, _),
             let .loft(shapes),
             let .fill(shapes):
            shapes.isEmpty || shapes.allSatisfy { $0.points.count < 2 }
        case let .hull(vertices):
            vertices.count < 2
        case let .path(path):
            path.points.count < 2
        case let .mesh(mesh):
            mesh.polygons.isEmpty
        }
    }

    /// Returns the exact bounds, not including the effects of transform or child shapes.
    var bounds: Bounds {
        bounds(with: .identity)
    }

    /// Returns the exact bounds with a transform, excluding child shapes.
    func bounds(with transform: Transform) -> Bounds {
        switch self {
        case let .lathe(paths, options) where options.along.isEmpty:
            guard !options.isZeroSweep else { return .empty }
            var linearTransform = transform
            linearTransform.translation = .zero
            // All rings share the same angular samples. Transform their bounds once,
            // then scale by each profile radius and translate along the transformed axis
            let ring = Bounds(options.ringPoints.transformed(by: linearTransform))
            var bounds = Bounds.empty
            for path in paths {
                for point in path.latheProfile.pointPositions {
                    let diameter = options.ringDiameter(for: point.x)
                    let center = (point.y * Vector.unitY).transformed(by: transform)
                    // A ring on the axis is a point, which Bounds.union would skip.
                    bounds = Bounds(
                        min: Euclid.min(bounds.min, ring.min * diameter + center),
                        max: Euclid.max(bounds.max, ring.max * diameter + center)
                    )
                }
            }
            return bounds
        case let .fill(paths) where transform.rotation != .identity,
             let .loft(paths) where transform.rotation != .identity:
            return Bounds(paths.transformed(by: transform))
        default:
            if transform.rotation != .identity {
                return Bounds(representativePoints.transformed(by: transform))
            }
            return untransformedBounds.transformed(by: transform)
        }
    }
}

extension GeometryType {
    /// Returns `true` for types whose children do not contribute to their mesh
    var isLeaf: Bool {
        switch self {
        case let .extrude(paths, _), let .lathe(paths, _), let .fill(paths):
            !paths.isEmpty
        case .cone, .cylinder, .icosphere, .sphere, .cube, .circle, .square, .text,
             .loft, .path, .group, .camera, .light:
            true
        case .mesh, .hull, .minkowski, .union, .xor, .difference, .intersection, .stencil:
            false
        }
    }

    /// Returns representative points needed to generate exact bounds
    /// - Note: may contain duplicate points
    var representativePoints: [Vector] {
        switch self {
        case .minkowski, .union, .xor, .difference, .intersection, .stencil, .group, .camera, .light:
            return []
        case .cube:
            return [
                [-0.5, -0.5, -0.5],
                [0.5, -0.5, -0.5],
                [0.5, 0.5, -0.5],
                [-0.5, 0.5, -0.5],
                [-0.5, -0.5, 0.5],
                [0.5, -0.5, 0.5],
                [0.5, 0.5, 0.5],
                [-0.5, 0.5, 0.5],
            ]
        case let .circle(segments):
            return Path.circle(segments: segments).pointPositions
        case .square:
            return [[-0.5, -0.5], [0.5, -0.5], [0.5, 0.5], [-0.5, 0.5]]
        case let .text(text):
            return text.paths.flatMap(\.pointPositions)
        case let .cone(segments):
            let points = Path.circle(segments: segments)
                .rotated(by: .roll(-.halfPi))
                .rotated(by: .pitch(.halfPi))
                .pointPositions
            return points.translated(by: [0, -0.5, 0]) + [Vector(0, 0.5, 0)]
        case let .cylinder(segments):
            let points = Path.circle(segments: segments)
                .rotated(by: .roll(-.halfPi))
                .rotated(by: .pitch(.halfPi))
                .pointPositions
            return points.translated(by: [0, -0.5, 0])
                + points.translated(by: [0, 0.5, 0])
        case let .icosphere(subdivisions):
            return Mesh.icosphere(subdivisions: subdivisions, wrapMode: .none)
                .polygons.flatMap { $0.vertices.map(\.position) }
        case let .sphere(segments):
            return GeometryType
                .lathe([.arc(segments: max(2, segments / 2))], .init(segments: segments))
                .representativePoints
        case let .extrude(paths, options) where options.along.isEmpty:
            return paths.reduce(into: []) { vertices, path in
                let offset = path.faceNormal / 2
                let points = path.pointPositions
                vertices += points.translated(by: offset) + points.translated(by: -offset)
            }
        case let .extrude(paths, options):
            if let extrusion = options.taperedExtrusion {
                return paths.flatMap {
                    $0.extrusionContours(
                        depth: extrusion.depth,
                        twist: options.twist,
                        taper: extrusion.taper,
                        sections: extrusion.sections
                    ).flatMap(\.pointPositions)
                }
            }
            return paths.flatMap { path in
                options.along.flatMap { along in
                    path.extrusionContours(
                        along: along,
                        twist: options.twist,
                        taper: options.taper ?? .one,
                        align: options.align,
                        miterLimit: options.miterLimit
                    ).flatMap(\.pointPositions)
                }
            }
        case let .lathe(paths, options) where options.along.isEmpty:
            guard !options.isZeroSweep else { return [] }
            let circle = abs(options.sweep) >= .twoPi ? Path.circle(segments: options.segments) : nil
            let ring = circle == nil ? options.ringPoints : []
            return paths.flatMap { path -> [Vector] in
                let profile = path.latheProfile
                return profile.pointPositions.flatMap { point -> [Vector] in
                    let diameter = abs(point.x) * 2
                    let center = point.y * Vector.unitY
                    if let circle {
                        return circle.scaled(by: diameter)
                            .rotated(by: .roll(-.halfPi))
                            .rotated(by: .pitch(.halfPi))
                            .translated(by: center)
                            .pointPositions
                    }
                    return ring.scaled(by: diameter).translated(by: center)
                }
            }
        case let .lathe(paths, options):
            return paths.flatMap { path in
                options.along.flatMap { along in
                    path.latheContours(along: along, slices: options.segments, miterLimit: options.miterLimit)
                        .flatMap(\.pointPositions)
                }
            }
        case let .loft(paths), let .fill(paths):
            return paths.flatMap(\.pointPositions)
        case let .hull(vertices):
            // Note that this does not include child mesh vertices
            return vertices.map(\.position)
        case let .path(path):
            return path.pointPositions
        case let .mesh(mesh):
            return mesh.vertexPositions
        }
    }

    /// Fast paths for bounds without rotation
    private var untransformedBounds: Bounds {
        switch self {
        case .union, .xor, .difference, .intersection, .stencil, .group, .minkowski, .camera, .light:
            return .empty
        case .cube:
            return .init(min: .init(size: -0.5), max: .init(size: 0.5))
        case let .circle(segments):
            return Path.circle(segments: segments).bounds
        case .square:
            return .init(min: [-0.5, -0.5], max: [0.5, 0.5])
        case let .text(text):
            return .init(text.paths.map(\.bounds))
        case let .cone(segments), let .cylinder(segments), let .sphere(segments):
            let bounds = Path.circle(segments: segments).bounds
                .rotated(by: .roll(-.halfPi))
            return Bounds(
                min: .init(bounds.min.x, -0.5, bounds.min.y),
                max: .init(bounds.max.x, 0.5, bounds.max.y)
            )
        case .icosphere:
            return .init(min: .init(size: -0.5), max: .init(size: 0.5))
        case let .extrude(paths, options) where options.along.isEmpty:
            return paths.reduce(into: .empty) { bounds, path in
                let offset = path.faceNormal / 2
                let pathBounds = path.bounds
                bounds.formUnion(pathBounds.translated(by: offset))
                bounds.formUnion(pathBounds.translated(by: -offset))
            }
        case .extrude, .lathe:
            return .init(representativePoints)
        case let .loft(paths), let .fill(paths):
            return .init(paths.map(\.bounds))
        case let .hull(vertices):
            return .init(vertices.map(\.position))
        case let .path(path):
            return path.bounds
        case let .mesh(mesh):
            return mesh.bounds
        }
    }
}

private extension Path {
    var pointPositions: [Vector] {
        points.map(\.position)
    }
}

private extension Mesh {
    var vertexPositions: [Vector] {
        // TODO: find more efficient way to calculate this
        Array(Set(polygons.flatMap { $0.vertices.map(\.position) }))
    }
}
