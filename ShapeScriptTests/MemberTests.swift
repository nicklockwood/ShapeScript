//
//  MemberTests.swift
//  ShapeScriptTests
//
//  Created by Nick Lockwood on 30/10/2023.
//  Copyright © 2023 Nick Lockwood. All rights reserved.
//

@testable import Euclid
@testable import ShapeScript
import XCTest

final class MemberTests: XCTestCase {
    #if canImport(CoreText)
    func testTextAndFontMetrics() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        font "Helvetica"
        define label text "Hi"
        define spaced text "Hi "
        define large text {
            size 2 3
            "Hi"
        }
        define lines text {
            "Hi"
            "i"
        }
        print (label.advance > 0) (spaced.advance > label.advance)
        print (font.ascent > 0) (font.descent > 0) (font.leading >= 0)
        print (label.ascent = font.ascent) (label.descent = font.descent)
        print (label.lineheight = label.ascent + label.descent + label.leading)
        print (large.advance = label.advance * 2) (large.ascent = label.ascent * 3)
        print (lines.advance = label.advance)
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, Array(repeating: true, count: 11))
    }
    #endif

    func testNegativeComponentIndices() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        print red[-4] red[-1]
        for component in red[-4 to -1] { print component }
        print square.points[0].position[-1] square.bounds.size[-3] square.bounds.size[-1]
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, [1, 1, 1, 0, 0, 1, 0, 1, 0])
        for expression in ["red[-5]", "square.bounds.size[-4]", "square.points[0].position[-4]"] {
            XCTAssertThrowsError(try evaluate(parse("print " + expression), delegate: nil))
        }
    }

    func testNamedGeometryLookupPreservesTransformsAndMaterials() throws {
        for lookup in ["model.wheel", "model[\"wheel\"]", "model.assembly.wheel"] {
            let scene = try evaluate(parse("""
            define model group {
                position 10 0
                size 2
                color red
                group {
                    name "assembly"
                    position 3 0
                    cube { name "wheel" }
                    sphere { name "other" }
                }
            }
            \(lookup)
            """), delegate: nil)
            let selected = try XCTUnwrap(scene.children.first)
            XCTAssertEqual(scene.children.count, 1)
            XCTAssertEqual(selected.name, "wheel")
            XCTAssertEqual(selected.material.color, .red)
            XCTAssertTrue(scene.build { false })
            XCTAssertEqual(scene.geometry.merged().bounds.center, [16, 0, 0], lookup)
            XCTAssertEqual(scene.geometry.merged().bounds.size, [2, 2, 2], lookup)
        }
    }

    func testNamedPathLookupAndComputedNames() throws {
        let scene = try evaluate(parse("""
        define model group {
            position 3 0
            circle { name "round hole" }
            path {
                name "outline"
                square
            }
        }
        define key "round hole"
        extrude model[key]
        extrude model.outline
        """), delegate: nil)
        XCTAssertEqual(scene.children.count, 2)
        XCTAssertTrue(scene.build { false })
        for geometry in scene.children {
            XCTAssertEqual(geometry.children.count, 1)
            XCTAssertEqual(geometry.children.first?.transform.translation, [3, 0, 0])
        }
    }

    func testGeometryLookupMissingAndDuplicateNames() throws {
        for lookup in ["model.whee", "model[\"whee\"]"] {
            XCTAssertThrowsError(try evaluate(parse("""
            define model group { cube { name "wheel" } }
            \(lookup)
            """), delegate: nil)) { error in
                XCTAssertEqual(ProgramError(error).hint, "Did you mean 'wheel'?")
            }
        }
        for lookup in ["model.wheel", "model[\"wheel\"]"] {
            XCTAssertThrowsError(try evaluate(parse("""
            define model group {
                cube { name "wheel" }
                sphere { name "wheel" }
            }
            \(lookup)
            """), delegate: nil)) { error in
                XCTAssertTrue(ProgramError(error).message.contains("ambiguous"))
            }
        }
    }

    func testGeometryPropertiesTakePrecedenceOverNames() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define model group {
            name "assembly"
            cube { name "name" }
            cube { name "bounds" }
        }
        print model.name
        print model["name"]
        print model.bounds.size
        define profile circle { name "outline" }
        print profile.name
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["assembly", "assembly", Vector.one, "outline"])
    }

    // MARK: member access

    func testScalarFinitenessMember() throws {
        let program = """
        define angle pi / 2
        define heading rotation(0.5)
        print (42).isFinite
        print infinity.isFinite
        print (-infinity).isFinite
        print (0 / 0).isFinite
        print angle.isFinite
        print (angle / 0).isFinite
        print heading.roll.isFinite
        """
        let delegate = TestDelegate()
        _ = try evaluate(parse(program), delegate: delegate)
        XCTAssertEqual(delegate.log, [true, false, false, false, true, false, true])
    }

    func testCompoundFinitenessMember() throws {
        let program = """
        print (1 2 3 4).isFinite
        print (1 2 infinity 4).isFinite
        define values for i in 1 to 2 { i / 0 }
        print values.isFinite
        cube {
            print position.isFinite
            print size.isFinite
        }
        """
        let delegate = TestDelegate()
        _ = try evaluate(parse(program), delegate: delegate)
        XCTAssertEqual(delegate.log, [true, false, false, true, true])
    }

    func testFinitenessMemberRequiresNumericValues() {
        for program in ["print \"text\".isFinite", "print red.isFinite", "print (1 \"text\").isFinite"] {
            XCTAssertThrowsError(try evaluate(parse(program), delegate: nil), program) { error in
                guard let error = error as? RuntimeError,
                      case .unknownMember("isFinite", _, _) = error.type
                else {
                    return XCTFail("Expected an unknown member error for \(program)")
                }
            }
        }
    }

    func testTupleVectorLookup() {
        let program = "print (1 0).x"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0])
    }

    func testOutOfBoundsTupleVectorLookup() {
        let program = "print (1 0).z"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.0])
    }

    func testTooLongTupleVectorLookup() {
        let program = "print (1 2 3 4).x"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Member 'x' not found in list of numbers")
        }
    }

    func testSingleElementTupleVectorLookup() {
        let program = "print (1).x"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0])
    }

    func testNestedSingleElementTupleVectorLookup() {
        let program = "print (1 (2)).x"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0])
    }

    func testNestedSingleElementTupleVectorLookup2() {
        let program = "print ((1) 2).x"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0])
    }

    func testStringTupleVectorLookup() {
        let program = "print (\"1\" \"2\").x"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0])
    }

    func testMixedTupleVectorLookup() {
        let program = "print (\"1\" 2).x"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0])
    }

    func testTupleSizeHeightLookup() {
        let program = "print (1 0.5).height"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.5])
    }

    func testTupleSizeDepthLookup() {
        let program = "print (1 0.5).depth"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0])
    }

    func testTupleBoundsLookup() throws {
        let program = "print (text \"hello\").bounds"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        let bounds = try XCTUnwrap(delegate.log.first as? Bounds)
        #if canImport(CoreText)
        XCTAssertGreaterThan(bounds.size, .zero)
        #endif
    }

    func testTupleBoundsBuildBooleanGeometry() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define model difference {
            cube { size 2 }
            sphere
        }
        print (model model).bounds
        """), delegate: delegate, cache: nil)
        let bounds = try XCTUnwrap(delegate.log.first as? Bounds)
        XCTAssertEqual(bounds.min, [-1, -1, -1])
        XCTAssertEqual(bounds.max, [1, 1, 1])
    }

    func testEmptyBoundsAreValid() {
        XCTAssert(Value.bounds(.empty).isFinite)
    }

    func testTupleVolumeLookup() throws {
        let program = "print (extrude text \"hello\").volume"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        let volume = try XCTUnwrap(delegate.log.first as? Double)
        #if canImport(CoreText)
        XCTAssertEqual(volume, 0.49954259395611617, accuracy: epsilon)
        #endif
    }

    func testTuplePolygonsLookup() throws {
        let program = "print (fill text \"hello\").polygons"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        let polygons = try XCTUnwrap(delegate.log as? [Euclid.Polygon])
        #if canImport(CoreText)
        XCTAssertEqual(polygons.count, 10)
        #endif
    }

    func testTupleTrianglesLookup() throws {
        let program = "print (fill text \"hello\").triangles"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        let triangles = try XCTUnwrap(delegate.log as? [Euclid.Polygon])
        #if canImport(CoreText)
        XCTAssertEqual(triangles.count, 206)
        #endif
    }

    func testTupleRotationRollLookup() throws {
        let program = "print (1 0.5).roll"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssert(delegate.log == [1.0] || delegate.log == [-1])
    }

    func testTupleRotationPitchLookup() {
        let program = "print (1 0.5).pitch"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.0])
    }

    func testTupleRGBARedLookup() {
        let program = "print (0.1 0.2 0.3 0.4).red"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.1])
    }

    func testTupleRGBAlphaLookup() {
        let program = "print (0.1 0.2 0.3).alpha"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0])
    }

    func testTupleIAGreenLookup() {
        let program = "print (0.1 0.2).green"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.1])
    }

    func testTupleIAAlphaLookup() {
        let program = "print (0.1 0.2).alpha"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.2])
    }

    func testHexAlphaLookup() {
        let program = "print #f00.alpha"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1])
    }

    func testHexTupleAlphaLookup() {
        let program = "print (#f00 0.2).alpha"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.2])
    }

    func testHexStringAlphaLookup() {
        let program = "print \"#f00\".alpha"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1])
    }

    func testHexStringTupleAlphaLookup() {
        let program = "print (\"#f00\" 0.2).alpha"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.2])
    }

    func testTooLongTupleColorLookup() {
        let program = "print (1 2 3 4 5).red"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Member 'red' not found in list of numbers")
            XCTAssertNotEqual(error?.suggestions.first, "red")
        }
    }

    func testEmptyTupleColorLookup() {
        let program = "print ().blue"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Member 'blue' not found in empty tuple")
            XCTAssertNotEqual(error?.suggestions.first, "blue")
        }
    }

    func testTupleWordsLookup() {
        let program = "print (\"foo\" 1 2).words"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["foo1", "2"])
    }

    func testTupleCharactersLookup() {
        let program = "print (\"foo\" 1).characters"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["f", "o", "o", "1"])
    }

    func testNonNumericColorLookup() {
        let program = "print (\"foo\" \"bar\").red"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Member 'red' not found in list of strings")
        }
    }

    func testTupleNonexistentLookup() {
        let program = "print (1 2).foo"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Member 'foo' not found in vector")
        }
    }

    func testColorWidthLookup() {
        let program = "color 1 0.5\nprint color.width"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Member 'width' not found in color")
        }
    }

    func testMeshSizeLookupSuggestsBounds() {
        let program = "print cube.size"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Member 'size' not found in cube")
            XCTAssertEqual(error?.suggestions, ["bounds"])
            XCTAssertEqual(error?.hint, "Did you mean 'bounds'?")
        }
    }

    func testRotationXLookup() {
        let program = """
        cube {
            print orientation.x
        }
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Member 'x' not found in rotation")
        }
    }

    func testRotationYawLookup() {
        let program = """
        cube {
            orientation 0.3 0.2 0.1
            print orientation.yaw
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log.first as? Double ?? 0, 0.2, accuracy: epsilon)
    }

    func testRotationAxisAngleLookup() {
        let program = """
        cube {
            orientation 0.5 0 1 0
            print orientation.axis
            print orientation.angle
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log.first as? Vector, .unitY)
        XCTAssertEqual(delegate.log.last as? Double ?? 0, 0.5, accuracy: epsilon)
    }

    func testRotationMemberwiseAxisAngleInitializerLookup() {
        let program = """
        cube {
            orientation {
                axis 0 1 0
                angle 0.5
            }
            print orientation.axis
            print orientation.angle
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log.first as? Vector, .unitY)
        XCTAssertEqual(delegate.log.last as? Double ?? 0, 0.5, accuracy: epsilon)
    }

    func testRotationMemberwiseEulerInitializerLookup() {
        let program = """
        cube {
            orientation {
                yaw 0.5
            }
            print orientation.roll
            print orientation.yaw
            print orientation.pitch
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log[0] as? Double ?? 0, 0, accuracy: epsilon)
        XCTAssertEqual(delegate.log[1] as? Double ?? 0, 0.5, accuracy: epsilon)
        XCTAssertEqual(delegate.log[2] as? Double ?? 0, 0, accuracy: epsilon)
    }

    func testRotationMemberwiseInitializerRejectsMixedEulerAndAxisAngleMembers() {
        let program = """
        cube {
            orientation {
                yaw 0.25
                axis 0 1 0
                angle 0.5
            }
        }
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertNil(error?.hint)
            XCTAssertEqual(error?.message, """
            Rotation initializer cannot mix roll/yaw/pitch with axis/angle
            """)
            XCTAssertEqual(error?.type, .custom(
                "Rotation initializer cannot mix roll/yaw/pitch with axis/angle"
            ))
        }
    }

    func testRotationMemberwiseInitializerRejectsZeroAxis() throws {
        let program = """
        cube {
            orientation {
                axis 0 0 0
                angle 0.5
            }
        }
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Axis vector must be nonzero")
            XCTAssertNil(error?.hint)
            XCTAssertEqual(error?.type, .zeroAxisVector)
        }
    }

    func testVectorAndSizeMemberwiseInitializers() throws {
        let program = """
        cube {
            position {
                x 1
                y 2
                z 3
            }
            size {
                width 2
                height 3
                depth 4
            }
        }
        """
        let scene = try evaluate(parse(program), delegate: nil)
        let geometry = try XCTUnwrap(scene.children.first)
        XCTAssertEqual(geometry.transform.translation, Vector(1, 2, 3))
        XCTAssertEqual(geometry.transform.scale, Vector(2, 3, 4))
    }

    func testTupleOrdinalLookup() {
        let program = "define col 1 0.5\nprint col.second"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log.first as? Double ?? 0, 0.5, accuracy: epsilon)
    }

    func testTupleMisspelledOrdinalLookup() {
        let program = "define col 1 0.5\nprint col.scond"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Member 'scond' not found in vector")
            XCTAssertEqual(error?.hint, "Did you mean 'second'?")
        }
    }

    func testTupleOrdinalOutOfBoundsLookup() {
        let program = "define col 1 0.5\nprint col.third"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Member 'third' not found in vector")
            XCTAssertEqual(error?.hint, "Valid range is 'first' to 'second'.")
        }
    }

    func testTupleMisspelledOutOfBoundsOrdinalLookup() {
        let program = "define col 1 0.5\nprint col.thidr"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Member 'thidr' not found in vector")
            XCTAssertEqual(error?.hint, "Did you mean 'third'?")
        }
    }

    func testTupleVeryHighOrdinalLookups() {
        let numbers = (1 ... 99).map(\.description).joined(separator: " ")
        let program = """
        define foo \(numbers)
        print foo.tenth
        print foo.nineteenth
        print foo.twentythird
        print foo.thirtyninth
        print foo.fortyseventh
        print foo.fiftythird
        print foo.sixtyeighth
        print foo.seventyfirst
        print foo.eightysixth
        print foo.ninetysecond
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [10, 19, 23, 39, 47, 53, 68, 71, 86, 92])
    }

    func testTupleCountLastRestLookup() {
        let program = """
        define foo 2 4 6
        print foo.count
        print foo.last
        print foo.allButFirst
        print foo.allButLast
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3, 6, 4, 6, 2, 4])
    }

    func testSingleValueOrdinalLookup() {
        let program = """
        define foo 10
        print foo.first
        print foo.count
        print foo.last
        print foo.allButFirst
        print foo.allButLast
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [10, 1, 10])
    }

    func testEmptyTupleOrdinalLookup() {
        let program = """
        define foo ()
        print foo.count
        print foo.allButFirst
        print foo.allButLast
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0])
    }

    func testSingleNumberXComponentLookup() {
        let program = """
        define foo 10
        print foo.x
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [10])
    }

    func testSingleVectorYComponentLookup() {
        let program = """
        define foo 1 2 3
        define bar foo
        print bar.y
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [2])
    }

    func testSingleVectorColorComponentLookup() {
        let program = """
        define foo color
        define bar foo
        print bar.red
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1])
    }

    func testColorComponentLookup() {
        let program = """
        define foo red
        print foo.red
        print foo.green
        print foo.blue
        print foo.hue
        print foo.saturation
        print foo.brightness
        print foo.alpha
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0, 0.0, 0.0, 0.0, 1.0, 1.0, 1.0])
    }

    func testColorMemberwiseInitializerComponentLookup() {
        let program = """
        color {
            red 0.25
            green 0.5
            blue 0.75
            alpha 0.8
        }
        print color.red
        print color.green
        print color.blue
        print color.alpha
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.25, 0.5, 0.75, 0.8])
    }

    func testColorMemberwiseInitializerDefaultsAlpha() {
        let program = """
        color {
            red 0.25
            green 0.5
            blue 0.75
        }
        print color.red
        print color.green
        print color.blue
        print color.alpha
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.25, 0.5, 0.75, 1.0])
    }

    func testColorHSBMemberwiseInitializerComponentLookup() {
        let program = """
        color {
            hue 0.5
            saturation 1
            brightness 0.75
            alpha 0.8
        }
        print color.red
        print color.green
        print color.blue
        print color.hue
        print color.saturation
        print color.brightness
        print color.alpha
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.0, 0.75, 0.75, 0.5, 1.0, 0.75, 0.8])
    }

    func testColorMemberwiseInitializerRejectsMixedRGBAndHSBMembers() {
        let program = """
        color {
            red 0.25
            hue 0.5
            saturation 1
            brightness 0.75
        }
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertNil(error?.hint)
            XCTAssertEqual(error?.message, """
            Color initializer cannot mix red/green/blue with hue/saturation/brightness
            """)
            XCTAssertEqual(error?.type, .custom(
                "Color initializer cannot mix red/green/blue with hue/saturation/brightness"
            ))
        }
    }

    func testMeshVolumeLookup() throws {
        let program = """
        print cube.volume
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0])
    }

    func testMeshBoundsLookup() {
        let program = """
        print (fill square).bounds
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Bounds(
            min: .init(-0.5, -0.5, 0),
            max: .init(0.5, 0.5, 0)
        )])
    }

    func testMeshPolygonsLookup() throws {
        let program = """
        print (fill square).polygons
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, Mesh.fill(.square()).polygons)
    }

    func testUnionPolygonsLookup() throws {
        let program = """
        print (union cube).polygons
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, Mesh.cube().polygons)
    }

    func testBlockUnionPolygonsLookup() throws {
        let program = """
        define shape { union { cube } }
        print shape.polygons
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, Mesh.cube().polygons)
    }

    func testPathPolygonsLookup() throws {
        let program = """
        print square.polygons
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Member 'polygons' not found in path")
        }
    }

    func testCameraPolygonsLookup() throws {
        let program = """
        print camera.polygons
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Member 'polygons' not found in camera")
        }
    }

    func testInvalidMeshComponentLookup() {
        let program = """
        print (fill { circle }).x
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Member 'x' not found in mesh")
        }
    }

    func testPolygonPointsLookup() throws {
        let program = """
        print cube.polygons.first.points
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        let points = try XCTUnwrap(delegate.log as? [PathPoint])
        XCTAssertEqual(points.count, 4)
    }

    func testPathLengthLookup() {
        let program = """
        define p path {
            point 0 0
            point 1 0
            point 1 1
        }
        print p.length
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log.first as? Double ?? 0, 2, accuracy: epsilon)
    }

    func testPathPointOrientationLookup() {
        let program = """
        define p path {
            point 0 0
            point 1 0
            point 1 1
        }
        print p.points.first.orientation
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        let orientation = delegate.log.first as? Rotation
        XCTAssertEqual(orientation?.forward.x ?? 0, 1, accuracy: epsilon)
        XCTAssertEqual(orientation?.forward.y ?? 0, 0, accuracy: epsilon)
        XCTAssertEqual(orientation?.forward.z ?? 0, 0, accuracy: epsilon)
        XCTAssertEqual(orientation?.up.x ?? 0, 0, accuracy: epsilon)
        XCTAssertEqual(orientation?.up.y ?? 0, -1, accuracy: epsilon)
        XCTAssertEqual(orientation?.up.z ?? 0, 0, accuracy: epsilon)
    }

    func testStandalonePointOrientationIsNil() {
        let program = """
        print (point 0 0).orientation
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [])
    }

    func testPolygonCenterLookup() throws {
        let program = """
        print cube.polygons.first.center
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        let center = try XCTUnwrap(delegate.log as? [Vector]).first
        XCTAssertEqual(center, Vector(0.5, 0, 0))
    }

    func testPolygonCentreWithBritishSpelling() throws {
        let program = """
        print cube.polygons.first.centre
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        let center = try XCTUnwrap(delegate.log as? [Vector]).first
        XCTAssertEqual(center, Vector(0.5, 0, 0))
    }

    func testPointColorLookup() throws {
        let program = """
        define foo path {
            color red
            point 0 0
            color green
            point 1 0
            point 1 1
        }
        print foo.points.first.color
        print foo.points.second.color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.red, Color.green])
    }

    func testOptionalPointColorComponentLookup() throws {
        let program = """
        define foo path {
            color red
            point 0 0
            point 1 0
        }
        print foo.points.first.color.red
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.red.red])
    }

    func testNilPointColorComponentLookupThrows() {
        let program = """
        print (point 0 0).color.red
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil))
    }

    func testPointColourWithBritishSpelling() throws {
        let program = """
        define foo path {
            color red
            point 0 0
            colour green
            point 1 0
            point 1 1
        }
        print foo.points.first.colour
        print foo.points.third.color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.red, Color.green])
    }

    func testMemberPrecedence() {
        let program = """
        define a 0.5 0.3
        define b 0.2 0.4
        print a.x * b.x + a.y * b.y
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.22])
    }

    func testMemberChaining() {
        let program = """
        define a (1 2 3) (4 5 6)
        print a.second.y
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5])
    }

    func testNestedMemberLookup() {
        let program = """
        define a ((1 2 3) (4))
        print a.second.first
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [4])
    }

    func testBlockResultTupleValueLookup() {
        let program = """
        define a {
            option b 0
            b + 1
            b + 2
        }
        define c a { b 4 }
        print c.second
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [6])
    }

    func testFunctionResultTupleValueLookup2() {
        let program = """
        define a(b) {
            b + 1
            b + 2
        }
        define c a(4)
        print c.second
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [6])
    }

    func testFunctionResultNestedTupleValueLookup() {
        let program = """
        define a(b) {
            (b + 1 b + 2)
            (b + 3 b + 4)
        }
        define c a(4)
        print c.second.first
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [7])
    }

    func testFunctionResultNestedTuplesCollapsedIfNeeded() {
        let program = """
        define triangle {
            polygon {
                point 1 0
                point 1 1
                point 0 1
            }
        }
        define triangles {
            for 1 to 3 {
                triangle
            }
        }
        define triangles2 {
            for 1 to 3 {
                triangles
            }
        }
        mesh { triangles2 }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    // MARK: subscripting

    func testTupleVectorSubscripting() {
        let program = "print (1 0)[\"x\"]"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0])
    }

    func testTupleVectorIndexing() {
        let program = "print (1 0)[0]"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0])
    }

    func testNestedTupleVectorIndexing() {
        let program = """
        define values 1 0
        print (values)[1]
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.0])
    }

    func testTupleVectorNegativeIndexing() {
        let program = "print (1 0)[-1]"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.0])
    }

    func testOutOfBoundsTupleVectorSubscripting() {
        let program = "print (1 0)[\"z\"]"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.0])
    }

    func testNonExistentTupleVectorSubscripting() {
        let program = "print (1 0)[\"w\"]"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Member 'w' not found in vector")
        }
    }

    func testOutOfBoundsTupleVectorIndexing() {
        let program = "print (1 0)[2]"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.type, .invalidIndex(2, range: -2 ..< 2))
        }
    }

    func testOutOfBoundsTupleVectorNegativeIndexing() {
        let program = "print (1 0)[-3]"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.type, .invalidIndex(-3, range: -2 ..< 2))
        }
    }

    func testFunctionResultNestedTupleValueIndexing() {
        let program = """
        define a(b) {
            (b + 1 b + 2)
            (b + 3 b + 4)
        }
        define c a(4)
        print c[1][0]
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [7])
    }

    func testFunctionMixedTupleValueLookupAndIndexing() {
        let program = """
        define a(b) {
            (b + 1 b + 2)
            (b + 3 b + 4)
        }
        define c a(4)
        print c.second[0]
        print c[1].first
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [7, 7])
    }

    func testParameterSubscripting() {
        let program = """
        define foo(bar) {
            bar[0]
        }
        print foo(0 1)
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.0])
    }

    func testRangeIndexing() {
        let program = "print (1 to 4)[1]"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [2.0])
    }

    func testRangeNegativeIndexing() {
        let program = "print (1 to 4)[-2]"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3.0])
    }

    func testObjectSubscripting() {
        let program = """
        define foo object {
            a 5
            b "hello"
        }
        print foo.a
        print foo.b
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5.0, "hello"])
    }

    func testObjectLoopEntriesExposeNameAndValueAndBehaveAsTuples() throws {
        let delegate = TestDelegate()
        let program = try parse("""
        define data object { width 5 }
        define entryName(entry) { entry.name }
        for entry in data {
            print entryName(entry) entry.value
            print entry.first entry.second entry[0] entry[-1]
            print entry
            print (entry = ("width" 5))
        }
        define entries for entry in data { entry }
        print entries.first.name entries.first.value
        """)
        _ = try evaluate(program, delegate: delegate)
        XCTAssertEqual(delegate.log, ["width", 5, "width", 5, "width", 5, "width 5", true, "width", 5])
    }

    func testObjectEntriesUseASpaceInPrintAndStringConversion() throws {
        let delegate = TestDelegate()
        let program = try parse("""
        define data object { title "Hello" }
        define printEntry(entry) { print entry }
        for entry in data {
            print entry
            printEntry(entry)
            print trim(entry)
            print "[" entry "]"
            print (entry.name in entry) join(entry "|")
        }
        print trim("title" "Hello")
        """)
        _ = try evaluate(program, delegate: delegate)
        XCTAssertEqual(delegate.log, [
            "title Hello", "title Hello", "title Hello", "[", "title Hello", "]", true, "title|Hello", "titleHello",
        ])
    }

    func testNameAndValueAreScopedToObjectLoopEntries() throws {
        XCTAssertThrowsError(try evaluate(parse("print (\"width\" 5).value"), delegate: nil)) { error in
            guard case let .unknownMember(name, _, _)? = (error as? RuntimeError)?.type else {
                return XCTFail("Expected unknown member")
            }
            XCTAssertEqual(name, "value")
        }
    }

    func testPrintFormatsNestedObjectEntriesAndPreservesOtherArgumentTypes() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define data object { width 5 }
        for entry in data {
            define nested object { setting entry }
            print "Width: " entry.value entry nested
        }
        """), delegate: delegate)
        let nested: [String: AnyHashable] = ["setting": "width 5"]
        XCTAssertEqual(delegate.log, ["Width: ", 5, "width 5", AnyHashable(nested)])
    }

    func testObjectFirstIndex() {
        let program = """
        define foo object {
            a 5
            b "hello"
        }
        // You can always access first element due to automatic tuple promotion
        print foo.first
        print foo[0]
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        let object: [String: AnyHashable] = ["a": 5.0, "b": "hello"]
        XCTAssertEqual(delegate.log, [object, object])
    }

    func testObjectOrdinalSubscripting() {
        let program = """
        define foo object {
            a 5
            b "hello"
        }
        print foo.second
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.type, .unknownMember("second", of: "object", options: ["a", "b"]))
        }
    }

    func testInvalidObjectSubscripting() {
        let program = """
        define foo object {
            a 5
            b "hello"
        }
        print foo.c
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.type, .unknownMember("c", of: "object", options: ["a", "b"]))
        }
    }

    func testObjectIndexedSubscripting() {
        let program = """
        define foo object {
            a 5
            b "hello"
        }
        print foo[1]
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.type, .invalidIndex(1, range: -1 ..< 1))
        }
    }

    func testTextGeometryOrdinalSubscripting() {
        #if canImport(CoreText)
        let program = """
        print (text "foo").second
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log.count, 1)
        #endif
    }

    // MARK: tuple count

    func testTupleCount() {
        let program = """
        define foo (1 2 3)
        print foo.count
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3])
    }

    func testInlineTupleCount() {
        let program = """
        print (1 2 3).count
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3])
    }

    func testNestedTupleCount() {
        let program = """
        print ((1 2 3)).count
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3])
    }

    func testStringCount() {
        let program = """
        print "foo".count
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Member 'count' not found in string")
        }
    }

    func testStringCharactersCount() {
        let program = """
        print "foo".characters.count
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3])
    }

    func testStringTupleCount() {
        let program = """
        print ("foo").count
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1])
    }

    func testTextGeometryCount() {
        let program = """
        print (text "foo").count
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        #if canImport(CoreText)
        XCTAssertEqual(delegate.log, [3])
        #endif
    }

    func testTextGeometrySubrangeCount() {
        let program = """
        print (text "foo").allButLast.count
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        #if canImport(CoreText)
        XCTAssertEqual(delegate.log, [2])
        #endif
    }
}
