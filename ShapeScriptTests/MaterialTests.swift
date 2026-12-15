//
//  MaterialTests.swift
//  ShapeScriptTests
//
//  Created by Nick Lockwood on 12/10/2026.
//  Copyright © 2026 Nick Lockwood. All rights reserved.
//

@testable import ShapeScript
import Euclid
import XCTest

#if canImport(SceneKit)
import ImageIO
import SceneKit
import SceneKit.ModelIO
#endif

final class MaterialTests: XCTestCase {
    func testWrapModeRoundTrip() throws {
        let decoder = JSONDecoder()
        let legacy = try decoder.decode(Material.self, from: Data("{}".utf8))
        XCTAssertNil(legacy.wrapMode)
        var material = legacy
        material.wrapMode = .box
        let data = try JSONEncoder().encode(material)
        XCTAssertEqual(try decoder.decode(Material.self, from: data), material)
    }

    func testEmbeddedTexturesHaveContentIdentity() {
        let first = Texture.data(Data([1, 2, 3]))
        let same = Texture.data(Data([1, 2, 3]))
        let second = Texture.data(Data([3, 2, 1]))
        XCTAssertEqual(first, same)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(Set([first, same, second]).count, 2)
        XCTAssertEqual(first.withIntensity(0.5), same.withIntensity(0.5))
        XCTAssertNotEqual(first, first.withIntensity(0.5))
        var left = Material.default
        left.albedo = .texture(first)
        var right = Material.default
        right.albedo = .texture(second)
        XCTAssertEqual(Set([left, right]).count, 2)
    }

    func testTextureCacheEncodingPreservesIdentityWithoutImagePayload() throws {
        let textures = [
            Texture.data(Data(repeating: 17, count: 10000)),
            Texture.data(Data(repeating: 23, count: 10000)),
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(textures)
        XCTAssertLessThan(data.count, 512)
        let decoded = try JSONDecoder().decode([Texture].self, from: data)
        XCTAssertEqual(decoded, textures)
        XCTAssertEqual(Set(decoded).count, 2)
        XCTAssertTrue(decoded.allSatisfy(\.data.isEmpty))
        XCTAssertEqual(try encoder.encode(decoded), data)
        let legacy = try JSONDecoder().decode(Texture.self, from: Data("{\"name\":\"paint.png\",\"intensity\":1}".utf8))
        XCTAssertEqual(legacy.name, "paint.png")
    }

    func testCachedMeshPreservesDistinctEmbeddedMaterials() throws {
        var left = Material.default
        left.albedo = .texture(.data(Data([1, 2, 3])))
        var right = Material.default
        right.albedo = .texture(.data(Data([3, 2, 1])))
        let mesh = Mesh.merge([
            Mesh.cube(material: left).translated(by: [-2, 0, 0]),
            Mesh.cube(material: right).translated(by: [2, 0, 0]),
        ])
        XCTAssertEqual(mesh.materials.count, 2)
        let data = try JSONEncoder().encode(CachedMesh(mesh))
        let decoded = try JSONDecoder().decode(CachedMesh.self, from: data).mesh
        XCTAssertEqual(Set(decoded.materials.compactMap { $0 as? Material }), [left, right])
    }

    func testSameNamedFileTexturesDoNotMergeDifferentContents() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("first.png")
        let second = directory.appendingPathComponent("second.png")
        try Data([1, 2, 3]).write(to: first)
        try Data([3, 2, 1]).write(to: second)
        XCTAssertNotEqual(
            try Texture.file(name: "paint.png", url: first),
            try Texture.file(name: "paint.png", url: second)
        )
    }

    func testRelativeLuminanceAndDataChannelsUseDifferentConventions() {
        let gray = Color(white: 0.5)
        XCTAssertEqual(gray.luminance(over: .black), 0.21404114048223255, accuracy: 1e-12)
        XCTAssertEqual(MaterialProperty.color(gray).averageLuminance, 0.5, accuracy: 1e-12)
        XCTAssertEqual(MaterialProperty.color(gray).averageOpacity, 1)
        XCTAssertEqual(
            gray.withAlphaComponent(0.5).composited(over: .black).red,
            0.3607802138332792,
            accuracy: 1e-12
        )
    }

    func testLuminanceOverOpaqueBackground() {
        let color = Color.red.withAlphaComponent(0.5)
        XCTAssertEqual(color.luminance(over: .blue), (0.2126 + 0.0722) / 2, accuracy: 0.000001)
    }

