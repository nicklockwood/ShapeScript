//
//  Scene+SceneKit.swift
//  ShapeScript
//
//  Created by Nick Lockwood on 27/09/2018.
//  Copyright © 2018 Nick Lockwood. All rights reserved.
//

import Euclid

#if canImport(SceneKit)

import SceneKit

#if canImport(UIKit)
typealias OSColor = UIColor
typealias OSImage = UIImage
#else
typealias OSColor = NSColor
typealias OSImage = NSImage
#endif

private nonisolated(unsafe) var scnSurfaceOwnersKey: UInt8 = 1

private extension SCNGeometry {
    var nonEmpty: SCNGeometry? {
        sources(for: .vertex).contains { $0.vectorCount > 0 } ? self : nil
    }

    convenience init(_ mesh: Mesh, for geometry: Geometry, writesToDepthBuffer: Bool) {
        self.init(mesh, materialLookup: {
            let sourceMaterial = ($0 as? OperandSurfaceMaterial)?.material ?? $0
            let material = sourceMaterial as? Material ?? geometry.material
            return SCNMaterial(
                material,
                isOpaque: material.isOpaque,
                writesToDepthBuffer: material.isOpaque || (
                    writesToDepthBuffer && !mesh.isPlanar
                )
            )
        })
    }

    /// The source operand index for each geometry element, if tracked.
    var surfaceOwnerIndices: [Int]? {
        get { objc_getAssociatedObject(self, &scnSurfaceOwnersKey) as? [Int] }
        set { objc_setAssociatedObject(self, &scnSurfaceOwnersKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// Creates a wireframe with one line element per source operand.
    convenience init(wireframe parts: [(owner: Int, edges: Set<LineSegment>)]) {
        var vertices = [SCNVector3]()
        var indices = [Vector: UInt32]()
        func index(for vertex: Vector) -> UInt32 {
            if let index = indices[vertex] { return index }
            let index = UInt32(vertices.count)
            indices[vertex] = index
            vertices.append(SCNVector3(vertex))
            return index
        }
        let elements = parts.map { part in
            let indices = part.edges.flatMap { [index(for: $0.start), index(for: $0.end)] }
            return SCNGeometryElement(indices: indices, primitiveType: .line)
        }
        self.init(sources: [SCNGeometrySource(vertices: vertices)], elements: elements)
        self.surfaceOwnerIndices = parts.map(\.owner)
    }
}

public extension SCNNode {
    convenience init(_ geometry: Geometry) {
        self.init(geometry: geometry.scnGeometry.nonEmpty)
        setTransform(geometry.transform)
        geometry.scnNode = self
        name = geometry.name

        if let light = geometry.light {
            self.light = SCNLight(light)
        }

        // debug wireframe
//        geometry.cachedMesh.map { self.addChildNode(SCNNode(
//            geometry: SCNGeometry(wireframe: $0)
//        )) }

        // debug normals
//        geometry.cachedMesh.map { self.addChildNode(SCNNode(
//            geometry: SCNGeometry(normals: $0, scale: 0.1)
//        )) }

        // debug bounds
//        self.addChildNode(SCNNode(
//            geometry: SCNGeometry(geometry.overestimatedBounds)
//        ))

        // debug holes
//        geometry.cachedMesh.map { self.addChildNode(SCNNode(
//            geometry: SCNGeometry($0.polygons.holeEdges)
//        )) }

        geometry.renderedChildren.forEach { addChildNode(SCNNode($0)) }
    }

    func update(with geometry: Geometry) {
        self.geometry = geometry.scnGeometry.nonEmpty
        setTransform(geometry.transform)
        geometry.scnNode = self
        name = geometry.name
        light = geometry.light.map(SCNLight.init(_:))

        let renderedChildren = geometry.renderedChildren
        if childNodes.count == renderedChildren.count,
           zip(childNodes, renderedChildren).allSatisfy({ $1.scnNode === $0 })
        {
            for (node, child) in zip(childNodes, renderedChildren) {
                node.update(with: child)
            }
        } else {
            childNodes.forEach { $0.removeFromParentNode() }
            renderedChildren.forEach { addChildNode(SCNNode($0)) }
        }
    }

    convenience init(merged geometry: Geometry) {
        let mesh = geometry.merged()
        self.init(geometry: SCNGeometry(mesh, for: geometry, writesToDepthBuffer: true))
    }

    convenience init(
        merged geometry: Geometry,
        isCancelled: @escaping CancellationHandler
    ) throws {
        let mesh = geometry.merged(isCancelled)
        if isCancelled() {
            throw CancellationError()
        }
        self.init(geometry: SCNGeometry(mesh, for: geometry, writesToDepthBuffer: true))
    }
}

private struct DataKey: Hashable {
    var debug: Bool
    var options: Scene.OutputOptions
    var writesToDepthBuffer: Bool
}

private extension Geometry {
    var scnData: [DataKey: SCNGeometry] {
        get { associatedData as? [DataKey: SCNGeometry] ?? [:] }
        set { associatedData = newValue }
    }
}

public extension Scene {
    struct OutputOptions: Hashable, Sendable {
        public static let `default` = OutputOptions()

        /// Line width to use for path drawing
        public var lineWidth: Double = 0.005

        /// Color to use for line or wireframe drawing
        public var lineColor: Color = .black

        /// Material to use for debug geometry
        public var debugMaterial: Material? = Material(
            color: .green.withAlphaComponent(0.5)
        )

        /// Internal rendering state inherited by background overlay descendants.
        fileprivate var isBackground = false

        /// Whether rendered surfaces can be picked and highlighted by source operand.
        public var selectsSurfaceOperands = true

        /// Should mesh be drawn using wireframe
        public var wireframe: Bool = false

        /// Line width to use for wireframe drawing
        /// The default value of zero uses native line drawing
        public var wireframeLineWidth: Double = 0
    }

    func outputOptions(
        for camera: Camera?,
        backgroundColor: Color?,
        wireframe: Bool
    ) -> OutputOptions {
        var options = OutputOptions.default
        let color = backgroundColor ?? .gray
        let size = visibleBounds.size
        options.lineWidth = max(0.005, 0.002 * max(size.x, size.y, size.z))
        let background = camera?.background ?? background
        options.lineColor = background.averageLuminance(over: color) > Color.gray.toLinear().luminance ? .black : .white
        options.wireframe = wireframe
        #if arch(x86_64)
        // Use stroke on x86 as line rendering looks bad
        options.wireframeLineWidth = options.lineWidth / 2
        #endif
        return options
    }

    func scnBuild(with options: OutputOptions) {
        let focus = children.contains(where: \.childIsFocused)
        let geometries = children.geometriesWithOverlappingBounds(focus: focus)
        for child in children {
            guard !child.isHidden, !focus || child.isFocused || child.childIsFocused else {
                child.clearScnGeometry()
                continue
            }
            child.scnBuild(
                with: options,
                disablingDepthBufferWritesFor: geometries
            )
        }
    }
}

private nonisolated(unsafe) var scnNodeKey: UInt8 = 1
private nonisolated(unsafe) var scnGeometryKey: UInt8 = 1

public extension Geometry {
    fileprivate(set) var scnNode: SCNNode? {
        get { objc_getAssociatedObject(self, &scnNodeKey) as? SCNNode }
        set {
            objc_setAssociatedObject(
                self,
                &scnNodeKey,
                newValue,
                .OBJC_ASSOCIATION_RETAIN_NONATOMIC
            )
        }
    }

    fileprivate(set) var scnGeometry: SCNGeometry {
        get {
            objc_getAssociatedObject(
                self,
                &scnGeometryKey
            ) as? SCNGeometry ?? SCNGeometry()
        }
        set {
            objc_setAssociatedObject(
                self,
                &scnGeometryKey,
                newValue,
                .OBJC_ASSOCIATION_RETAIN_NONATOMIC
            )
        }
    }

    /// The selection target of each SceneKit geometry element of a container mesh.
    /// Use `SCNHitTestResult.geometryIndex` to look up the target. Entries can be nil,
    /// and the array is empty when the rendered geometry has no ownership information.
    var scnSurfaceOwners: [Geometry?] {
        guard let indices = scnGeometry.surfaceOwnerIndices else { return [] }
        let operands = surfaceSelectionOperands
        return indices.map { operands.indices.contains($0) ? operands[$0] : nil }
    }

    func scnBuild(with options: Scene.OutputOptions) {
        scnBuild(
            with: options,
            disablingDepthBufferWritesFor: [self].geometriesWithOverlappingBounds(focus: false)
        )
    }
}

private extension Geometry {
    func scnBuild(
        with options: Scene.OutputOptions,
        disablingDepthBufferWritesFor geometries: Set<Geometry>
    ) {
        var options = options
        options.isBackground = options.isBackground || isBackground
        let overlayMaterial = options.isBackground ? Material(color: .gray.withAlphaComponent(0.5)) :
            (debug ? options.debugMaterial : nil)
        let focus = childIsFocused
        renderedChildren(focus: focus).scnBuild(
            with: options,
            debug: focus ? false : rendersChildrenAsDebugOverlay,
            disablingDepthBufferWritesFor: geometries
        )
        if focus, !isFocused {
            scnGeometry = SCNGeometry()
            return
        }
        let writesToDepthBuffer = !geometries.contains(self)
        let key = DataKey(
            debug: debug,
            options: options,
            writesToDepthBuffer: writesToDepthBuffer
        )
        if let scnGeometry = scnData[key] {
            self.scnGeometry = scnGeometry
            return
        } else if let light {
            if let material = overlayMaterial, !options.wireframe {
                let mesh: Mesh
                switch (light.hasPosition, light.hasOrientation) {
                case (false, _):
                    return
                case (true, false):
                    mesh = .sphere(radius: 0.1)
                case (true, true):
                    let adjacent = 10000.0
                    let opposite = tan(min(light.spread, .pi * 0.999) / 2) * adjacent
                    mesh = Mesh.lathe(Path([
                        .point(0, 0, 0),
                        .point(0, -opposite, adjacent),
                        .point(0, 0, adjacent),
                    ]), slices: 64).rotated(by: .pitch(.halfPi))
                }
                let geometry = SCNGeometry(mesh)
                let material = SCNMaterial(material, isOpaque: false)
                material.lightingModel = .constant
                geometry.materials = [material]
                scnData[key] = geometry
                scnGeometry = geometry
            }
        } else if let path = previewPath {
            if options.wireframe {
                let wireframe = SCNGeometry(.stroke(
                    path.withColor(nil),
                    width: options.lineWidth,
                    detail: 5
                ))
                let material = SCNMaterial()
                material.lightingModel = .constant
                material.diffuse.contents = OSColor(options.lineColor)
                wireframe.materials = [material]
                scnData[key] = wireframe
                scnGeometry = wireframe
            } else {
                let geometry: SCNGeometry
                if let material = overlayMaterial {
                    geometry = SCNGeometry(.stroke(
                        path.withColor(nil),
                        width: options.lineWidth,
                        detail: 5
                    ))
                    geometry.materials = [SCNMaterial(material, isOpaque: false)]
                } else {
                    geometry = SCNGeometry(.stroke(
                        path,
                        width: options.lineWidth,
                        detail: 5
                    ))
                    let lineColor = path.hasColors ? Color.white : material.color ?? options.lineColor
                    let material = SCNMaterial()
                    material.lightingModel = .constant
                    material.diffuse.contents = OSColor(lineColor)
                    geometry.materials = [material]
                }
                scnData[key] = geometry
                scnGeometry = geometry
            }
        } else if let builtMesh {
            let mesh = builtMesh.mesh
            if options.wireframe {
                let material = SCNMaterial()
                material.lightingModel = .constant
                material.diffuse.contents = OSColor(options.lineColor)
                let wireframe: SCNGeometry
                let parts = options.selectsSurfaceOperands ? builtMesh.surfaceEdges : []
                if options.wireframeLineWidth > 0 {
                    if parts.isEmpty {
                        wireframe = SCNGeometry(.stroke(mesh.uniqueEdges, width: options.wireframeLineWidth, detail: 3))
                    } else {
                        let strokes = Mesh.merge(parts.map { part in
                            Mesh.stroke(part.edges, width: options.wireframeLineWidth, detail: 3, material: part.owner)
                        })
                        wireframe = SCNGeometry(strokes)
                        wireframe.surfaceOwnerIndices = strokes.materials.map { $0 as? Int ?? -1 }
                    }
                } else {
                    wireframe = parts.isEmpty ? SCNGeometry(wireframe: mesh) : SCNGeometry(wireframe: parts)
                }
                wireframe.materials = Array(repeating: material, count: max(1, wireframe.elements.count))
                scnData[key] = wireframe
                scnGeometry = wireframe
            } else {
                let renderMesh = options.selectsSurfaceOperands ? builtMesh.meshWithSurfaceMaterials : nil
                let geometry: SCNGeometry
                if let material = overlayMaterial {
                    let m = SCNMaterial(material, isOpaque: false)
                    m.writesToDepthBuffer = !options.isBackground
                    let mesh = renderMesh ?? mesh
                    geometry = SCNGeometry(options.isBackground ? mesh : mesh.scaled(by: 1.001)) { _ in m }
                } else {
                    geometry = SCNGeometry(
                        renderMesh ?? mesh,
                        for: self,
                        writesToDepthBuffer: writesToDepthBuffer
                    )
                }
                geometry.surfaceOwnerIndices = renderMesh?.materials
                    .map { ($0 as? OperandSurfaceMaterial)?.owner ?? -1 }
                scnData[key] = geometry
                scnGeometry = geometry
            }
        }
    }
}

private extension [Geometry] {
    func geometriesWithOverlappingBounds(focus: Bool) -> Set<Geometry> {
        let geometries = flatMap {
            $0.renderedGeometriesWithBounds(focus: focus)
        }
        var result = Set<Geometry>()
        for (geometry, bounds) in geometries where !geometry.isOpaque {
            if geometries.contains(where: {
                $0.geometry !== geometry && bounds.intersects($0.bounds)
            }) {
                result.insert(geometry)
            }
        }
        return result
    }

    func scnBuild(
        with options: Scene.OutputOptions,
        debug: Bool,
        disablingDepthBufferWritesFor geometries: Set<Geometry>
    ) {
        for child in self {
            guard !child.isHidden else {
                child.clearScnGeometry()
                continue
            }
            if debug, !child.debug {
                child.renderedChildren.scnBuild(
                    with: options,
                    debug: true,
                    disablingDepthBufferWritesFor: geometries
                )
            } else {
                child.scnBuild(
                    with: options,
                    disablingDepthBufferWritesFor: geometries
                )
            }
        }
    }
}

private extension Geometry {
    func clearScnGeometry() {
        scnGeometry = SCNGeometry()
        children.forEach { $0.clearScnGeometry() }
    }

    func renderedGeometriesWithBounds(focus: Bool) -> [(geometry: Geometry, bounds: Bounds)] {
        renderedGeometriesWithBounds(parentTransform: .identity, focus: focus)
    }

    private func renderedGeometriesWithBounds(
        parentTransform: Transform,
        focus: Bool
    ) -> [(geometry: Geometry, bounds: Bounds)] {
        guard !isHidden else {
            return []
        }
        let accumulatedTransform = transform * parentTransform
        var result = [(geometry: Geometry, bounds: Bounds)]()
        if !focus || isFocused, previewPath != nil || cachedMesh != nil || debug && light != nil {
            let bounds = overestimatedBounds.transformed(by: parentTransform)
            if !bounds.isEmpty {
                result.append((self, bounds))
            }
        }
        result += renderedChildren(focus: focus).flatMap {
            $0.renderedGeometriesWithBounds(
                parentTransform: accumulatedTransform,
                focus: focus
            )
        }
        return result
    }

    convenience init(_ scnNode: SCNNode, inheritedOpacity: Double, isCancelled: CancellationHandler) throws {
        let opacity = inheritedOpacity * Double(scnNode.opacity)
        let type: GeometryType
        var transform = Transform.transform(from: scnNode)
        if let scnCamera = scnNode.camera {
            let isOrtho = scnCamera.usesOrthographicProjection
            if isOrtho {
                transform.scale *= scnCamera.orthographicScale
            }
            type = .camera(Camera(
                position: transform.translation,
                orientation: transform.rotation,
                scale: isOrtho ? transform.scale : nil,
                background: nil,
                antialiased: true,
                fov: .degrees(isOrtho ? 0 : Double(scnCamera.fieldOfView)),
                width: nil,
                height: nil
            ))
        } else if let scnLight = scnNode.light {
            let outerAngle = Double(scnLight.spotOuterAngle)
            let innerAngle = Double(scnLight.spotInnerAngle)
            type = .light(Light(
                position: [.ambient, .directional].contains(scnLight.type) ? nil : transform.translation,
                orientation: [.ambient, .omni].contains(scnLight.type) ? nil : transform.rotation,
                color: Color(scnLight.color).withAlphaComponent(scnLight.intensity / 1000),
                spread: .degrees(outerAngle),
                penumbra: outerAngle > 0 ? 1 - max(0, min(1, innerAngle / outerAngle)) : 0,
                shadowOpacity: scnLight.castsShadow ? Color(scnLight.shadowColor).alpha : 0
            ))
        } else if let scnGeometry = scnNode.geometry {
            @Sendable func applyingOpacity(to material: Material) -> Material {
                guard opacity != 1 else { return material }
                var override = Material.default
                override.opacity = .color(Color(white: opacity, alpha: opacity))
                return material.withOverrides(override)
            }
            var mesh = try Mesh(
                scnGeometry,
                materialLookup: { applyingOpacity(to: Material($0) ?? .default) },
                isCancelled: isCancelled
            )
            if opacity != 1 {
                mesh = mesh.replacing(nil, with: applyingOpacity(to: .default))
            }
            type = .mesh(mesh)
        } else {
            type = .group
        }
        try self.init(
            type: type,
            name: scnNode.name,
            transform: transform,
            material: .default,
            smoothing: nil,
            children: scnNode.childNodes.map {
                try Geometry($0, inheritedOpacity: opacity, isCancelled: isCancelled)
            },
            sourceLocation: nil
        )
    }
}

public extension Geometry {
    convenience init(_ scnNode: SCNNode, isCancelled: CancellationHandler = { false }) throws {
        try self.init(scnNode, inheritedOpacity: 1, isCancelled: isCancelled)
    }
}

public extension SCNLight {
    convenience init(_ light: Light) {
        self.init()
        switch (light.hasPosition, light.hasOrientation) {
        case (false, false):
            type = .ambient
        case (false, true):
            type = .directional
        case (true, false):
            type = .omni
        case (true, true):
            type = .spot
        }
        color = OSColor(light.color)
        intensity = CGFloat(light.color.alpha * 1000)
        spotOuterAngle = CGFloat(light.spread.degrees)
        spotInnerAngle = CGFloat(1 - max(0, min(1, light.penumbra))) * spotOuterAngle
        castsShadow = light.shadowOpacity > 0
        shadowColor = OSColor(.black.withAlphaComponent(light.shadowOpacity))
    }
}

private extension Color {
    init(_ scnColor: Any) {
        switch scnColor {
        case let color as OSColor:
            self.init(color)
        case let color as CGColor:
            self.init(color)
        default:
            self = .white
        }
    }
}

#endif
