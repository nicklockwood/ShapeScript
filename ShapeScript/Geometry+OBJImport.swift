//
//  Geometry+OBJImport.swift
//  ShapeScript
//
//  Copyright © 2026 Nick Lockwood. All rights reserved.
//

import Euclid
import Foundation

extension Geometry {
    /// Preserve OBJ object/group boundaries that platform mesh loaders may merge.
    static func namedOBJ(
        _ source: String,
        materials: @autoclosure () throws -> [String: Material],
        isCancelled: CancellationHandler
    ) throws -> Geometry? {
        let sourceLines = source.components(separatedBy: .newlines)
        let materials = try materials()
        final class Node {
            var name: String?
            var children = [Node]()
            var meshes = [Mesh]()

            init(_ name: String? = nil) { self.name = name }

            func geometry() -> Geometry? {
                let children = children.compactMap { $0.geometry() }
                guard !meshes.isEmpty || !children.isEmpty else { return nil }
                return Geometry(
                    type: meshes.isEmpty ? .group : .mesh(Mesh.merge(meshes)),
                    name: name, transform: .identity, material: .default, smoothing: nil,
                    children: children, sourceLocation: nil
                )
            }
        }
        let root = Node()
        var object = root
        var group = root
        var vertices = [[String]](repeating: [], count: 3)
        var indices = [[Int: Int]](repeating: [:], count: 3)
        var lines = [String]()
        var material: Material?
        func flush() throws {
            guard !lines.isEmpty else { return }
            if let mesh = try Mesh(objString: lines.joined(separator: "\n"), isCancelled: isCancelled),
               !mesh.isEmpty
            {
                group.meshes.append(mesh.replacing(nil, with: material))
            }
            lines.removeAll(keepingCapacity: true)
            indices = [[Int: Int]](repeating: [:], count: 3)
        }
        outer: for line in sourceLines {
            if isCancelled() { throw CancellationError() }
            let parts = line
                .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .split(whereSeparator: \.isWhitespace)
            guard let command = parts.first else { continue }
            let name = parts.dropFirst().joined(separator: " ")
            switch command {
            case "v", "vt", "vn":
                let kind = command == "v" ? 0 : command == "vt" ? 1 : 2
                vertices[kind].append(parts.joined(separator: " "))
            case "o":
                try flush()
                object = Node(name.isEmpty ? nil : name)
                root.children.append(object)
                group = object
            case "g":
                try flush()
                if name.isEmpty || name == "off" {
                    group = object
                } else if let existing = object.children.first(where: { $0.name == name }) {
                    group = existing
                } else {
                    group = Node(name)
                    object.children.append(group)
                }
            case "usemtl":
                try flush()
                material = materials[name]
            case "f":
                var face = [String]()
                for vertex in parts.dropFirst() {
                    if face.count.isMultiple(of: 1024), isCancelled() { throw CancellationError() }
                    let components = vertex.split(separator: "/", omittingEmptySubsequences: false)
                    var remapped = [String]()
                    for (kind, component) in components.prefix(3).enumerated() {
                        guard let raw = Int(component), raw != 0 else {
                            if kind == 0 { continue outer }
                            remapped.append("")
                            continue
                        }
                        let index = raw > 0 ? raw - 1 : vertices[kind].count + raw
                        guard vertices[kind].indices.contains(index) else {
                            if kind == 0 { continue outer }
                            remapped.append("0")
                            continue
                        }
                        if indices[kind][index] == nil {
                            indices[kind][index] = indices[kind].count + 1
                            lines.append(vertices[kind][index])
                        }
                        remapped.append(String(indices[kind][index] ?? 0))
                    }
                    face.append(remapped.joined(separator: "/"))
                }
                lines.append("f " + face.joined(separator: " "))
            default:
                break
            }
        }
        try flush()
        return root.geometry()
    }
}

extension [String: Material] {
    /// Keep numeric MTL diffuse colors in sRGB instead of accepting platform shading conversions.
    mutating func restoreOBJColors(from source: String) throws {
        var name: String?
        var tints = [String: Color]()
        for line in source.components(separatedBy: .newlines) {
            let parts = line
                .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .split(whereSeparator: \.isWhitespace)
            guard let command = parts.first else { continue }
            if command == "newmtl" {
                name = parts.dropFirst().joined(separator: " ")
                continue
            }
            guard let name, command == "Kd" else { continue }
            let values = parts.dropFirst().compactMap { Double($0) }
            guard values.count == parts.count - 1, values.count == 1 || values.count == 3,
                  values.allSatisfy(\.isFinite) else { continue }
            tints[name] = Color(
                red: values[0],
                green: values.count == 1 ? values[0] : values[1],
                blue: values.count == 1 ? values[0] : values[2]
            )
        }
        for (name, tint) in tints {
            var material = self[name] ?? .default
            if let texture = material.texture {
                material.albedo = try .texture(texture.tinted(by: tint))
            } else {
                material.albedo = .color(tint.withAlphaComponent(material.color?.alpha ?? 1))
            }
            self[name] = material
        }
    }
}