    func testLuminanceOverTransparentBackground() {
        let color = Color.red.withAlphaComponent(0.5)
        XCTAssertEqual(color.luminance(over: .blue.withAlphaComponent(0)), 0.2126, accuracy: 0.000001)
    }

    func testLuminanceOfTransparentColors() {
        XCTAssertEqual(Color.red.withAlphaComponent(0).luminance(over: .clear), 0)
    }

    func testMaterialLuminanceOverTranslucentBackground() {
        let material = MaterialProperty.color(.red.withAlphaComponent(0.5))
        XCTAssertEqual(
            material.averageLuminance(over: .blue.withAlphaComponent(0.5)),
            (0.2126 * 2 + 0.0722) / 3,
            accuracy: 0.000001
        )
    }

    func testOverridesReplacePaintAlphaAndMultiplySeparateOpacity() {
        var source = Material(color: .red.withAlphaComponent(0.2))
        source.opacity = .color(Color(white: 0.5))
        source.roughness = .color(Color(white: 0.7))
        var override = Material(color: .blue)
        override.opacity = .color(Color(white: 0.25))
        let result = source.withOverrides(override)
        XCTAssertEqual(result.color, .blue)
        XCTAssertEqual(result.opacityPropertyAverageOpacity, 0.125, accuracy: 1e-8)
        XCTAssertEqual(result.roughness, source.roughness)
        override.albedo = nil
        let faded = source.withOverrides(override)
        XCTAssertEqual(faded.color, source.color)
        XCTAssertEqual(faded.averageOpacity, 0.025, accuracy: 1e-8)
        let unchanged = source.withOverrides(.default)
        XCTAssertEqual(unchanged, source)
    }

    func testTextureOverrideReplacesSourcePaintButRetainsSeparateOpacity() {
        var source = Material(color: .red.withAlphaComponent(0.2))
        source.opacity = .color(Color(white: 0.5, alpha: 0.5))
        let texture = Texture.data(Data())
        var override = Material.default
        override.albedo = .texture(texture)
        let result = source.withOverrides(override)
        XCTAssertEqual(result.texture, texture)
        XCTAssertNil(result.color)
        XCTAssertEqual(result.opacity, source.opacity)
    }

    #if canImport(SceneKit)

    func testModelIOImportScalarOpacityTexture() throws {
        let texture = MDLTexture(
            data: Data([64]), topLeftOrigin: true, name: "opacity",
            dimensions: [1, 1], rowStride: 1, channelCount: 1, channelEncoding: .uInt8, isCube: false
        )
        let sampler = MDLTextureSampler()
        sampler.texture = texture
        let source = MDLMaterial(name: "paint", scatteringFunction: MDLScatteringFunction())
        source.setProperty(MDLMaterialProperty(name: "opacity", semantic: .opacity, textureSampler: sampler))
        let material = try XCTUnwrap(Material(source))
        XCTAssertEqual(material.averageOpacity, 64 / 255.0, accuracy: 1 / 255.0)
    }

