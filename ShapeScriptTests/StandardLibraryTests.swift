//
//  StandardLibraryTests.swift
//  ShapeScriptTests
//
//  Created by Nick Lockwood on 13/04/2022.
//  Copyright © 2022 Nick Lockwood. All rights reserved.
//

@testable import Euclid
@testable import ShapeScript
import XCTest

final class StandardLibraryTests: XCTestCase {
    // MARK: Primitives

    func testIcospherePrimitive() throws {
        let program = try parse("icosphere")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        guard case let .icosphere(subdivisions) = geometry.type else {
            return XCTFail("Expected icosphere geometry, got \(geometry.type)")
        }
        XCTAssertEqual(subdivisions, 2)
        XCTAssertEqual(geometry.mesh()?.polygons.count, Mesh.icosphere(wrapMode: .none).polygons.count)
    }

    func testIcospherePrimitiveHasTextureCoordinates() throws {
        let program = try parse("icosphere")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)

        let mesh = try XCTUnwrap(geometry.mesh())
        XCTAssertEqual(mesh.polygons.count, Mesh.icosphere().polygons.count)
        XCTAssertEqual(mesh.polygons.hasTexcoords, true)
    }

    func testIcospherePrimitiveUsesDetail() throws {
        let expectedSubdivisions = [8: 1, 16: 2, 32: 3, 64: 4]
        for (detail, expected) in expectedSubdivisions {
            let program = try parse("detail \(detail)\nicosphere")
            let context = EvaluationContext(source: program.source, delegate: nil)
            XCTAssertNoThrow(try program.evaluate(in: context))
            let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
            guard case let .icosphere(subdivisions) = geometry.type else {
                return XCTFail("Expected icosphere geometry, got \(geometry.type)")
            }
            XCTAssertEqual(subdivisions, expected)
        }
    }

    func testWrapModeEnumWorksInMaterialBlocks() throws {
        let program = try parse("""
        print textureWrap.cases
        wrapmode ()
        print material.wrapmode.name
        wrapmode "tube"
        print material.wrapmode.name
        define finish material {
            wrapmode textureWrap.box
        }
        print finish.wrapmode
        sphere { material finish }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        try program.evaluate(in: context)
        XCTAssertEqual(delegate.log, ["default", "shrink", "tube", "box", "none", "none", "tube", "box"])
        let sphere = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertEqual(sphere.wrapMode, .box)
        XCTAssertEqual(sphere.mesh(), Mesh.sphere(wrapMode: .box))
    }

    func testWrapModeNoneDisablesCoordinatesWithoutReusingDefaultMeshes() throws {
        let shapes = """
        cube
        cone
        cylinder
        sphere
        icosphere
        lathe {
            path {
                point 0 1
                point 1 0
                point 0 0
            }
        }
        lathe {
            along path {
                point 0 0 0
                point 0 2 0
            }
            path {
                point 0 1
                point 1 0
                point 0 0
            }
        }
        """
        let program = try parse("\(shapes)\nwrapmode none\n\(shapes)")
        let cache = GeometryCache(diskCache: nil)
        let context = EvaluationContext(source: program.source, delegate: nil, geometryCache: cache)
        try program.evaluate(in: context)
        let geometries = context.state.children.compactMap { $0.value as? Geometry }
        XCTAssertEqual(geometries.count, 14)
        for (standard, unwrapped) in zip(geometries.prefix(7), geometries.suffix(7)) {
            let mesh = try XCTUnwrap(standard.mesh())
            let unwrappedMesh = try XCTUnwrap(unwrapped.mesh())
            XCTAssertTrue(mesh.polygons.hasTexcoords)
            XCTAssertFalse(unwrappedMesh.polygons.hasTexcoords, "\(unwrapped.type)")
            XCTAssertEqual(unwrappedMesh.bounds, mesh.bounds)
            XCTAssertNotEqual(standard.cacheKey, unwrapped.cacheKey)
        }
    }

    func testWrapModeMaterialOverrideRebuildsAnExistingMesh() throws {
        let program = try parse("sphere { wrapmode tube }")
        let cache = GeometryCache(diskCache: nil)
        let context = EvaluationContext(source: program.source, delegate: nil, geometryCache: cache)
        try program.evaluate(in: context)
        let sphere = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let original = try XCTUnwrap(sphere.mesh())
        var material = Material.default
        material.wrapMode = .default
        let copy = sphere.with(transform: .identity, material: material, smoothing: nil) { nil }
        XCTAssertEqual(copy.wrapMode, .default)
        XCTAssertNotEqual(copy.mesh(), original)
        XCTAssertEqual(copy.mesh(), Mesh.sphere())
    }

    // MARK: Color

    func testColorInRoot() throws {
        let program = try parse("""
        color 1 0 0
        sphere
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testColorInGroup() throws {
        let program = try parse("""
        group {
            color 1 0 0
            sphere
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testColorInBuilder() throws {
        let program = try parse("""
        extrude {
            color 1 0 0
            square
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testColorInShape() throws {
        let program = try parse("cube { color 1 0 0 }")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testColorInPathShape() throws {
        let program = try parse("circle { color 1 0 0 }")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testColorInPath() throws {
        let program = try parse("""
        path {
            color red
            point 0 1
            color blue
            point 0 -1
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testColorInNestedPath() throws {
        let program = try parse("""
        path {
            path {
                color red
            }
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testClosedNestedPathIsDistinctSubpath() throws {
        let program = try parse("""
        path {
            point -2 0
            point -1 0
            square { position 10 0 }
            point 2 0
            point 3 0
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        try program.evaluate(in: context)

        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let path = try XCTUnwrap(geometry.path())
        XCTAssertEqual(path.subpaths.count, 3)
        XCTAssertEqual(path.subpaths.map(\.isClosed), [false, true, false])
        XCTAssertEqual(path.subpaths[0].points.map(\.position), [
            Vector(-2, 0, 0),
            Vector(-1, 0, 0),
        ])
        XCTAssertEqual(path.subpaths[2].points.map(\.position), [
            Vector(2, 0, 0),
            Vector(3, 0, 0),
        ])
    }

    func testPathFillRuleControlsFillAndExtrusion() throws {
        for (setting, rule, area) in [
            ("", Path.WindingRule.default, 12.0),
            ("fillrule evenOdd", .evenOdd, 12.0),
            ("fillrule windingRule.nonZero", .nonZero, 16.0),
        ] {
            let delegate = TestDelegate()
            let scene = try evaluate(parse("""
            define profile path {
                \(setting)
                square { size 4 }
                square { size 2 }
            }
            define copiedPath path { profile }
            define resetPath path {
                fillrule default
                profile
            }
            print copiedPath.fillrule.name resetPath.fillrule.name
            fill copiedPath
            extrude copiedPath
            """), delegate: delegate)

            XCTAssertEqual(delegate.log, [rule.rawValue, "default"], setting)
            XCTAssertEqual(scene.children.count, 2, setting)
            let fill = try XCTUnwrap(scene.children.first?.mesh())
            let extrusion = try XCTUnwrap(scene.children.last?.mesh())
            XCTAssertEqual(fill.surfaceArea, 2 * area, accuracy: 1e-8, setting)
            XCTAssertEqual(extrusion.signedVolume, area, accuracy: 1e-8, setting)
            XCTAssertTrue(extrusion.isWatertight, setting)
        }
    }

    func testOpenNestedPathIsAddedToCurrentPath() throws {
        let program = try parse("""
        path {
            point 0 0
            path {
                point 1 0
                point 2 0
            }
            point 3 0
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        try program.evaluate(in: context)

        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let path = try XCTUnwrap(geometry.path())
        XCTAssertEqual(path.subpaths.count, 1)
        XCTAssertFalse(path.isClosed)
        XCTAssertEqual(path.points.map(\.position), [
            Vector(0, 0, 0),
            Vector(1, 0, 0),
            Vector(2, 0, 0),
            Vector(3, 0, 0),
        ])
    }

    func testSingleOpenNestedPathDoesNotCreateTrailingSubpath() throws {
        let program = try parse("""
        define nestedPath path {
            point 0 0
            point 1 0
        }

        path {
            nestedPath
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        try program.evaluate(in: context)

        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let path = try XCTUnwrap(geometry.path())
        XCTAssertEqual(path.subpaths.count, 1)
        XCTAssertFalse(path.isClosed)
        XCTAssertEqual(path.points.map(\.position), [
            Vector(0, 0, 0),
            Vector(1, 0, 0),
        ])
    }

    func testExtrudeAlongSingleOpenNestedPathBuildsMesh() throws {
        let scene = try evaluate(parse("""
        define nestedPath path {
            point 0 0 -0.5
            point 0 0 0.5
        }

        extrude {
            square
            along path {
                nestedPath
            }
        }
        """), delegate: nil)
        XCTAssertTrue(scene.build { false })

        let geometry = try XCTUnwrap(scene.children.first)
        let mesh = geometry.flattened()
        XCTAssertFalse(mesh.isEmpty)
        XCTAssertFalse(mesh.bounds.isEmpty)
    }

    func testColorInSVGPath() throws {
        let program = try parse("""
        svgpath {
            color red
            "M150 0 L75 200 225 200 Z"
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testColorInText() throws {
        let program = try parse("""
        text {
            color 1 0 0
            "Hello"
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testColorInBlock() throws {
        let program = try parse("""
        define foo {
            color 1 0 0
            cone
        }
        foo
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertEqual(geometry.material.color, .red)
    }

    func testColorInBlockCall() throws {
        let program = try parse("""
        define foo {
            cone
        }
        foo {
            color 1 0 0
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertEqual(geometry.material.color, .red)
    }

    // MARK: Texture

    func testTextureInRoot() throws {
        let program = try parse("""
        texture "Stars1.jpg"
        sphere
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testTextureInGroup() throws {
        let program = try parse("""
        group {
            texture "Stars1.jpg"
            sphere
        }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testTextureInBuilder() throws {
        let program = try parse("""
        extrude {
            texture "Stars1.jpg"
            square
        }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testTextureInShape() throws {
        let program = try parse("""
        cube { texture "Stars1.jpg" }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testTextureInPathShape() throws {
        let program = try parse("""
        circle { texture "Stars1.jpg" }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("texture", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testTextureInPath() throws {
        let program = try parse("""
        path {
            texture "Stars1.jpg"
            point 0 1
            point 0 -1
        }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("texture", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testTextureInNestedPath() throws {
        let program = try parse("""
        path {
            path {
                texture "Stars1.jpg"
            }
        }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("texture", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testTextureInSVGPath() throws {
        let program = try parse("""
        svgpath {
            texture "Stars1.jpg"
            "M150 0 L75 200 225 200 Z"
        }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("texture", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testTextureInText() throws {
        let program = try parse("""
        text {
            texture "Stars1.jpg"
            "Hello"
        }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("texture", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testTextureInBlock() throws {
        let program = try parse("""
        define foo {
            texture "Stars1.jpg"
            cone
        }
        foo
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testTextureInBlockCall() throws {
        let program = try parse("""
        define foo {
            cone
        }
        foo {
            texture "Stars1.jpg"
        }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testEmptyTexture() throws {
        let program = try parse("""
        print texture
        texture ""
        print texture
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, ["", ""])
    }

    func testClearTextureAndNormals() throws {
        let scene = try evaluate(parse("""
        texture checkerboard
        normals checkerboard
        cube { texture none }
        sphere { normals none }
        cone {
            texture ""
            normals ""
        }
        cylinder
        """), delegate: nil)

        XCTAssertEqual(scene.children.map(\.material.texture), [nil, .checkerboard, nil, .checkerboard])
        XCTAssertEqual(scene.children.map(\.material.normals), [.checkerboard, nil, nil, .checkerboard])
    }

    // MARK: Detail

    func testDetailInRoot() throws {
        let program = try parse("""
        detail 8
        sphere
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testDetailInGroup() throws {
        let program = try parse("""
        group {
            detail 8
            sphere
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testDetailInBuilder() throws {
        let program = try parse("""
        extrude {
            detail 8
            square
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testDetailInShape() throws {
        let program = try parse("cube { detail 8 }")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testDetailInPathShape() throws {
        let program = try parse("circle { detail 8 }")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testDetailInPath() throws {
        let program = try parse("""
        path {
            detail 8
            point 0 1
            point 0 -1
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testDetailInNestedPath() throws {
        let program = try parse("""
        path {
            path {
                detail 8
            }
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testDetailInSVGPath() throws {
        let program = try parse("""
        svgpath {
            detail 4
            "M150 0 L75 200 225 200 Z"
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testDetailInText() throws {
        let program = try parse("""
        text {
            detail 4
            "Hello"
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testTextWrapWidthTreatsNoneAndInfinityAsOmitted() throws {
        let scene = try evaluate(parse("""
        text "Hello, World!"
        text {
            wrapwidth none
            "Hello, World!"
        }
        text {
            wrapwidth infinity
            "Hello, World!"
        }
        text {
            wrapwidth 3
            "Hello, World!"
        }
        text {
            wrapwidth 0
            "Hello, World!"
        }
        """), delegate: nil)

        let paths = scene.children.compactMap { geometry -> TextPath? in
            guard case let .text(path) = geometry.type else { return nil }
            return path
        }
        let unwrapped = try XCTUnwrap(paths.first)
        XCTAssertEqual(paths.map(\.wrapWidth), [nil, nil, nil, 3, 0])
        XCTAssertEqual(Array(paths.prefix(3)), [unwrapped, unwrapped, unwrapped])
    }

    func testDetailInBlock() throws {
        let program = try parse("""
        define foo {
            detail 8
            cone
        }
        foo
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testDetailInBlockCall() throws {
        let program = try parse("""
        define foo {
            cone
        }
        foo {
            detail 8
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    // MARK: Smoothing

    func testSmoothingInRoot() throws {
        let program = try parse("""
        smoothing 0
        sphere
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testSmoothingInGroup() throws {
        let program = try parse("""
        group {
            smoothing 0
            sphere
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testSmoothingInBuilder() throws {
        let program = try parse("""
        extrude {
            smoothing 0.5
            circle
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testSmoothingInShape() throws {
        let program = try parse("cube { smoothing 0 }")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testSmoothingNoneMatchesZero() throws {
        let scene = try evaluate(parse("""
        smoothing 0.5
        sphere { smoothing none }
        sphere { smoothing 0 }
        sphere
        """), delegate: nil)

        XCTAssertEqual(scene.children.map(\.smoothing), [.zero, .zero, .halfPi])
        let flat = try XCTUnwrap(scene.children.first?.mesh())
        let zero = try XCTUnwrap(scene.children.dropFirst().first?.mesh())
        let inherited = try XCTUnwrap(scene.children.last?.mesh())
        XCTAssertEqual(flat, zero)
        XCTAssertNotEqual(flat, inherited)
    }

    func testSmoothingInPathShape() throws {
        let program = try parse("circle { smoothing 0 }")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("smoothing", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testSmoothingInPath() throws {
        let program = try parse("""
        path {
            smoothing 8
            point 0 1
            point 0 -1
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("smoothing", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testSmoothingInNestedPath() throws {
        let program = try parse("""
        path {
            path {
                smoothing 0
            }
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("smoothing", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testSmoothingInSVGPath() throws {
        let program = try parse("""
        svgpath {
            smoothing 0
            "M150 0 L75 200 225 200 Z"
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("smoothing", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testSmoothingInText() throws {
        let program = try parse("""
        text {
            smoothing 0
            "Hello"
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("smoothing", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testSmoothingInBlock() throws {
        let program = try parse("""
        define foo {
            smoothing 0
            cone
        }
        foo
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testSmoothingInBlockCall() throws {
        let program = try parse("""
        define foo {
            cone
        }
        foo {
            smoothing 0
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    // MARK: Miter Limit

    func testMiterLimitInRoot() throws {
        let program = try parse("""
        miterLimit 1
        miterLimit ()
        extrude square
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testMiterLimitInGroup() throws {
        let program = try parse("""
        group {
            miterLimit 1
            extrude square
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testMiterLimitInMesh() throws {
        let program = try parse("""
        mesh {
            miterLimit 1
            extrude square
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testMiterLimitInExtrude() throws {
        let program = try parse("""
        extrude {
            miterLimit 1
            miterLimit ()
            square
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testPrintMiterLimit() throws {
        let program = try parse("print miterLimit")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testMiterLimitInShape() throws {
        let program = try parse("cube { miterLimit 1 }")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("miterLimit", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testMiterLimitInPathShape() throws {
        let program = try parse("circle { miterLimit 1 }")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("miterLimit", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testMiterLimitInPath() throws {
        let program = try parse("""
        path {
            miterLimit 1
            point 0 1
            point 0 -1
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("miterLimit", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testMiterLimitInLathe() throws {
        let program = try parse("""
        lathe {
            miterLimit 1
            miterLimit ()
            square
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testMiterLimitInBuilder() throws {
        let program = try parse("""
        fill {
            miterLimit 1
            square
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("miterLimit", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    // MARK: Font

    func testFontInRoot() throws {
        let program = try parse("""
        font "Helvetica"
        text "Hello"
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testFontInGroup() throws {
        let program = try parse("""
        group {
            font "Helvetica"
            text "Hello"
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testFontInBuilder() throws {
        let program = try parse("""
        extrude {
            font "Helvetica"
            text "Hello"
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testFontInShape() throws {
        let program = try parse("""
        cube { font "Helvetica" }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("font", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testFontInPathShape() throws {
        let program = try parse("""
        circle { font "Helvetica" }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("font", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testFontInPath() throws {
        let program = try parse("""
        path {
            font "Helvetica"
            text "Hello"
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testFontInNestedPath() throws {
        let program = try parse("""
        path {
            path {
                font "Helvetica"
                text "Hello"
            }
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testFontInSVGPath() throws {
        let program = try parse("""
        svgpath {
            font "Helvetica"
            "M150 0 L75 200 225 200 Z"
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("font", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testMissingMoveInSVGPath() throws {
        let program = try parse("""
        svgpath {
            "M 80 80 A 45 45, 0, 0, 0, 125 125 L 125 80 Z"
            "A 45 45, 0, 1, 0, 275 125 L 275 80 Z"
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testFontInText() throws {
        let program = try parse("""
        text {
            font "Helvetica"
            "Hello"
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testFontReturnsFullName() throws {
        let program = try parse("""
        font "Times"
        print font
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        #if os(iOS) || os(tvOS) || os(visionOS)
        XCTAssertEqual(delegate.log, ["Times New Roman"])
        #elseif os(macOS)
        XCTAssertEqual(delegate.log, ["Times Roman"])
        #else
        XCTAssertEqual(delegate.log, ["Times"])
        #endif
    }

    func testFontNameMember() throws {
        let program = try parse("""
        font "Arial"
        print font.name
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, ["Arial"])
    }

    #if canImport(CoreText)

    func testFontStyleModifiersAndNamesAreCaseInsensitive() throws {
        let program = try parse("""
        font "hELvETiCa iTaLiC bOlD"
        print font.name
        font "HELVETICA-BOLDOBLIQUE"
        print font.name
        """)
        let delegate = TestDelegate()
        let scene = try evaluate(program, delegate: delegate)
        XCTAssertEqual(delegate.log, ["Helvetica Bold Oblique", "Helvetica Bold Oblique"])
        XCTAssertTrue(scene.warnings.isEmpty)
    }

    func testGenericFontFamiliesAndFallbacks() throws {
        for (request, expected) in [
            ("MoNoSpAcE", "Courier"),
            ("sans-serif", "Helvetica"),
            ("serif", "Times"),
            ("MissingShapeScriptFont, monospace bold", "Courier-Bold"),
            ("MissingShapeScriptFont, 'sans-serif' oblique, serif", "Helvetica-Oblique"),
            ("serif, monospace", "Times"),
        ] {
            let program = try parse("""
            font "\(request)"
            print font.name
            font "\(expected)"
            print font.name
            """)
            let delegate = TestDelegate()
            let scene = try evaluate(program, delegate: delegate)
            XCTAssertEqual(delegate.log.count, 2, request)
            XCTAssertEqual(delegate.log.first, delegate.log.last, request)
            XCTAssertTrue(scene.warnings.isEmpty, request)
        }
    }

    func testFontStyleModifierUsesTheCurrentTextFont() throws {
        let delegate = TestDelegate()
        let scene = try evaluate(parse("""
        font "Courier"
        text {
            font "Helvetica italic"
            text "Hello "
            text {
                font "BOLD"
                print font.name
                "World"
            }
            text "!"
        }
        """), delegate: delegate)
        let geometry = try XCTUnwrap(scene.children.first)
        guard case let .text(text) = geometry.type else {
            return XCTFail("Expected text geometry")
        }
        XCTAssertEqual(text.text.map(\.font), ["Helvetica Oblique", "Helvetica Bold Oblique", "Helvetica Oblique"])
        XCTAssertEqual(delegate.log, ["Helvetica Bold Oblique"])
        XCTAssertTrue(scene.warnings.isEmpty)
    }

    func testFontStyleResetPreservesTheCurrentFamily() throws {
        for (style, expected) in [
            ("normal", "Helvetica"),
            ("ReGuLaR", "Helvetica"),
            ("normal italic", "Helvetica Oblique"),
            ("regular bold", "Helvetica Bold"),
            ("bold normal", "Helvetica"),
        ] {
            let scene = try evaluate(parse("""
            font "Courier"
            text {
                font "Helvetica bold italic"
                text {
                    font "\(style)"
                    "Hello"
                }
                text " World"
            }
            """), delegate: nil)
            guard case let .text(text) = scene.children.first?.type else {
                return XCTFail("Expected text geometry")
            }
            XCTAssertEqual(text.text.map(\.font), [expected, "Helvetica Bold Oblique"], style)
            XCTAssertTrue(scene.warnings.isEmpty, style)
        }
    }

    func testDefaultFontResetsFamilyAndStyle() throws {
        let delegate = TestDelegate()
        let scene = try evaluate(parse("""
        print font.name
        font "italic"
        print font.name
        font "monospace bold"
        font "DeFaUlT"
        print font.name
        font "monospace bold"
        font "default italic"
        print font.name
        """), delegate: delegate)
        XCTAssertEqual(delegate.log.count, 4)
        XCTAssertEqual(delegate.log.prefix(2), delegate.log.suffix(2))
        XCTAssertTrue(scene.warnings.isEmpty)
    }

    func testUnavailableFontStyleKeepsTheImportedFace() throws {
        let program = try parse("""
        font "EdgeOfTheGalaxyRegular-OVEa6.otf bold"
        print font.name
        font "edge of the galaxy regular"
        print font.name
        """)
        let delegate = TestDelegate()
        let scene = try evaluate(program, delegate: delegate)
        XCTAssertEqual(delegate.log, ["Edge of the Galaxy Regular", "Edge of the Galaxy Regular"])
        XCTAssertEqual(scene.warnings, ["Font 'Edge of the Galaxy Regular' does not support style 'bold' on line 1."])
    }

    #endif

    func testLoadSameFontFileTwice() throws {
        #if canImport(CoreGraphics)
        let program = try parse("""
        font "EdgeOfTheGalaxyRegular-OVEa6.otf"
        print font
        font "Arial"
        print font
        font "EdgeOfTheGalaxyRegular-OVEa6.otf"
        print font
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(context.state.font, "Edge of the Galaxy Regular")
        XCTAssertEqual(delegate.log, ["Edge of the Galaxy Regular", "Arial", "Edge of the Galaxy Regular"])
        #endif
    }

    func testSetFontWithNameAfterLoadingFromFile() throws {
        #if canImport(CoreGraphics)
        let program = try parse("""
        font "EdgeOfTheGalaxyRegular-OVEa6.otf"
        print font
        font "Arial"
        print font
        font "Edge of the Galaxy Regular"
        print font
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(context.state.font, "Edge of the Galaxy Regular")
        XCTAssertEqual(delegate.log, ["Edge of the Galaxy Regular", "Arial", "Edge of the Galaxy Regular"])
        #endif
    }

    func testFontInBlock() throws {
        let program = try parse("""
        define foo {
            font "Arial"
            print font
        }
        foo
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, ["Arial"])
    }

    func testFontInBlockCallScope() throws {
        let program = try parse("""
        define foo {
            print font
        }
        group {
            font "Arial"
            foo
        }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, ["Arial"])
    }

    func testFontInBlockCall() throws {
        let program = try parse("""
        define foo {
            print font
        }
        foo {
            font "Arial"
        }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, ["Arial"])
    }

    // MARK: Strings

    func testSplit() throws {
        let program = try parse("""
        define foo "hello world"
        define bar split foo " "
        print bar.first
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, ["hello"])
    }

    func testSplit2() throws {
        let program = try parse("""
        define foo split "hello world" " "
        print foo.second
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, ["world"])
    }

    func testJoin() throws {
        let program = try parse("""
        define foo "hello" "world"
        print join foo ", "
        print join(foo)
        print join foo
        print join foo none
        print join foo ""
        define nested (1 2) "suffix"
        print join(nested)
        print join nested "|"
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, [
            "hello, world",
            "helloworld", "helloworld", "helloworld", "helloworld",
            "1 2suffix", "1 2|suffix",
        ])
    }

    func testTrim() throws {
        let program = try parse("""
        define foo "  hello world\\n"
        print trim foo
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, ["hello world"])
    }

    func testNonFiniteNumbersCanBePrintedAndUsedInFunctions() throws {
        let program = try parse("""
        option reportLimit 0
        define positive infinity
        define negative -positive
        define identity(value) { value }
        define infinite() { 1 / 0 }
        define report {
            option limit 0
            print limit
        }
        print positive negative
        print identity(positive)
        print min(positive 42)
        print max(negative 42)
        print infinite() > 0
        print reportLimit
        report { limit negative }
        print 0 / 0
        """)
        let delegate = TestDelegate()
        _ = try evaluate(program, options: ["reportLimit": Double.infinity], delegate: delegate)
        let infinity = Double.infinity
        XCTAssertEqual(
            Array(delegate.log.dropLast()),
            [infinity, -infinity, infinity, 42, 42, true, infinity, -infinity]
        )
        XCTAssertTrue(try XCTUnwrap((delegate.log.last ?? nil) as? Double).isNaN)
    }

    func testNonFiniteNumbersAreRejectedByGeometryAndIndexing() throws {
        for (source, argument) in [
            ("sphere { size 1 / 0 }", "1 / 0"),
            ("translate 0 (1 / 0)", "0 (1 / 0)"),
            ("rotate (1 / 0) 0 1 0", "(1 / 0) 0 1 0"),
            ("rotate 0.5 0 (1 / 0) 0", "0.5 0 (1 / 0) 0"),
            ("sphere { orientation 1 / 0 }", "1 / 0"),
            ("sphere { orientation { yaw 1 / 0 } }", "1 / 0"),
            ("camera { width 1 / 0 }", "1 / 0"),
            ("inset circle (1 / 0)", "(1 / 0)"),
            ("path (1 / 0)", "1 / 0"),
            ("print (1 to (1 / 0))", "(1 / 0)"),
            ("define numbers (1 2)\nprint numbers[1 / 0]", "1 / 0"),
        ] {
            let range = try XCTUnwrap(source.range(of: argument))
            XCTAssertThrowsError(try evaluate(parse(source), delegate: nil), source) { error in
                XCTAssertEqual(error as? RuntimeError, RuntimeError(.nonFiniteValue, at: range), source)
            }
        }
    }

    func testMiterLimitAndWrapWidthRejectNegativeValuesAndNaN() throws {
        for argument in ["-1", "-infinity", "(0 / 0)"] {
            for (source, subject) in [
                ("miterLimit \(argument)", "Miter limit"),
                ("text { wrapwidth \(argument) }", "Wrap width"),
            ] {
                let range = try XCTUnwrap(source.range(of: argument))
                XCTAssertThrowsError(try evaluate(parse(source), delegate: nil), source) { error in
                    let expected = RuntimeError(.custom("\(subject) must be non-negative"), at: range)
                    XCTAssertEqual(error as? RuntimeError, expected, source)
                }
            }
        }
    }

    func testColorAndTextureOperationsRejectNonFiniteValues() throws {
        for source in [
            "light { color (1 / 0) 1 }",
            "cube { color { red 1 / 0 } }",
            "camera { background red (1 / 0) }",
            "cube { opacity 1 / 0 }",
            "print (checkerboard / 0)",
            "print hsb(0 pow(10 308) pow(10 308))",
        ] {
            XCTAssertThrowsError(try evaluate(parse(source), delegate: nil), source) { error in
                XCTAssertEqual((error as? RuntimeError)?.type, .nonFiniteValue, source)
            }
        }
    }

    func testOpacityReadUnderTransparentParentIsFinite() throws {
        let program = try parse("""
        group {
            opacity 0
            cube {
                print opacity
                opacity checkerboard
                print opacity.intensity
            }
        }
        """)
        let delegate = TestDelegate()
        _ = try evaluate(program, delegate: delegate)
        XCTAssertEqual(delegate.log, [0, 0])
    }

    // MARK: Paths

    func testPathWithCoincidentPoints() throws {
        let program = try parse("""
        path {
            point 0 0
            point 0 0
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
    }

    func testPathWithNonFinitePoint() throws {
        let source = """
        path {
            point 0 / 0
            point 1
        }
        """
        let range = try XCTUnwrap(source.range(of: "0 / 0"))
        let program = try parse(source)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            XCTAssertEqual(error as? RuntimeError, RuntimeError(.nonFiniteValue, at: range))
        }
    }

    func testPathWithInfinitePoint() throws {
        let source = """
        path {
            point 1 / 0
            point 1
        }
        """
        let range = try XCTUnwrap(source.range(of: "1 / 0"))
        let program = try parse(source)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            XCTAssertEqual(error as? RuntimeError, RuntimeError(.nonFiniteValue, at: range))
        }
    }

    func testArcWithNonFiniteAngle() throws {
        let source = "arc { angle 0 / 0 }"
        let range = try XCTUnwrap(source.range(of: "0 / 0"))
        let program = try parse(source)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            XCTAssertEqual(error as? RuntimeError, RuntimeError(.nonFiniteValue, at: range))
        }
    }

    func testArcWithSectorAngleCalculatedFromCircumference() throws {
        let program = try parse("""
        define radius 70
        define lumpWidth 20
        define circumference radius * 2 * pi
        define numSectors circumference / lumpWidth
        define sectorAngleInDegrees (360 / numSectors)
        define sectorAngleInHalfTurns (sectorAngleInDegrees / 180)

        path {
            arc {
                orientation sectorAngleInHalfTurns / 2
                angle (2 - sectorAngleInHalfTurns)
            }
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        try program.evaluate(in: context)

        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let path = try XCTUnwrap(geometry.path())
        XCTAssertGreaterThan(path.points.count, 2)
        XCTAssertFalse(path.isClosed)
    }

    func testArcDetailIsScaledByAngle() throws {
        func pathFor(_ body: String) throws -> Path {
            let program = try parse("""
            detail 16
            \(body)
            """)
            let context = EvaluationContext(source: program.source, delegate: nil)
            try program.evaluate(in: context)

            let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
            return try XCTUnwrap(geometry.path())
        }

        XCTAssertEqual(try pathFor("arc { angle 2 }").points.count - 1, 16)
        XCTAssertEqual(try pathFor("arc { angle 0.5 }").points.count - 1, 4)

        let nestedPath = try pathFor("""
        path {
            arc { angle 0.5 }
        }
        """)
        let nestedArc = try XCTUnwrap(nestedPath.subpaths.first { $0.points.count > 1 })
        XCTAssertEqual(nestedArc.points.count - 1, 4)
    }

    func testNestedArcPreservesCurvedPoints() throws {
        let program = try parse("""
        detail 16
        path {
            point -1 0
            arc { angle 0.5 }
            point 1 0
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        try program.evaluate(in: context)

        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let path = try XCTUnwrap(geometry.path())
        XCTAssertEqual(path.points.map(\.isCurved), [
            false, true, true, true, true, true, false,
        ])
    }

    func testNestedOpenArcsCanClosePath() throws {
        let program = try parse("""
        path {
            arc {
                orientation -0.5 -0.5 0
                angle 0.5
            }
            point 0.5 0 -0.5
            point 0.5 0 -1
            arc {
                size 2
                orientation 1.0 0.0 0.5
                angle 0.5
            }
            point -0.5 0 0
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        try program.evaluate(in: context)

        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let path = try XCTUnwrap(geometry.path())
        XCTAssertTrue(path.isClosed)
        XCTAssertEqual(path.subpaths.count, 1)
        XCTAssertEqual(path.points.first?.position, path.points.last?.position)
        XCTAssertEqual(path.points.map(\.isCurved), [
            false, true, true, true, true, false, false,
            true, true, true, true, true, false,
        ])
    }

    func testShapeWithNonFinitePosition() throws {
        let source = "sphere { position 0 / 0 }"
        let range = try XCTUnwrap(source.range(of: "0 / 0"))
        let program = try parse(source)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            XCTAssertEqual(error as? RuntimeError, RuntimeError(.nonFiniteValue, at: range))
        }
    }

    // MARK: Polygons

    func testPrintPolygonPath() throws {
        let program = try parse("""
        print polygon { sides 4 }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, [Path.polygon(sides: 4)])
    }

    func testPrintPolygonFace() throws {
        let program = try parse("""
        print polygon {
            point 0
            point 1 0
            point 1 1
        }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertNotNil(delegate.log.first as? Euclid.Polygon)
        XCTAssertEqual(delegate.log.logDescription, "polygon { points 3 }")
    }

    func testPrintDefaultPolygon() throws {
        let program = try parse("""
        print polygon
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, [Path.polygon(sides: 5)])
        XCTAssertEqual(delegate.log.logDescription, "path { points 6 }")
    }

    func testPolygonWithoutArguments() throws {
        let program = try parse("polygon")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssert(context.state.children.first?.value is Geometry)
    }

    func testPrintAmbiguousPolygon() throws {
        let program = try parse("""
        print polygon {
            sides 2
            point 0
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case let .custom(message, _)? = error?.type else {
                XCTFail()
                return
            }
            XCTAssert(message.contains("points") && message.contains("sides"))
        }
    }

    func testDefinePolygonPath() throws {
        let program = try parse("""
        define foo polygon { sides 4 }
        print foo
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, [Path.polygon(sides: 4)])
    }

    func testDefinePolygonFace() throws {
        let program = try parse("""
        define foo polygon {
            point 0
            point 1 0
            point 1 1
        }
        print foo
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertNotNil(delegate.log.first as? Euclid.Polygon)
    }

    func testPolygonPathPosition() throws {
        let program = try parse("""
        print polygon {
            position 1 0 0
            sides 4
        }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, [Path.polygon(sides: 4).translated(by: Vector(1, 0, 0))])
    }

    func testPolygonFacePosition() throws {
        let program = try parse("""
        print polygon {
            position 1 0 0
            point 0
            point 1 0
            point 1 1
        }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertNotNil(delegate.log.first as? Euclid.Polygon)
    }

    func testPolygonFacePointTransform() throws {
        let program = try parse("""
        print polygon {
            point 0
            point 1 0
            translate 1 1
            point 0
        }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertNotNil(delegate.log.first as? Euclid.Polygon)
    }

    // MARK: Meshes

    func testMesh() throws {
        let program = try parse("""
        mesh polygon {
            point 0
            point 1 0
            translate 1 1
            point 0
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertEqual(geometry.mesh()?.polygons.count, 2)
    }

    func testEmptyMesh() throws {
        let program = try parse("""
        mesh {}
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertEqual(geometry.mesh(), .empty)
    }

    func testSubmeshes() throws {
        let program = try parse("""
        mesh {
            cube
            translate 1
            sphere
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertEqual(geometry.mesh()?.polygons.count, 134)
        XCTAssertEqual(geometry.children.count, 2)
    }

    // MARK: Hulls

    func testPathInHull() throws {
        let program = try parse("""
        hull { square }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssert(context.state.children.first?.value is Geometry)
    }

    func testPathPrimitiveHullChildrenDoNotDuplicateVertices() throws {
        let program = try parse("""
        hull { square }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)

        guard case let .hull(vertices) = geometry.type else {
            return XCTFail("Expected hull geometry, got \(geometry.type)")
        }
        XCTAssertTrue(vertices.isEmpty)
        XCTAssertEqual(geometry.children.count, 1)
        XCTAssertEqual(geometry.children.first?.type, .square)
    }

    func testMultiplePathsInHull() throws {
        let program = try parse("""
        hull {
            square
            rotate 0 0.5
            square
        }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertEqual(geometry.mesh()?.bounds, Mesh.cube().bounds)
    }

    // MARK: Minkowski sum

    func testMinkowskiSumOfCubes() throws {
        let program = try parse("""
        minkowski {
            cube
            cube { size 0.5 }
        }
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let expected = Mesh.cube(size: 1.5)
        XCTAssertEqual(geometry.overestimatedBounds, expected.bounds)
        XCTAssertEqual(geometry.mesh()?.bounds, expected.bounds)
    }

    func testMinkowskiSumOrdersMeshesByPolygonCount() throws {
        func mesh(for body: String) throws -> Mesh {
            let program = try parse("""
            detail 8
            minkowski {
                \(body)
            }
            """)
            let context = EvaluationContext(source: program.source, delegate: nil)
            try program.evaluate(in: context)
            let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
            return try XCTUnwrap(geometry.mesh())
        }

        let cubeThenSphere = try mesh(for: """
        cube
        sphere
        """)
        let sphereThenCube = try mesh(for: """
        sphere
        cube
        """)

        XCTAssertEqual(cubeThenSphere, sphereThenCube)
    }

    // MARK: Functions

    func testDot() {
        let program = "print dot((1 0) (0 1))"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.0])
    }

    func testCross() {
        let program = "print cross((1 0) (0 1))"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.0, 0.0, 1.0])
    }

    func testScalarSum() {
        let program = "print sum 1 2 3"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [6.0])
    }

    func testVectorSum() {
        let program = "print sum (1 2 3) (4 5 6) (7 8 9)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [12.0, 15.0, 18.0])
    }

    func testMixedWidthVectorSums() {
        let program = "print sum (1 2) (3 4 5 6) (7 8 9)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [11.0, 14.0, 14.0, 6.0])
    }

    func testEmptyTupleSum() {
        let program = "print sum ()"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.0])
    }

    func testMultiEmptyTupleSum() {
        let program = "print sum (() () ())"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.0])
    }

    func testLength() {
        let program = "print length(3 4)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5.0])
    }

    func testLengthZero() {
        let program = "print length(0 0 0)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.0])
    }

    func testNormalize() {
        let program = "print normalize(3 4)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.6, 0.8])
    }

    func testNormalizeZero() {
        let program = "print normalize(0 0 0 0)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.0, 0.0, 0.0, 0.0])
    }

    func testInsetPath() {
        let program = "print inset(square 0.25)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Path.square(size: 0.5)])
    }

    func testInsetPathReturnedByFunction() throws {
        let scene = try evaluate(parse("""
        define bodyPath(s) { square { size s } }
        difference {
            bodyPath(4)
            inset bodyPath(4) 1
        }
        """), delegate: nil)
        let path = try XCTUnwrap(scene.children.first?.path())
        XCTAssertEqual(path.subpaths.map(\.bounds.size.x).sorted(), [2, 4])
    }

    func testInsetArgumentsReturnedByFunction() throws {
        let scene = try evaluate(parse("""
        define args() { (square 0.25) }
        translate 3
        inset(args())
        """), delegate: nil)
        let shape = try XCTUnwrap(scene.children.first)
        XCTAssertEqual(shape.exactBounds(with: shape.transform), Bounds(min: [2.75, -0.25, 0], max: [3.25, 0.25, 0]))
    }

    func testInsetFunctionResultsApplyTranslationOnce() throws {
        let scene = try evaluate(parse("""
        define shapes() {
            square
            cube
        }
        translate 3
        inset shapes() 0.25
        """), delegate: nil)
        XCTAssertEqual(scene.children.map { $0.exactBounds(with: $0.transform) }, [
            Bounds(min: [2.75, -0.25, 0], max: [3.25, 0.25, 0]),
            Bounds(min: [2.75, -0.25, -0.25], max: [3.25, 0.25, 0.25]),
        ])
    }

    func testInsetPathList() {
        let program = """
        print inset (
            square { size 2 }
            square
        ) 0.25
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [
            Path.square(size: 1.5),
            Path.square(size: 0.5),
        ])
    }

    func testInsetTransformedPath() {
        let program = """
        print inset (square {
            size 2 3
            position 1 2
        }) 0.25
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [
            Path.rectangle(width: 1.5, height: 2.5).translated(by: [1, 2, 0]),
        ])
    }

    func testInsetMesh() throws {
        let program = "print (inset cube 0.1).bounds"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        let bounds = try XCTUnwrap(delegate.log.first as? Bounds)
        let expected = Bounds(
            min: .init(-0.4, -0.4, -0.4),
            max: .init(0.4, 0.4, 0.4)
        )
        XCTAssertEqual(bounds.min.x, expected.min.x, accuracy: epsilon)
        XCTAssertEqual(bounds.min.y, expected.min.y, accuracy: epsilon)
        XCTAssertEqual(bounds.min.z, expected.min.z, accuracy: epsilon)
        XCTAssertEqual(bounds.max.x, expected.max.x, accuracy: epsilon)
        XCTAssertEqual(bounds.max.y, expected.max.y, accuracy: epsilon)
        XCTAssertEqual(bounds.max.z, expected.max.z, accuracy: epsilon)
    }

    func testInsetMeshList() throws {
        let program = """
        print inset (
            fill path {
                point -1 -1
                point -1 1
                point 1 1
                point 1 -1
                point -1 -1
            }
            fill square
        ) 0.25
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        let geometries = delegate.log.compactMap { $0?.base as? Geometry }
        XCTAssertEqual(geometries.count, 2)

        let bounds = try geometries.map { geometry -> Bounds in
            try XCTUnwrap(geometry.mesh()?.bounds)
        }
        let expected = [
            Bounds(min: .init(-0.75, -0.75, 0), max: .init(0.75, 0.75, 0)),
            Bounds(min: .init(-0.25, -0.25, 0), max: .init(0.25, 0.25, 0)),
        ]
        XCTAssertEqual(bounds.count, expected.count)
        for (bounds, expected) in zip(bounds, expected) {
            XCTAssertEqual(bounds.min.x, expected.min.x, accuracy: epsilon)
            XCTAssertEqual(bounds.min.y, expected.min.y, accuracy: epsilon)
            XCTAssertEqual(bounds.min.z, expected.min.z, accuracy: epsilon)
            XCTAssertEqual(bounds.max.x, expected.max.x, accuracy: epsilon)
            XCTAssertEqual(bounds.max.y, expected.max.y, accuracy: epsilon)
            XCTAssertEqual(bounds.max.z, expected.max.z, accuracy: epsilon)
        }
    }

    // MARK: Commands

    func testSizeCommandWithConfusingParens() throws {
        let program = try parse("""
        cube {
            define y 2
            size 1 y (3)
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertEqual(geometry.transform.scale, Vector(1, 2, 3))
    }

    // MARK: Objects

    func testObjectConstructor() throws {
        let program = try parse("""
        define foo object {
            bar 5
            baz "hello"
        }
        print foo
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, [["bar": 5, "baz": "hello"] as [String: AnyHashable]])
    }

    func testObjectConstructorAllowsPropertyNameMatchingSymbol() throws {
        let program = try parse("""
        define foo object {
            width 2
            length 1
        }
        print foo
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, [["width": 2, "length": 1] as [String: AnyHashable]])
    }

    func testObjectConstructorAllowsNestedBareBlock() throws {
        let program = try parse("""
        define foo object {
            bar {
                baz 1
            }
        }
        print foo
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, [
            ["bar": ["baz": 1] as [String: AnyHashable]] as [String: AnyHashable],
        ])
    }

    func testObjectConstructorAllowsNestedBareBlockRecursively() throws {
        let program = try parse("""
        define foo object {
            bar {
                baz {
                    quux 1
                }
            }
        }
        print foo.bar
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(delegate.log, [
            ["baz": ["quux": 1] as [String: AnyHashable]] as [String: AnyHashable],
        ])
    }
}