    func testSceneKitImportModelIOTexture() throws {
        let texture = MDLTexture(
            data: Data([64, 32, 96, 128]), topLeftOrigin: true, name: "texture",
            dimensions: [1, 1], rowStride: 4, channelCount: 4, channelEncoding: .uInt8, isCube: false
        )
        let property = SCNMaterialProperty(contents: texture)
        let imported = try XCTUnwrap(MaterialProperty(property)?.texture)
        XCTAssertEqual(imported.averageOpacity, 128 / 255.0, accuracy: 1e-6)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(imported.data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixels = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(pixels, [64, 32, 96, 128])
    }

    func testSceneKitImportCombinesOpacityFactors() throws {
        let source = SCNMaterial()
        source.diffuse.contents = OSColor(Color.red.withAlphaComponent(0.25))
        source.transparent.contents = OSColor(Color.white.withAlphaComponent(0.5))
        source.transparent.intensity = 0.5
        source.transparency = 0.5
        let material = try XCTUnwrap(Material(source))
        XCTAssertEqual(material.averageOpacity, 0.03125, accuracy: 1e-6)
        XCTAssertEqual(source.transparency, 0.5)
        XCTAssertEqual(source.transparent.intensity, 0.5)
    }

    func testSceneKitImportPreservesScalarTransparencyWithDefaultMask() throws {
        let source = SCNMaterial()
        source.transparency = 0.25
        XCTAssertEqual(try XCTUnwrap(Material(source)).averageOpacity, 0.25, accuracy: 1e-6)
    }

    func testSceneKitImportScalesColorInLinearLightAndDataWithoutGamma() throws {
        let source = SCNMaterial()
        source.diffuse.contents = OSColor.white
        source.diffuse.intensity = 0.5
        source.lightingModel = .physicallyBased
        source.roughness.contents = 0.5
        source.roughness.intensity = 0.5
        let material = try XCTUnwrap(Material(source))
        XCTAssertEqual(try XCTUnwrap(material.color).red, Color(white: 0.5).toSRGB().red, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(material.roughness?.color).red, 0.25, accuracy: 1e-6)
        XCTAssertEqual(material.averageOpacity, 1, accuracy: 1e-6)
    }

    func testSceneKitImportRGBZeroIgnoresAlphaAndInvertsLuminance() throws {
        let source = SCNMaterial()
        source.transparencyMode = .rgbZero
        source.transparent.contents = OSColor.white
        source.transparent.intensity = 0.25
        source.transparency = 0.5
        XCTAssertEqual(try XCTUnwrap(Material(source)).averageOpacity, 0.875, accuracy: 1e-6)
        source.transparent.contents = OSColor(Color(white: 0.5, alpha: 0.1))
        source.transparent.intensity = 1
        XCTAssertEqual(try XCTUnwrap(Material(source)).averageOpacity, 0.75, accuracy: 1e-6)
        source.transparent.contents = OSColor.black
        XCTAssertEqual(try XCTUnwrap(Material(source)).averageOpacity, 1, accuracy: 1e-6)
    }

    func testSceneKitImportTextureMaskUsesExplicitChannel() throws {
        let bytes: [UInt8] = [0, 0, 0, 255, 255, 255, 255, 255]
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let image = try XCTUnwrap(try CGImage(
            width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8,
            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        var grayscaleMask = Material.default
        grayscaleMask.opacity = .texture(.data(data as Data, intensity: 0.25))
        XCTAssertEqual(grayscaleMask.averageOpacity, 0.125, accuracy: 1e-6)
        let source = SCNMaterial()
        source.transparent.contents = image
        source.transparencyMode = .aOne
        XCTAssertEqual(try XCTUnwrap(Material(source)).averageOpacity, 1, accuracy: 1e-6)
        source.transparency = 0.5
        XCTAssertEqual(try XCTUnwrap(Material(source)).averageOpacity, 0.5, accuracy: 1e-6)
        source.transparency = 1
        source.transparencyMode = .rgbZero
        XCTAssertEqual(try XCTUnwrap(Material(source)).averageOpacity, 0.5, accuracy: 1e-6)
    }

    func testSceneKitImportStringTexturePathsAndRGBOnlyDiffuse() throws {
        let provider = try XCTUnwrap(CGDataProvider(data: Data([64, 64, 64, 64]) as CFData))
        let image = try XCTUnwrap(try CGImage(
            width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + " mask.png")
        defer { try? FileManager.default.removeItem(at: url) }
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        for path in [url.path, url.absoluteString] {
            let source = SCNMaterial()
            source.diffuse.contents = path
            source.diffuse.textureComponents = [.red, .green, .blue]
            source.transparent.contents = path
            source.transparent.textureComponents = .alpha
            let material = try XCTUnwrap(Material(source))
            let texture = try XCTUnwrap(material.texture)
            XCTAssertEqual(texture.averageOpacity, 1, accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(texture.averageColor).red, 1, accuracy: 1e-6)
            XCTAssertEqual(material.averageOpacity, 64 / 255.0, accuracy: 1e-6)
            XCTAssertEqual(source.diffuse.textureComponents, [.red, .green, .blue])
        }
    }

    func testModelTexturesUseDocumentResourceResolver() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("mask.png")
        let data = Data([1, 2, 3])
        try data.write(to: url)
        let material = SCNMaterial()
        material.diffuse.contents = "mask.png"
        material.transparent.contents = url
        let node = SCNNode(geometry: SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0))
        node.geometry?.materials = [material]
        let delegate = TestDelegate(directory: directory)
        let context = EvaluationContext(source: "", delegate: delegate)
        try context.resolveTextures(in: node, relativeTo: directory.appendingPathComponent("model.usda"))
        XCTAssertEqual(Set(delegate.imports), [url.path])
        XCTAssertEqual(material.diffuse.contents as? Data, data)
        XCTAssertEqual(material.transparent.contents as? Data, data)
    }

    func testModelTexturePermissionFailureIsNotSilentlyDiscarded() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("mask.png")
        try Data([1, 2, 3]).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        guard !FileManager.default.isReadableFile(atPath: url.path) else {
            throw XCTSkip("This environment can read files without read permission")
        }
        let material = SCNMaterial()
        material.transparent.contents = url.path
        let node = SCNNode(geometry: SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0))
        node.geometry?.materials = [material]
        let context = EvaluationContext(source: "", delegate: nil)
        XCTAssertThrowsError(try context.resolveTextures(
            in: node,
            relativeTo: directory.appendingPathComponent("model.usda")
        )) { error in
            guard case let RuntimeErrorType.fileAccessRestricted(_, parent) = error else {
                return XCTFail("Expected texture access error, got \(error)")
            }
            XCTAssertEqual(parent.path, directory.path)
        }
        XCTAssertEqual(material.transparent.contents as? String, url.path)
    }

    func testSceneKitImportPreservesNodeOpacityWithoutMaterials() throws {
        let node = SCNNode(geometry: SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0))
        node.geometry?.materials = []
        node.opacity = 0.25
        let imported = try Geometry(node)
        guard case let .mesh(mesh) = imported.type else { return XCTFail("Expected mesh") }
        let material = try XCTUnwrap(mesh.polygons.first?.material as? Material)
        XCTAssertEqual(material.averageOpacity, 0.25, accuracy: 1e-6)
    }

    func testSceneKitImportAccumulatesNodeOpacity() throws {
        let root = SCNNode()
        root.opacity = 0.5
        let child = SCNNode(geometry: SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0))
        child.opacity = 0.5
        let material = SCNMaterial()
        material.transparency = 0.5
        child.geometry?.materials = [material]
        root.addChildNode(child)
        let scene = SCNScene()
        scene.rootNode.addChildNode(root)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".scn")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(scene.write(to: url, options: nil, delegate: nil, progressHandler: nil))
        let loaded = try SCNScene(url: url)
        let imported = try Geometry(XCTUnwrap(loaded.rootNode.childNodes.first))
        guard case let .mesh(mesh) = imported.children.first?.type else {
            return XCTFail("Expected imported mesh")
        }
        let result = try XCTUnwrap(mesh.polygons.first?.material as? Material)
        XCTAssertEqual(result.averageOpacity, 0.125, accuracy: 1e-6)
        XCTAssertEqual(child.opacity, 0.5)
        XCTAssertEqual(material.transparency, 0.5)
    }

    func testOnlyColladaVertexColorsAreDecodedBeforeSceneKitConversion() throws {
        for ext in ["dae", "ply", "scn"] {
            let values: [Float] = [0.5, 0.25, 0.75, 0.4]
            let source = SCNGeometrySource(
                data: values.withUnsafeBytes { Data($0) }, semantic: .color,
                vectorCount: 1, usesFloatComponents: true, componentsPerVector: 4,
                bytesPerComponent: 4, dataOffset: 0, dataStride: 16
            )
            let node = SCNNode(geometry: SCNGeometry(sources: [source], elements: []))
            node.prepareImportedVertexColors(fileExtension: ext)
            let result = try XCTUnwrap(node.geometry?.sources(for: .color).first)
            let red = result.data.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
            XCTAssertEqual(Double(red), ext == "dae" ? Color(white: 0.5).toLinear().red : 0.5, accuracy: 1e-6)
            let alpha = result.data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: Float.self) }
            XCTAssertEqual(alpha, 0.4, accuracy: 1e-6)
        }
    }

    func testUSDImportCorrectsMislabelledLinearColorsOnlyForUSD() throws {
        let components: [CGFloat] = [0.2140411405, 0.0508760882, 0.522521554, 0.4]
        for ext in ["usda", "usd", "usdc", "usdz", "scn"] {
            let material = SCNMaterial()
            material.diffuse.contents = try XCTUnwrap(CGColor(
                colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.linearDisplayP3)), components: components
            ))
            let node = SCNNode(geometry: SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0))
            node.geometry?.materials = [material]
            let original = try XCTUnwrap(MaterialProperty(material.diffuse)?.color)
            node.prepareImportedUSDColors(fileExtension: ext)
            let result = try XCTUnwrap(MaterialProperty(material.diffuse)?.color)
            if ext == "scn" { XCTAssertEqual(result, original) }
            else {
                XCTAssertEqual(result.red, 0.5, accuracy: 1e-5)
                XCTAssertEqual(result.green, 0.25, accuracy: 1e-5)
                XCTAssertEqual(result.blue, 0.75, accuracy: 1e-5)
            }
            XCTAssertEqual(result.alpha, 0.4, accuracy: 1e-6)
        }
    }

    #endif
}
