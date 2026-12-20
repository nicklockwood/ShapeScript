//
//  InterpreterTests.swift
//  ShapeScriptTests
//
//  Created by Nick Lockwood on 08/11/2018.
//  Copyright © 2018 Nick Lockwood. All rights reserved.
//

@testable import Euclid
@testable import ShapeScript
import XCTest

private final class ActiveCallRecorder: @unchecked Sendable {
    var calls = [[Call]]()
}

final class InterpreterTests: XCTestCase {
    func testNumericHexAndHSVColorsUseSRGB() throws {
        let sources = ["color 0.5 0.5 0.5", "color #808080", "color hsb 0 0 0.5"]
        let expected = [0.5, 128.0 / 255, 0.5]
        for (source, value) in zip(sources, expected) {
            let scene = try evaluate(parse(source + "\ncube"), delegate: nil)
            XCTAssertEqual(scene.children.first?.material.color, Color(white: value))
        }
    }

    func testCustomRuntimeErrorPreservesDiagnosticAndSourceRange() throws {
        let source = "cube"
        let range = source.startIndex ..< source.endIndex
        func fail() throws {
            throw RuntimeErrorType.custom("Invalid geometry", hint: "Check the input")
        }
        XCTAssertThrowsError(try RuntimeError.wrap(fail(), at: range)) { error in
            let error = ProgramError(error)
            XCTAssertEqual(error.type, .evaluation)
            XCTAssertEqual(error.message, "Invalid geometry")
            XCTAssertEqual(error.hint, "Check the input.")
            XCTAssertEqual(error.range, range)
            XCTAssertNil(error.accessErrorURL)
            XCTAssertEqual(error.underlyingError, error)
        }
    }

    func testScriptAssertionRetainsAssertionDiagnostic() throws {
        XCTAssertThrowsError(try evaluate(parse("assert false \"Expected true\""), delegate: nil)) { error in
            let error = error as? RuntimeError
            XCTAssertEqual(error?.type, .assertionFailure("Expected true"))
            XCTAssertEqual(error?.message, "Assertion failure")
            XCTAssertEqual(error?.hint, "Expected true.")
        }
    }

    func testEvaluationProgressRevisesEstimateForNestedImports() throws {
        let program = try parse("import \"A.shape\"")
        let importedProgram = try parse("import \"B.shape\"")
        let progress = EvaluationProgress()

        XCTAssertNil(progress.fractionCompleted)
        progress.beginTracking(program: program, isCancelled: { false })
        XCTAssertEqual(progress.fractionCompleted, 0)
        progress.beginImport()
        progress.discoveredImports(in: importedProgram)
        progress.beginImport()
        progress.completeUnit()
        XCTAssertEqual(progress.fractionCompleted, 1.0 / 3)
        progress.completeUnit()
        XCTAssertEqual(progress.fractionCompleted, 2.0 / 3)
        progress.completeUnit()
        XCTAssertEqual(progress.fractionCompleted, 0.98)
        progress.finish()
        XCTAssertEqual(progress.fractionCompleted, 1)
        XCTAssertTrue(progress.isFinished)
    }

    func testEvaluationProgressCanBeCancelled() {
        let progress = EvaluationProgress()

        XCTAssertFalse(progress.isCancelled)
        progress.cancel()
        XCTAssertTrue(progress.isCancelled)
    }

    func testEvaluateWithProgress() throws {
        let progress = EvaluationProgress()

        let _: Scene = try evaluate(
            parse("cube"),
            delegate: nil,
            cache: nil,
            progress: progress
        )

        XCTAssertEqual(progress.fractionCompleted, 1)
        XCTAssertTrue(progress.isFinished)
    }

    // MARK: Preview

    func testPreviewDefaultsToFalse() throws {
        let program = try parse("print preview")
        let delegate = TestDelegate()

        _ = try evaluate(program, delegate: delegate, cache: nil)

        XCTAssertEqual(delegate.log, [false])
    }

    func testPreviewCanBeInjected() throws {
        let program = try parse("print preview")
        let delegate = TestDelegate()

        _ = try evaluate(program, preview: true, delegate: delegate, cache: nil)

        XCTAssertEqual(delegate.log, [true])
    }

    func testPreviewCanControlGeometry() throws {
        let program = try parse("if preview cube else sphere")

        let previewScene = try evaluate(program, preview: true, delegate: nil, cache: nil)
        let exportScene = try evaluate(program, preview: false, delegate: nil, cache: nil)

        XCTAssertEqual(previewScene.children.map(\.type), [.cube])
        XCTAssertEqual(exportScene.children.map(\.type), [.sphere(segments: 16)])
    }

    func testPreviewCanControlDetail() throws {
        let program = try parse("""
        detail if preview 33 else 35
        sphere
        """)

        let previewScene = try evaluate(program, preview: true, delegate: nil, cache: nil)
        let exportScene = try evaluate(program, preview: false, delegate: nil, cache: nil)

        XCTAssertEqual(previewScene.children.map(\.type), [.sphere(segments: 33)])
        XCTAssertEqual(exportScene.children.map(\.type), [.sphere(segments: 35)])
    }

    func testPreviewCanControlOrientationInCustomBlock() throws {
        let program = try parse("""
        define foo { cube }
        foo {
            if not preview {
                orientation 0 0 1
            }
        }
        """)

        let previewScene = try evaluate(program, preview: true, delegate: nil, cache: nil)
        let exportScene = try evaluate(program, preview: false, delegate: nil, cache: nil)

        XCTAssertEqual(previewScene.children.map(\.transform.rotation), [.identity])
        XCTAssertEqual(exportScene.children.map(\.transform.rotation), [.pitch(.pi)])
    }

    func testTooManyNonAmbientLightsRejectedDuringEvaluation() throws {
        let input = Array(repeating: "light { position 1 }", count: 9)
            .joined(separator: "\n")

        XCTAssertThrowsError(try evaluate(parse(input), delegate: nil)) { error in
            guard let error = error as? RuntimeError,
                  case let .custom(message, _) = error.type
            else {
                return XCTFail("Expected a custom error")
            }
            XCTAssertEqual(
                message,
                "There is a maximum of 8 non-ambient lights per scene. This scene has 9 lights"
            )
        }
    }

    func testAmbientLightsDoNotCountTowardsLimit() throws {
        let input = Array(repeating: "light", count: 9).joined(separator: "\n")
        XCTAssertNoThrow(try evaluate(parse(input), delegate: nil))
    }

    // MARK: Top-level options

    func testTopLevelOptionUsesDefaultValue() throws {
        let program = try parse("""
        option radius 1
        print radius
        """)
        let delegate = TestDelegate()

        _ = try evaluate(program, delegate: delegate, cache: nil)

        XCTAssertEqual(delegate.log, [1])
    }

    func testTopLevelOptionUsesPassedValue() throws {
        let program = try parse("""
        option radius 1
        print radius
        """)
        let delegate = TestDelegate()

        _ = try evaluate(program, options: ["radius": 2], delegate: delegate, cache: nil)

        XCTAssertEqual(delegate.log, [2])
    }

    func testTopLevelOptionPassedValueMustMatchDefaultType() throws {
        let program = try parse("""
        option radius 1
        print radius
        """)

        XCTAssertThrowsError(try evaluate(
            program,
            options: ["radius": "large"],
            delegate: nil,
            cache: nil
        )) { error in
            XCTAssertEqual((error as? RuntimeError)?.message, "Type mismatch")
        }
    }

    func testUnknownTopLevelOptionRejected() throws {
        let program = try parse("print 1")

        XCTAssertThrowsError(try evaluate(
            program,
            options: ["radius": 2],
            delegate: nil,
            cache: nil
        )) { error in
            XCTAssertEqual((error as? ParserError)?.message, "Unknown option 'radius'")
        }
    }

    // MARK: Random numbers

    func testRandomSeedTruncation() {
        let random = RandomSequence(seed: Double(Int.max))
        XCTAssert(random.seed < Double(Int.max))
    }

    func testRandomNumberConsistency() {
        let context = EvaluationContext(source: "", delegate: nil)
        XCTAssertEqual(context.random.seed, 0)
        context.random = RandomSequence(seed: .random(in: 0 ..< 10))
        _ = context.random.next()
        let a = context.random.seed

        do {
            // Push a new block context
            let newContext = context.push(.group)
            XCTAssertEqual(a, newContext.random.seed) // test seed is not reset
            _ = newContext.random.next()
            XCTAssertNotEqual(a, newContext.random.seed)
            XCTAssertNotEqual(a, context.random.seed) // test original seed also affected
            context.random = RandomSequence(seed: a) // reset seed
        }

        do {
            // Push a new block context
            let newContext = context.push(.group)
            newContext.random = RandomSequence(seed: .random(in: 11 ..< 20))
            _ = newContext.random.next()
            XCTAssertNotEqual(5, newContext.random.seed)
            XCTAssertEqual(a, context.random.seed) // test original seed not affected
        }

        do {
            // Push a new block context
            let newContext = context.pushDefinition()
            XCTAssertEqual(a, newContext.random.seed) // test seed is not reset
            _ = newContext.random.next()
            XCTAssertNotEqual(a, newContext.random.seed)
            XCTAssertNotEqual(a, context.random.seed) // test original seed also affected
            context.random = RandomSequence(seed: a) // reset seed
        }

        do {
            // Push definition
            let newContext = context.pushDefinition()
            newContext.random = RandomSequence(seed: 0)
            _ = newContext.random.next()
            XCTAssertNotEqual(5, newContext.random.seed)
            XCTAssertEqual(a, context.random.seed) // test original seed not affected
        }

        do {
            // Push loop context
            context.pushScope { context in
                _ = context.random.next()
            }
            XCTAssertNotEqual(a, context.random.seed) // test original seed is affected
            context.random = RandomSequence(seed: a) // reset seed
        }

        do {
            // Push loop context
            context.pushScope { context in
                context.random = RandomSequence(seed: 99)
            }
            XCTAssertNotEqual(a, context.random.seed) // test original seed is affected
            XCTAssertEqual(context.random.seed, 99) // random state is preserved
            context.random = RandomSequence(seed: a) // reset seed
        }
    }

    // MARK: Name

    func testSetPrimitiveName() throws {
        let program = try parse("""
        cube { name "Foo" }
        """)
        let scene = try evaluate(program, delegate: nil)
        let first = try XCTUnwrap(scene.children.first)
        XCTAssertEqual(first.name, "Foo")
    }

    func testSetBuilderName() throws {
        let program = try parse("""
        extrude {
            name "Foo"
            circle
        }
        """)
        let scene = try evaluate(program, delegate: nil)
        let first = try XCTUnwrap(scene.children.first)
        XCTAssertEqual(first.name, "Foo")
    }

    func testSetGroupName() throws {
        let program = try parse("""
        group {
            name "Foo"
            cube
            sphere
        }
        """)
        let scene = try evaluate(program, delegate: nil)
        let first = try XCTUnwrap(scene.children.first)
        XCTAssertEqual(first.name, "Foo")
        XCTAssertNil(first.children.first?.name)
    }

    func testSetCustomBlockName() throws {
        let program = try parse("""
        define wheel {
            scale 1 0.2 1
            cylinder
        }
        wheel { name "Foo" }
        """)
        let scene = try evaluate(program, delegate: nil)
        let first = try XCTUnwrap(scene.children.first)
        XCTAssertEqual(first.name, "Foo")
        XCTAssert(first.children.isEmpty)
    }

    func testSetPrimitiveNameFromCustomNameOption() throws {
        let program = try parse("""
        define custom {
            option name ""
            cube {
                name name
            }
        }
        define foo custom {
            name "Foo"
        }
        print foo.name
        """)
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(program, delegate: delegate))
        XCTAssertEqual(delegate.log, ["Foo"])
    }

    func testSetCustomBlockNameFromCustomNameOption() throws {
        let program = try parse("""
        define custom {
            option name ""
            name name
            cube
        }
        define foo custom {
            name "Foo"
        }
        print foo.name
        """)
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(program, delegate: delegate))
        XCTAssertEqual(delegate.log, ["Foo"])
    }

    func testCustomOptionNamedLikeFunctionIsValueInTupleArgument() throws {
        let program = try parse("""
        define box {
            option width 120
            option length 40
            option thickness 16
            cube {
                size width length thickness
            }
        }
        box {
            length 40
        }
        """)
        let scene = try evaluate(program, delegate: nil)
        XCTAssertTrue(scene.build { false })
        let geometry = try XCTUnwrap(scene.children.first)
        let mesh = geometry.flattened()
        XCTAssertEqual(mesh.bounds.size, [120, 40, 16])
    }

    func testCustomBlockPreservesReturnedPrimitiveName() throws {
        let program = try parse("""
        define custom {
            cube {
                name "Foo"
            }
        }
        print custom.name
        """)
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(program, delegate: delegate))
        XCTAssertEqual(delegate.log, ["Foo"])
    }

    func testSetCustomGroupBlockName() throws {
        let program = try parse("""
        define wheels {
            scale 1 0.2 1
            cylinder
            translate 0 1 0
            cylinder
        }
        wheels { name "Foo" }
        """)
        let scene = try evaluate(program, delegate: nil)
        let first = try XCTUnwrap(scene.children.first)
        XCTAssertEqual(first.name, "Foo")
        XCTAssertNil(first.children.first?.name)
        XCTAssertEqual(first.children.count, 2)
    }

    func testSetCustomTupleBlockSize() throws {
        let program = try parse("""
        define pair {
            define a cube { position -0.5 }
            define b cube { position 0.5 }
            a b
        }
        pair { size 2 }
        """)
        let scene = try evaluate(program, delegate: nil)
        XCTAssertEqual(scene.visibleBounds.size, Vector(4, 2, 2))
    }

    func testSetCustomTupleBlockPosition() throws {
        let program = try parse("""
        define pair {
            define a cube { position -0.5 }
            define b cube { position 0.5 }
            a b
        }
        pair { position 3 }
        """)
        let scene = try evaluate(program, delegate: nil)
        XCTAssertEqual(scene.visibleBounds.center, Vector(3, 0, 0))
    }

    func testSetCustomPassthroughBlockTransform() throws {
        let program = try parse("""
        define wrapper {
            children
        }
        wrapper {
            position 3
            size 2
            cube
        }
        """)
        let scene = try evaluate(program, delegate: nil)
        XCTAssertEqual(scene.visibleBounds.center, Vector(3, 0, 0))
        XCTAssertEqual(scene.visibleBounds.size, Vector(2, 2, 2))
    }

    func testSetCustomBlockPropertiesOnLocalMeshConstant() throws {
        let program = try parse("""
        define part {
            define local cube
            local
        }
        part {
            name "Part"
            position 3
            size 2
        }
        """)
        let scene = try evaluate(program, delegate: nil)
        let geometry = try XCTUnwrap(scene.children.first)
        XCTAssertEqual(geometry.name, "Part")
        XCTAssertEqual(geometry.overestimatedBounds.center, Vector(3, 0, 0))
        XCTAssertEqual(geometry.overestimatedBounds.size, Vector(2, 2, 2))
    }

    func testSetCustomBlockPropertiesOnLocalMeshBlock() throws {
        let program = try parse("""
        define part {
            define local {
                cube
            }
            local
        }
        part {
            name "Part"
            position 3
            size 2
        }
        """)
        let scene = try evaluate(program, delegate: nil)
        let geometry = try XCTUnwrap(scene.children.first)
        XCTAssertEqual(geometry.name, "Part")
        XCTAssertEqual(geometry.overestimatedBounds.center, Vector(3, 0, 0))
        XCTAssertEqual(geometry.overestimatedBounds.size, Vector(2, 2, 2))
    }

    func testSetCustomBlockPropertiesOnLocalMeshFunction() throws {
        let program = try parse("""
        define part {
            define local() {
                cube
            }
            local()
        }
        part {
            name "Part"
            position 3
            size 2
        }
        """)
        let scene = try evaluate(program, delegate: nil)
        let geometry = try XCTUnwrap(scene.children.first)
        XCTAssertEqual(geometry.name, "Part")
        XCTAssertEqual(geometry.overestimatedBounds.center, Vector(3, 0, 0))
        XCTAssertEqual(geometry.overestimatedBounds.size, Vector(2, 2, 2))
    }

    func testSetCustomBlockPropertiesOnMeshMember() throws {
        let program = try parse("""
        define part {
            define parts {
                cube
                1
            }
            parts.first
        }
        part {
            name "Part"
            position 3
            size 2
        }
        """)
        let scene = try evaluate(program, delegate: nil)
        let geometry = try XCTUnwrap(scene.children.first)
        XCTAssertEqual(geometry.name, "Part")
        XCTAssertEqual(geometry.overestimatedBounds.center, Vector(3, 0, 0))
        XCTAssertEqual(geometry.overestimatedBounds.size, Vector(2, 2, 2))
    }

    func testSetCustomBlockPropertiesOnTransformedLocalMeshConstant() throws {
        let program = try parse("""
        define part {
            define local cube { position 1 }
            local
        }
        part { position 3 }
        """)
        let scene = try evaluate(program, delegate: nil)
        XCTAssertEqual(scene.visibleBounds.center, Vector(4, 0, 0))
    }

    func testSetPathBlockName() throws {
        let program = try parse("""
        define wheel { circle }
        wheel { name "Foo" }
        """)
        let scene = try evaluate(program, delegate: nil)
        let first = try XCTUnwrap(scene.children.first)
        XCTAssertEqual(first.name, "Foo")
        guard case .circle = first.type else {
            XCTFail()
            return
        }
    }

    func testExtrudeNamedPath() throws {
        let program = try parse("""
        define wheel { circle }
        extrude wheel { name "Foo" }
        """)
        let scene = try evaluate(program, delegate: nil)
        let first = try XCTUnwrap(scene.children.first)
        guard case .extrude = first.type else {
            XCTFail()
            return
        }
    }

    func testSetNumberBlockName() throws {
        let program = try parse("""
        define foo {
            42
        }
        print foo { name "Foo" }
        """)
        XCTAssertThrowsError(try evaluate(program, delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unexpected symbol 'name'")
            XCTAssertEqual(error?.hint, "The 'name' property is not available in this context.")
        }
    }

    func testSetTupleBlockName() throws {
        let program = try parse("""
        define foo {
            "bar"
            42
        }
        print foo { name "Foo" }
        """)
        XCTAssertThrowsError(try evaluate(program, delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unexpected symbol 'name'")
            XCTAssertEqual(error?.hint, "The 'name' property is not available in this context.")
        }
    }

    func testNameInvalidAtRoot() {
        let program = """
        name "Foo"
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("name", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testNameInvalidInDefine() {
        let program = """
        define foo {
            name "Foo"
            cube
        }
        foo
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("name", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testNamesInPathsAndPrimitives() throws {
        for primitive in ["circle", "path", "text"] {
            let scene = try evaluate(parse("\(primitive) { name \"Foo\" }"), delegate: nil)
            XCTAssertEqual(scene.children.map(\.name), ["Foo"], primitive)
        }
    }

    // MARK: Built-in symbol scope

    func testOverrideColorInRootScope() {
        let program = """
        print black
        define black white
        print black
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.black, Color.white])
    }

    func testReferenceOverriddenColorInBlockScope() {
        let program = """
        print black
        define black white
        define foo {
            print black
        }
        foo
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.black, Color.white])
    }

    func testOverrideColorInBlockScope() {
        let program = """
        define black white
        define foo {
            define black red
            print black
        }
        foo
        print black
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.red, Color.white])
    }

    func testOverrideGlobalFunction() {
        let program = """
        define cos(foo) { print "hello" }
        cube { cos(5) }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["hello"])
    }

    func testOverrideGlobalPointFunction() {
        let program = """
        define point(foo) { print "hello" }
        path { point 1 0 }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["hello"])
    }

    // MARK: Option scope

    func testOptionsAreLocalToReceiver() {
        let program = """
        define outer {
            option amount 2
            define inner {
                option amount 1
                print amount
            }
            inner {}
            inner { amount amount }
        }
        outer { amount 3 }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1, 3])
    }

    func testPathLengthIsLocalToReceiver() {
        let program = """
        define p path {
            length 5
            define inner path {
                point 0
                point 1
            }
            print inner.length
            inner
        }
        print p.length
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1, 5])
    }

    func testPathLengthCanBeForwardedExplicitly() {
        let program = """
        path {
            length 5
            define inner path {
                length length
                point 0
                point 1
            }
            print inner.length
            inner
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5])
    }

    func testBlockOptionsDoNotInheritValues() {
        let parent = EvaluationContext(source: "", delegate: nil)
        let type = BlockType([:], ["amount": .number], .void, .void)
        for symbol in [SymbolPair.constant(.number(3)), .option(.number(3))] {
            parent.define("amount", as: symbol)
            let child = parent.push(type)
            XCTAssertNil(child.value(for: "amount"))
            child.define("amount", as: .option(.number(4)))
            XCTAssertEqual(child.value(for: "amount"), .number(4))
            XCTAssertEqual(parent.value(for: "amount"), .number(3))
        }
    }

    func testOptionValidInBlockDefine() {
        let program = """
        define foo {
            option bar 5
        }
        foo { bar 5 }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testOptionReferencedInDefine() {
        let program = """
        define foo {
            option bar 5
            define baz bar/2
        }
        foo { bar 6 }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testOptionInvalidInFunctionDefine() {
        let program = """
        define foo() {
            option bar 5
        }
        foo()
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unexpected symbol 'option'")
            XCTAssertEqual(
                error?.hint,
                "The 'option' command is not available in this context. Did you mean 'define'?"
            )
            guard case .unknownSymbol("option", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testOptionInvalidInConditionalScope() {
        let program = """
        define foo {
            if true {
                option bar 5
            }
        }
        foo {}
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("option", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testOptionInvalidInPrimitive() {
        let program = """
        cube {
            option foo 5
        }
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("option", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testOptionValidAtRoot() {
        let program = "option foo 5"
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testOptionDoesntShadowDefineInCallerScope() {
        let program = """
        define foo {
            option x 0
            print x
        }

        define bar {
            define x 5
            foo { x x }
        }

        bar
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5])
    }

    func testDefineInCallerScopeDoesntShadowOptionInBlock() {
        let program = """
        define foo {
            option bar 1
            print bar
        }

        foo

        define bar 2
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1])
    }

    func testOptionShadowsGlobalFunction() throws {
        let program = try parse("""
        define blob {
            option length 2
            cube { size length }
        }
        blob
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertEqual(geometry.transform.scale, .init(size: 2))
    }

    func testOptionShadowsGlobalFunction2() throws {
        let program = try parse("""
        define blob {
            option length 2
            cube { size length }
        }
        blob { length 3 }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertEqual(geometry.transform.scale, .init(size: 3))
    }

    // MARK: Block scope

    func testLocalSymbolsNotPassedToCommand() {
        let program = """
        define foo {
            print baz
        }
        define bar {
            define baz 5
            foo
        }
        bar
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.range, program.range(of: "baz"))
            guard case .unknownSymbol("baz", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testOptionsPassedToCommand() {
        let program = """
        define foo {
            option baz 0
            print baz
        }
        define bar {
            foo { baz 5 }
        }
        bar
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5])
    }

    func testDefineNotPassedToCustomCommand() {
        let program = """
        define foo {
            option baz 2
            print baz
        }
        foo { define baz 5 }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [2])
    }

    func testDefineNotPassedToBuiltInCommand() {
        let program = """
        define foo polygon {
            define sides 7
        }
        // should match default of 5 sides
        print foo.points.count - 1
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5])
    }

    func testDuplicateOptionsPassedToCommand() {
        let program = """
        define foo {
            option baz 0
            print baz
        }
        define bar {
            foo {
                baz 5
                baz 6
            }
        }
        bar
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [6])
    }

    func testConditionalOptionPassedToCommand() {
        let program = """
        define foo polygon {
            if true {
                sides 7
            }
        }
        print foo.points.count - 1
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [7])
    }

    func testConditionalOptionPassedToCustomCommand() {
        let program = """
        define foo {
            option baz 1
            print baz
        }
        foo {
            if true {
                baz 5
            }
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5])
    }

    func testOptionDefaultValueFromGlobalConstant() {
        let program = """
        define baz 5
        define foo {
            option bar baz
            print bar
        }
        foo
        foo { bar 6 }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5, 6])
    }

    func testOptionDefaultValueFromLocalConstant() {
        let program = """
        define foo {
            define baz 5
            option bar baz
            print bar
        }
        foo
        foo { bar 6 }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5, 6])
    }

    func testOptionTypeEvaluationDoesNotChangeSeed() {
        let program = """
        seed 1
        define foo {
            option bar rnd
            print bar
        }
        foo
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.23645552527159452])
    }

    func testOptionDefaultValueIsIdempotent() {
        let program = """
        define bar() {
            print "bar"
            5
        }
        define foo {
            define baz bar()
            option quux baz
            print quux
        }
        foo { quux 6 }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["bar", 6]) // bar only called once, not twice
    }

    func testOptionCanReferenceOtherOption() {
        let program = """
        define foo {
            option bar 5
            option baz bar
            print baz
        }
        foo { bar 6 }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [6])
    }

    func testGlobalSymbolsAvailableToCommand() {
        let program = """
        define baz 5
        define foo {
            print baz
        }
        define bar {
            foo
        }
        bar
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5])
    }

    func testOptionsNotSuggestedForTypoInShapeBlock() {
        let program = """
        cube {
            poption bar 0
        }
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("poption", _)? = error?.type else {
                XCTFail()
                return
            }
            XCTAssertNotEqual(error?.suggestions, ["option"])
        }
    }

    func testOptionsSuggestedForTypoInCustomBlock() {
        let program = """
        define foo {
            poption bar 0
        }
        foo
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("poption", _)? = error?.type else {
                XCTFail()
                return
            }
            XCTAssertEqual(error?.suggestions, ["option"])
        }
    }

    func testOptionNameSuggestedForTypoInBlock() {
        let program = """
        extrude { alon square }
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("alon", _)? = error?.type else {
                XCTFail()
                return
            }
            XCTAssertEqual(error?.suggestions.first, "along")
        }
    }

    func testOptionNameSuggestedForTypoInCustomBlock() {
        let program = """
        define foo {
            option bar 0
        }
        foo { baa 1 }
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("baa", _)? = error?.type else {
                XCTFail()
                return
            }
            XCTAssertEqual(error?.suggestions, ["bar"])
        }
    }

    func testAlternativeNotSuggestedWhenValidSymbolUsedInInvalidContext() {
        let program = """
        define foo sphere
        foo { detail 1 }
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("detail", _)? = error?.type else {
                XCTFail()
                return
            }
            XCTAssertEqual(error?.suggestions, [])
        }
    }

    func testCommonSynonymAlternatives() {
        let source = "roundedrectangle"
        let error = RuntimeError(
            .unknownSymbol("roundedrectangle", options: ["roundrect"]),
            at: source.startIndex ..< source.endIndex
        )
        XCTAssertEqual(error.suggestions, ["roundrect"])
        XCTAssertEqual(error.hint, "Did you mean 'roundrect'?")
    }

    func testCommonOptionSynonymAlternatives() {
        let source = "align"
        let error = RuntimeError(
            .unknownSymbol("align", options: ["axisAligned", "alignment"]),
            at: source.startIndex ..< source.endIndex
        )
        XCTAssertEqual(error.suggestions, ["alignment"])
    }

    func testCommonCamelCaseSynonymAlternatives() {
        let source = "lineSpacing"
        let error = RuntimeError(
            .unknownSymbol("lineSpacing", options: ["linespacing"]),
            at: source.startIndex ..< source.endIndex
        )
        XCTAssertEqual(error.suggestions, ["linespacing"])
    }

    func testSpellingSuggestionsIncludeAvailableAliases() {
        for (source, typo, hint) in [
            ("mitrelimit 2", "mitrelimit", "Did you mean 'mitreLimit'?"),
            ("print mitrelimit", "mitrelimit", "Did you mean 'mitreLimit'?"),
            ("miterlimit 2", "miterlimit", "Did you mean 'miterLimit'?"),
            ("colou red", "colou", "Did you mean 'colour' or 'color'?"),
        ] {
            XCTAssertThrowsError(try evaluate(parse(source), delegate: nil), source) { error in
                let error = error as? RuntimeError
                XCTAssertEqual(error?.hint, hint, source)
                XCTAssertEqual(error.map { String(source[$0.range]) }, typo, source)
            }
        }
    }

    func testSpellingSuggestionsExcludeUnavailableAliases() {
        let source = "cube { mitrelimit 2 }"
        XCTAssertThrowsError(try evaluate(parse(source), delegate: nil)) { error in
            let error = error as? RuntimeError
            guard case let .unknownSymbol("mitrelimit", options)? = error?.type else {
                return XCTFail("Expected an unknown symbol error")
            }
            XCTAssertFalse(options.contains("mitreLimit"))
            XCTAssertNotEqual(error?.suggestions, ["mitreLimit"])
        }
    }

    func testUnknownSymbolHintIncludesMultipleCloseMatches() {
        let source = """
        define wheelFront 1
        define wheelFrost 2
        define wheelBack 3
        print wheelFrot
        """
        XCTAssertThrowsError(try evaluate(parse(source), delegate: nil)) { error in
            XCTAssertEqual((error as? RuntimeError)?.hint, "Did you mean 'wheelFront' or 'wheelFrost'?")
        }
    }

    func testCheckerboardMisspellingAlternative() {
        #if canImport(CoreGraphics) && canImport(ImageIO)
        let source = "checkboard"
        let error = RuntimeError(
            .unknownSymbol("checkboard", options: ["checkerboard"]),
            at: source.startIndex ..< source.endIndex
        )
        XCTAssertEqual(error.suggestions, ["checkerboard"])
        #endif
    }

    func testShadowedColorInheritedByBlock() throws {
        let program = """
        define black 1 0 0
        union {
            color black
            cube
        }
        """
        let scene = try evaluate(parse(program), delegate: nil)
        XCTAssertEqual(scene.children.first?.material.color, .red)
    }

    // MARK: Position

    func testCumulativePosition() throws {
        let program = """
        translate 1 0 0
        cube { position 1 0 0 }
        """
        let scene = try evaluate(parse(program), delegate: nil)
        XCTAssertEqual(scene.children.first?.transform.translation.x, 2)
    }

    func testPositionValidInPrimitive() {
        let program = """
        cube { position 1 0 0 }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testPositionValidInGroup() {
        let program = """
        group { position 1 0 0 }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testPositionValidInBuilder() {
        let program = """
        extrude {
            position 1 0 0
            circle
        }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testPositionValidInCSG() {
        let program = """
        difference {
            position 1 0 0
            cube
            sphere
        }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testPositionInvalidAtRoot() {
        let program = """
        position 1 0 0
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("position", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testPositionInvalidInDefine() {
        let program = """
        define foo {
            position 1 0 0
            cube
        }
        foo
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("position", _)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testSetPositionWithTupleConstant() throws {
        let program = """
        define foo (1 0 0) 0
        cube {
            position foo
        }
        """
        let range = try XCTUnwrap(program.range(of: "foo", range: XCTUnwrap(program.range(of: "position foo"))))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "position",
                expected: "vector",
                got: "tuple"
            ), at: range))
        }
    }

    func testSetPositionWithTupleOfConstantAndLiteral() throws {
        let program = """
        define pos 1 0 0
        cube {
            position pos 7
        }
        """
        let range = try XCTUnwrap(program.range(of: "7"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .unexpectedArgument(for: "position", max: 1), at: range
            ))
        }
    }

    func testDuplicatePositionCommand() throws {
        let program = """
        cube {
            position 1
            position 2
        }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    // MARK: Color

    func testSetColorWithParens() throws {
        let program = """
        color (1 0 0)
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.red])
    }

    func testColorWithoutParens() throws {
        let program = """
        color 1 0 0
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.red])
    }

    func testSetColorWithSingleNumber() throws {
        let program = """
        color 0
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.black])
    }

    func testSetColorWithConstant() throws {
        let program = """
        define red 1 0 0
        color red
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.red])
    }

    func testSetColorWithTooManyElements() throws {
        let program = """
        color 1 0 0 0.5 0.9
        print color
        """
        let range = try XCTUnwrap(program.range(of: "0.9"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .unexpectedArgument(for: "color", max: 4), at: range
            ))
        }
    }

    func testSetColorWithConstantWithTooManyElements() throws {
        let program = """
        define foo 1 0 0 0.5 0.9
        color foo
        print color
        """
        let range = try XCTUnwrap(program.range(of: "foo", range: XCTUnwrap(program.range(of: "color foo"))))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "color", expected: "color", got: "list of numbers"
            ), at: range))
        }
    }

    func testSetColorWithColorAlphaTuple() throws {
        let program = """
        color (1 0 0) 0.5
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color(red: 1, green: 0, blue: 0, alpha: 0.5)])
    }

    func testSetColorWithColorAlphaTuple2() throws {
        let program = """
        color (1 0 0 1) 0.5
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color(red: 1, green: 0, blue: 0, alpha: 0.5)])
    }

    func testSetColorWithTupleConstant() throws {
        let program = """
        define foo (1 0 0) 0.5
        color foo
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color(red: 1, green: 0, blue: 0, alpha: 0.5)])
    }

    func testSetColorWithTupleOfConstantAndLiteral() throws {
        let program = """
        define foo 1 0 0
        color foo 0.5
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color(red: 1, green: 0, blue: 0, alpha: 0.5)])
    }

    func testSetColorWithTupleOfConstantAndLiteral2() throws {
        let program = """
        define foo 1 0 0 1
        color foo 0.5
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color(red: 1, green: 0, blue: 0, alpha: 0.5)])
    }

    func testSetColorWithTupleOfConstantAndLiteral3() throws {
        let program = """
        define foo (1 0 0) 0.5
        color foo
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color(red: 1, green: 0, blue: 0, alpha: 0.5)])
    }

    func testSetColorWithTupleWithTooManyElements() throws {
        let program = """
        color (1 0 0) 0.5 0.2
        print color
        """
        let range = try XCTUnwrap(program.range(of: "0.2"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .unexpectedArgument(for: "color", max: 2), at: range
            ))
        }
    }

    func testSetColorWithTupleConstantWithTooManyElements() throws {
        let program = """
        define foo (1 0 0) 0.5 0.2
        color foo
        print color
        """
        let range = try XCTUnwrap(program.range(of: "foo", range: XCTUnwrap(program.range(of: "color foo"))))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .typeMismatch(for: "color", expected: "color", got: "tuple"), at: range
            ))
        }
    }

    func testSetColorWithHexLiteral() throws {
        let program = """
        color #fff
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.white])
    }

    func testSetColorWithHexConstant() throws {
        let program = """
        define foo #fff
        color foo
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.white])
    }

    func testSetColorWithHexTuple() throws {
        let program = """
        define foo #fff
        color foo 0.5
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color(red: 1, green: 1, blue: 1, alpha: 0.5)])
    }

    func testSetColorWithHexTuple2() throws {
        let program = """
        color #f000 0.5
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color(red: 1, green: 0, blue: 0, alpha: 0.5)])
    }

    func testSetColorWithHexTuple3() throws {
        let program = """
        define foo #fff 0.5
        color foo
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color(red: 1, green: 1, blue: 1, alpha: 0.5)])
    }

    func testSetColorOptionSpecifiedAsTupleWithConstant() throws {
        let program = try parse("""
        define foo {
            option c 0 1
            color c
            cube
        }
        foo { c red }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertEqual(geometry.material.color, .red)
    }

    func testSetColorOptionSpecifiedAsTupleWithTuple() throws {
        let program = try parse("""
        define foo {
            option c 0 1
            color c
            cube
        }
        foo { c 1 0 0 }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertEqual(geometry.material.color, .red)
    }

    func testSetColorOptionSpecifiedAsConstantWithTuple() throws {
        let program = try parse("""
        define foo {
            option c green
            color c
            cube
        }
        foo { c 1 0 0 }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertEqual(geometry.material.color, .red)
    }

    func testSetColorOptionSpecifiedAsTupleWithColorAlphaTuple() throws {
        let program = try parse("""
        define foo {
            option c 0 1
            color c
            cube
        }
        foo { c red 0.5 }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertEqual(geometry.material.color, .red.withAlphaComponent(0.5))
    }

    func testSetNonColorWithColorConstant() throws {
        let program = try parse("""
        define foo {
            option c "foo"
            color c
            cube
        }
        foo { c red }
        """)
        let range = try XCTUnwrap(program.source.range(of: "red"))
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "c", expected: "string", got: "color"
            ), at: range))
        }
    }

    func testSetNonColorWithColorAlphaTuple() throws {
        let program = try parse("""
        define foo {
            option c "foo"
            color c
            cube
        }
        foo { c red 0.5 }
        """)
        let range = try XCTUnwrap(program.source.range(of: "red 0.5"))
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "c", expected: "string", got: "color"
            ), at: range))
        }
    }

    func testSetColourWithBritishSpelling() throws {
        let program = """
        colour red
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.red])
    }

    func testGetColourWithBritishSpelling() throws {
        let program = """
        color grey
        print colour
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.gray])
    }

    func testColorInCube() throws {
        let program = try parse("cube { color 1 0 0 }")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertEqual(geometry.material.color, .red)
    }

    func testColorInCircle() throws {
        let program = try parse("circle { color 1 0 0 }")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertEqual(geometry.material.color, .red)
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
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let path = try XCTUnwrap(geometry.path())
        XCTAssertEqual(path.points.first?.color, .red)
        XCTAssertEqual(path.points.last?.color, .blue)
    }

    func testPointWithBlockSyntaxInPath() throws {
        let program = try parse("""
        path {
            point {
                position 0 1
                color red
                isCurved true
            }
            curve {
                position 0 -1
                color blue
                isCurved false
            }
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let path = try XCTUnwrap(geometry.path())
        XCTAssertEqual(path.points.first?.position, Vector(0, 1))
        XCTAssertEqual(path.points.first?.color, .red)
        XCTAssertTrue(path.points.first?.isCurved ?? false)
        XCTAssertEqual(path.points.last?.position, Vector(0, -1))
        XCTAssertEqual(path.points.last?.color, .blue)
        XCTAssertTrue(path.points.last?.isCurved ?? false)
    }

    func testPathDetailAppliesToFollowingCurves() throws {
        let scene = try evaluate(parse("""
        detail 8
        path {
            detail 8
            curve 0
            detail 16
            curve 1
            detail 32
            curve 1 1
            curve 0 1
            curve 0
        }
        """), delegate: nil)
        let path = try XCTUnwrap(scene.children.first?.path())
        let points: [PathPoint] = [.curve(0, 0), .curve(1, 0), .curve(1, 1), .curve(0, 1), .curve(0, 0)]
        let expected = Path.curve(points) { [2, 4, 8, 8, 8][$0] }

        XCTAssertEqual(path.points.map(\.position), expected.points.map(\.position))
    }

    func testPathDetailChangesWithinAConditional() throws {
        let scene = try evaluate(parse("""
        detail 8
        path {
            point 0 0
            if true {
                curve 1 2
                detail 32
                curve 3 -2
            }
            point 4 0
        }
        """), delegate: nil)
        let path = try XCTUnwrap(scene.children.first?.path())
        let points: [PathPoint] = [.point(0, 0), .curve(1, 2), .curve(3, -2), .point(4, 0)]
        let expected = Path.curve(points) { $0 == 2 ? 8 : 2 }

        XCTAssertEqual(path.points.map(\.position), expected.points.map(\.position))
    }

    func testPathPointExposesResolvedDetail() throws {
        let context = EvaluationContext(source: "", delegate: nil).push(.path)
        context.state.detail = 24
        try context.addValue(.point(.curve(0, 0)))
        try context.addValue(.point(.curve(1, 0), detail: 0))

        let details = try context.state.children.map { try $0.member("detail", isCancelled: { false }) }
        XCTAssertEqual(details, [.number(24), .number(0)])
    }

    func testCurveBlockCanOverridePathDetail() throws {
        let scene = try evaluate(parse("""
        detail 8
        path {
            point 0 0
            curve {
                position 1 2
                detail 32
            }
            curve 3 -2
            point 4 0
            detail 64
        }
        """), delegate: nil)
        let path = try XCTUnwrap(scene.children.first?.path())
        let points: [PathPoint] = [.point(0, 0), .curve(1, 2), .curve(3, -2), .point(4, 0)]
        let expected = Path.curve(points) { $0 == 1 ? 8 : 2 }

        XCTAssertEqual(path.points.map(\.position), expected.points.map(\.position))
    }

    func testDetailOnReusableCurvedPointSurvivesTranslation() throws {
        let scene = try evaluate(parse("""
        define control point {
            position 0 2
            isCurved true
            detail 32
        }
        path {
            detail 0
            point 0 0
            translate 1 0
            control
            point 1 0
        }
        """), delegate: nil)
        let path = try XCTUnwrap(scene.children.first?.path())
        let expected = Path.curve([.point(0, 0), .curve(1, 2), .point(2, 0)], detail: 8)

        XCTAssertEqual(path.points.map(\.position), expected.points.map(\.position))
    }

    func testPointWithTupleSyntaxInPath() throws {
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
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let path = try XCTUnwrap(geometry.path())
        XCTAssertEqual(path.points.first?.position, Vector(0, 1))
        XCTAssertEqual(path.points.first?.color, .red)
        XCTAssertFalse(path.points.first?.isCurved ?? true)
        XCTAssertEqual(path.points.last?.position, Vector(0, -1))
        XCTAssertEqual(path.points.last?.color, .blue)
        XCTAssertFalse(path.points.last?.isCurved ?? true)
    }

    func testBareCoordinatesInPath() throws {
        let scene = try evaluate(parse("""
        path {
            0
            0 0.6
            1 2 3
        }
        """), delegate: nil)
        let path = try XCTUnwrap(scene.children.first?.path())
        XCTAssertEqual(path.points.map(\.position), [.zero, [0, 0.6, 0], [1, 2, 3]])
    }

    func testNestedPathColor() throws {
        let program = try parse("""
        path {
            color red
            circle
            color green
            square
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let path = try XCTUnwrap(geometry.path())
        XCTAssertEqual(path.subpaths.first?.points.first?.color, .red)
        XCTAssertEqual(path.subpaths.last?.points.first?.color, .green)
    }

    func testColorInText() throws {
        let program = try parse("""
        text {
            color 1 0 0
            "Hello"
            color 0 0 1
            "World"
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        #if canImport(CoreText)
        let text = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let paths = text.paths(pretransformed: true)
        XCTAssertEqual(paths.first?.points.first?.color, .red)
        XCTAssertEqual(paths.last?.points.first?.color, .blue)
        #endif
    }

    // MARK: Texture

    func testSetTextureWithStringLiteral() throws {
        let program = """
        texture "Stars1.jpg"
        print texture
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, try [Texture.file(
            name: "Stars1.jpg", url: testsDirectory.appendingPathComponent("Stars1.jpg")
        )])
    }

    func testSetTextureWithStringConstant() throws {
        let program = """
        define image "Stars1.jpg"
        texture image
        print texture
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, try [Texture.file(
            name: "Stars1.jpg", url: testsDirectory.appendingPathComponent("Stars1.jpg")
        )])
    }

    func testSetTextureWithStringInterpolation() throws {
        let program = """
        texture ("Stars" 1 ".jpg")
        print texture
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, try [Texture.file(
            name: "Stars1.jpg", url: testsDirectory.appendingPathComponent("Stars1.jpg")
        )])
    }

    func testSetTextureWithStringInterpolationWithoutParens() throws {
        let program = """
        texture "Stars" 1 ".jpg"
        print texture
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, try [Texture.file(
            name: "Stars1.jpg", url: testsDirectory.appendingPathComponent("Stars1.jpg")
        )])
    }

    func testSetTextureWithInterpolatedConstant() throws {
        let program = """
        define image "Stars" 1 ".jpg"
        texture image
        print texture
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, try [Texture.file(
            name: "Stars1.jpg", url: testsDirectory.appendingPathComponent("Stars1.jpg")
        )])
    }

    #if canImport(CoreGraphics) && canImport(ImageIO)
    func testSetTextureWithCheckerboardConstant() throws {
        let program = """
        texture checkerboard
        print texture
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Texture.checkerboard])
        XCTAssertFalse(Texture.checkerboard.data.isEmpty)
    }
    #endif

    func testSetTextureWithNonExistentImage() throws {
        let program = """
        texture "Nope.jpg"
        print texture
        """
        #if targetEnvironment(simulator) || !os(iOS)
        let delegate = TestDelegate()
        let scene = try evaluate(parse(program), delegate: delegate)
        XCTAssertEqual(scene.warnings, ["Texture 'Nope.jpg' not found on line 1."])
        #else
        let range = try XCTUnwrap(program.range(of: "\"Nope.jpg\""))
        let delegate = TestDelegate()
        XCTAssertThrowsError(try evaluate(parse(program), delegate: delegate)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            #if targetEnvironment(simulator) || !os(iOS)
            XCTAssertEqual(error, RuntimeError(.fileNotFound(
                for: "Nope.jpg", at: testsDirectory.appendingPathComponent("Nope.jpg")
            ), at: range))
            #else
            XCTAssertEqual(error, RuntimeError(.fileAccessRestricted(
                for: "Nope.jpg", at: testsDirectory
            ), at: range))
            #endif
        }
        #endif
    }

    func testTextureInvalidInCircle() {
        let input = """
        circle { texture "Stars1.jpg" }
        """
        let delegate = TestDelegate()
        XCTAssertThrowsError(try evaluate(parse(input), delegate: delegate)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unexpected symbol 'texture'")
        }
    }

    func testTextureInvalidInPath() {
        let input = """
        path { texture "Stars1.jpg" }
        """
        let delegate = TestDelegate()
        XCTAssertThrowsError(try evaluate(parse(input), delegate: delegate)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unexpected symbol 'texture'")
        }
    }

    func testTextureInvalidInText() {
        let input = """
        text { texture "Stars1.jpg" }
        """
        let delegate = TestDelegate()
        XCTAssertThrowsError(try evaluate(parse(input), delegate: delegate)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unexpected symbol 'texture'")
        }
    }

    // MARK: Material

    func testDefaultMaterial() {
        let program = """
        print color
        print material.color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.white, .white])
    }

    func testColorMaterial() {
        let program = """
        material {
            color (1 0 0)
        }
        print color
        print material.color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.red, .red])
    }

    func testStoredMaterial() {
        let program = """
        define foo material {
            color (1 0 0)
        }
        print color
        print foo.color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.white, .red])
    }

    // MARK: Background

    func testSetBackgroundColorWithParens() throws {
        let program = """
        background (1 0 0)
        print background
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.red])
    }

    func testSetBackgroundColorWithoutParens() throws {
        let program = """
        background 1 0 0
        print background
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.red])
    }

    func testSetBackgroundColorWithSingleNumber() throws {
        let program = """
        background 0
        print background
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.black])
    }

    func testSetBackgroundColorWithConstant() throws {
        let program = """
        define bg 1 0 0
        background bg
        print background
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.red])
    }

    func testSetBackgroundColorWithColorConstant() throws {
        let program = """
        color 1 0 0
        background color
        print background
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.red])
    }

    func testSetBackgroundColorWithTooManyElements() throws {
        let program = """
        background 1 0 0 0.5 0.9
        print background
        """
        let range = try XCTUnwrap(program.range(of: "0.9"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .unexpectedArgument(for: "background", max: 4), at: range
            ))
        }
    }

    func testSetBackgroundTextureWithStringLiteral() throws {
        let program = """
        background "Stars1.jpg"
        print background
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, try [Texture.file(
            name: "Stars1.jpg", url: testsDirectory.appendingPathComponent("Stars1.jpg")
        )])
    }

    func testSetBackgroundTextureWithStringConstant() throws {
        let program = """
        define image "Stars1.jpg"
        background image
        print background
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, try [Texture.file(
            name: "Stars1.jpg", url: testsDirectory.appendingPathComponent("Stars1.jpg")
        )])
    }

    func testSetBackgroundTextureWithStringInterpolation() throws {
        let program = """
        background ("Stars" 1 ".jpg")
        print background
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, try [Texture.file(
            name: "Stars1.jpg", url: testsDirectory.appendingPathComponent("Stars1.jpg")
        )])
    }

    func testSetBackgroundTextureWithInterpolatedConstant() throws {
        let program = """
        define image "Stars" 1 ".jpg"
        background image
        print background
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, try [Texture.file(
            name: "Stars1.jpg", url: testsDirectory.appendingPathComponent("Stars1.jpg")
        )])
    }

    func testSetBackgroundTextureWithTextureConstant() throws {
        let program = """
        texture "Stars1.jpg"
        background texture
        print background
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, try [Texture.file(
            name: "Stars1.jpg", url: testsDirectory.appendingPathComponent("Stars1.jpg")
        )])
    }

    #if canImport(CoreGraphics) && canImport(ImageIO)
    func testSetBackgroundTextureWithCheckerboardConstant() throws {
        let program = """
        background checkerboard
        print background
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Texture.checkerboard])
    }
    #endif

    func testSetBackgroundTextureWithNonExistentImage() throws {
        let program = """
        background "Nope.jpg"
        print background
        """
        #if targetEnvironment(simulator) || !os(iOS)
        let delegate = TestDelegate()
        let scene = try evaluate(parse(program), delegate: delegate)
        XCTAssertEqual(scene.warnings, ["Texture 'Nope.jpg' not found on line 1."])
        #else
        let range = try XCTUnwrap(program.range(of: "\"Nope.jpg\""))
        let delegate = TestDelegate()
        XCTAssertThrowsError(try evaluate(parse(program), delegate: delegate)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            #if targetEnvironment(simulator) || !os(iOS)
            XCTAssertEqual(error, RuntimeError(.fileNotFound(
                for: "Nope.jpg", at: testsDirectory.appendingPathComponent("Nope.jpg")
            ), at: range))
            #else
            XCTAssertEqual(error, RuntimeError(.fileAccessRestricted(
                for: "Nope.jpg", at: testsDirectory
            ), at: range))
            #endif
        }
        #endif
    }

    func testBlankColorNameReportsSpecificError() throws {
        for name in ["", " "] {
            let argument = "\"\(name)\""
            let source = "color \(argument)"
            let range = try XCTUnwrap(source.range(of: argument))
            XCTAssertThrowsError(try evaluate(parse(source), delegate: nil)) { error in
                let error = error as? RuntimeError
                XCTAssertEqual(error?.message, "Color value cannot be blank")
                XCTAssertEqual(error?.range, range)
                XCTAssertNil(error?.hint)
            }
        }
    }

    func testMalformedHexColorStringsUseLiteralDiagnostics() throws {
        for (literal, strings) in [("#ff", ["ff", "#ff"]), ("#12345", ["12345", "#12345"]), ("#123Z", ["#123Z"])] {
            let literalError: ProgramError
            do {
                _ = try parse("color \(literal)")
                return XCTFail("Expected an invalid color literal")
            } catch {
                literalError = ProgramError(error)
            }
            for string in strings {
                let argument = "\"\(string)\""
                let source = "color \(argument)"
                let range = try XCTUnwrap(source.range(of: argument))
                XCTAssertThrowsError(try evaluate(parse(source), delegate: nil)) { error in
                    let error = ProgramError(error)
                    XCTAssertEqual(error.message, literalError.message)
                    XCTAssertEqual(error.hint, literalError.hint)
                    XCTAssertEqual(error.range, range)
                }
            }
        }
    }

    func testMisspelledColorNamesSuggestKnownColors() throws {
        for (command, name, hint) in [
            ("color", "blu", "Did you mean 'blue'?"),
            ("background", "gren", "Did you mean 'green', 'grey', or 'gray'?"),
        ] {
            let argument = "\"\(name)\""
            let source = "\(command) \(argument)"
            let range = try XCTUnwrap(source.range(of: argument))
            XCTAssertThrowsError(try evaluate(parse(source), delegate: nil)) { error in
                let error = error as? RuntimeError
                XCTAssertEqual(error?.message, "Unknown color value '\(name)'")
                XCTAssertEqual(error?.hint, hint)
                XCTAssertEqual(error?.range, range)
            }
        }
    }

    func testSetBackgroundTextureWithNonExistentInterpolatedPath() throws {
        let program = """
        background "Nope" 1 ".jpg"
        print background
        """
        #if targetEnvironment(simulator) || !os(iOS)
        let delegate = TestDelegate()
        let scene = try evaluate(parse(program), delegate: delegate)
        XCTAssertEqual(scene.warnings, ["Texture 'Nope1.jpg' not found on line 1."])
        #else
        let range = try XCTUnwrap(program.range(of: "\"Nope\" 1 \".jpg\""))
        let delegate = TestDelegate()
        XCTAssertThrowsError(try evaluate(parse(program), delegate: delegate)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            #if targetEnvironment(simulator) || !os(iOS)
            XCTAssertEqual(error, RuntimeError(.fileNotFound(
                for: "Nope1.jpg", at: testsDirectory.appendingPathComponent("Nope1.jpg")
            ), at: range))
            #else
            XCTAssertEqual(error, RuntimeError(.fileAccessRestricted(
                for: "Nope1.jpg", at: testsDirectory
            ), at: range))
            #endif
            XCTAssertEqual(error?.range, range)
        }
        #endif
    }

    func testSetBackgroundTextureToEmptyString() throws {
        let program = """
        background ""
        print background
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.clear])
    }

    func testBackgroundSetter() throws {
        let program = try parse("background red")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(context.background, .color(.red))
    }

    func testBackgroundGetter() throws {
        let program = try parse("background")
        XCTAssertThrowsError(try evaluate(program, delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.type, .missingArgument(
                for: "background",
                type: .colorOrTexture
            ))
        }
    }

    func testBackgroundInDefine() throws {
        let program = try parse("""
        background red
        define bg background
        print bg
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(context.background, .color(.red))
        XCTAssertEqual(delegate.log, [Color.red])
    }

    func testReturnBackgroundFromBlock() throws {
        let program = try parse("""
        define bg { background }
        background red
        print bg
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(context.background, .color(.red))
        XCTAssertEqual(delegate.log, [Color.red])
    }

    func testSetBackgroundInFunction() throws {
        let program = try parse("""
        define bg(color) {
            background color
            background
        }
        print bg(red)
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(context.background, .color(.red))
        XCTAssertEqual(delegate.log, [Color.red])
    }

    func testCameraBackground() throws {
        let program = """
        background red
        camera { background blue }
        background green
        """
        let scene = try evaluate(parse(program), delegate: nil)
        let camera = try XCTUnwrap(scene.cameras.first)
        XCTAssertEqual(camera.camera?.background, .color(.blue))
    }

    func testCameraBackgroundShadowing() throws {
        let program = """
        background red
        camera {
            background background 0.5
        }
        """
        let scene = try evaluate(parse(program), delegate: nil)
        let camera = try XCTUnwrap(scene.cameras.first)
        XCTAssertEqual(camera.camera?.background, .color(.red.withAlphaComponent(0.5)))
    }

    func testCameraBackgroundNotInherited() throws {
        let program = """
        background red
        camera {}
        """
        let scene = try evaluate(parse(program), delegate: nil)
        let camera = try XCTUnwrap(scene.cameras.first)
        XCTAssertNil(camera.camera?.background)
    }

    func testCameraBackgroundNotDefaultedToClear() throws {
        let program = """
        camera {}
        background red
        """
        let scene = try evaluate(parse(program), delegate: nil)
        let camera = try XCTUnwrap(scene.cameras.first)
        XCTAssertNil(camera.camera?.background)
    }

    // MARK: Font

    func testSetValidFont() throws {
        let program = try parse("font \"Courier\"")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(context.state.font, "Courier")
    }

    func testGetValidFont() throws {
        let program = """
        font "Courier"
        print font
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["Courier"])
    }

    func testSetValidFontWithStringInterpolation() throws {
        let program = try parse("font (\"Cou\" \"rier\")")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(context.state.font, "Courier")
    }

    func testSetValidFontWithStringInterpolationWithoutParens() throws {
        let program = try parse("font \"Cou\" \"rier\"")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(context.state.font, "Courier")
    }

    func testSetValidFontWithInterpolatedConstant() throws {
        let program = try parse("""
        define name "Cou" "rier"
        font name
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(context.state.font, "Courier")
    }

    func testSetValidFontWithUntrimmedSpace() throws {
        let program = try parse("font \" Courier \"")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(context.state.font, "Courier")
    }

    func testSetInvalidFont() throws {
        #if canImport(CoreGraphics)
        let program = try parse("font \"foo\"")
        let context = EvaluationContext(source: program.source, delegate: nil)
        try program.evaluate(in: context)
        XCTAssertEqual(context.warnings, ["Unknown font 'foo' on line 1."])
        XCTAssertEqual(context.state.font, "")
        #endif
    }

    func testSetEmptyFontString() throws {
        #if canImport(CoreGraphics)
        let program = try parse("font \"\"")
        let range = try XCTUnwrap(program.source.range(of: "\"\""))
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Font value cannot be blank")
            XCTAssertEqual(error?.range, range)
            guard case .unknownValue("", name: "font", options: _)? = error?.type else {
                XCTFail()
                return
            }
        }
        XCTAssertEqual(context.state.font, "")
        #endif
    }

    func testSetBlankFont() throws {
        #if canImport(CoreGraphics)
        let program = try parse("font \" \"")
        let range = try XCTUnwrap(program.source.range(of: "\" \""))
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Font value cannot be blank")
            XCTAssertEqual(error?.range, range)
            guard case .unknownValue("", name: "font", options: _)? = error?.type else {
                XCTFail()
                return
            }
        }
        XCTAssertEqual(context.state.font, "")
        #endif
    }

    func testSetFontWithFile() throws {
        #if canImport(CoreGraphics)
        let program = try parse("font \"EdgeOfTheGalaxyRegular-OVEa6.otf\"")
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(context.state.font, "Edge of the Galaxy Regular")
        #endif
    }

    // MARK: Fonts

    func testFontsList() throws {
        #if canImport(CoreGraphics)
        let program = try parse("print fonts")
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssert(delegate.log.contains("Times New Roman"))
        #endif
    }

    func testFontsListIncludesImportedFontFile() throws {
        #if canImport(CoreGraphics)
        let program = try parse("""
        font "EdgeOfTheGalaxyRegular-OVEa6.otf"
        print fonts
        """)
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssert(delegate.log.contains("Edge of the Galaxy Regular"))
        #endif
    }

    // MARK: Import

    func testImport() throws {
        let program = try parse("import \"File1.shape\"")
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        try? program.evaluate(in: context) // Throws file not found, but we can ignore
        XCTAssertEqual(delegate.imports, ["File1.shape"])
    }

    func testImportedFunctionErrorUsesItsDefinitionSource() throws {
        try withTemporaryImportFile("""
        define scaledCube(radius) {
            cube {
                size (10 / radius)
            }
        }
        """) { directory in
            try "define ribbonCutoutHeight 49".write(
                to: directory.appendingPathComponent("Variables.shape"),
                atomically: true,
                encoding: .utf8
            )
            let source = """
            import "Variables.shape"
            import "Imported.shape"

            scaledCube(ribbonCutoutHeight - 49)
            """
            let documentURL = directory.appendingPathComponent("Main.shape")
            let importedURL = directory.appendingPathComponent("Imported.shape")
            let program = try parse(source, at: documentURL)
            XCTAssertThrowsError(try evaluate(program, delegate: TestDelegate(directory: directory))) { error in
                let error = ProgramError(error)
                XCTAssertEqual(error.shapeFileURL(relativeTo: documentURL), importedURL)
                XCTAssertEqual(
                    error.messageAndLocation(with: source),
                    "Error in imported file 'Imported.shape': Values must be finite on line 3."
                )
                XCTAssertEqual(error.errorLineAndRange(with: source)?.line, "size (10 / radius)")
            }
        }
    }

    func testPathBooleanErrorHighlightsImportedPath() throws {
        try withTemporaryImportFile("""
        path {
            point 0
            point 1
        }
        """) { directory in
            let source = """
            difference {
                square
                import "Imported.shape"
            }
            """
            let documentURL = directory.appendingPathComponent("Main.shape")
            let importedURL = directory.appendingPathComponent("Imported.shape")
            let program = try parse(source, at: documentURL)
            XCTAssertThrowsError(try evaluate(program, delegate: TestDelegate(directory: directory))) { error in
                let error = ProgramError(error)
                XCTAssertEqual(error.shapeFileURL(relativeTo: documentURL), importedURL)
                XCTAssertEqual(error.errorLineAndRange(with: source)?.line, "path {")
            }
        }
    }

    func testImportWithTildePath() throws {
        #if os(macOS)
        let program = try parse("import \"~/Desktop/Example Model.stl\"")
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        context.state.baseURL = testsDirectory.appendingPathComponent("Document.shape")
        try? program.evaluate(in: context) // Throws file not found, but we can ignore
        XCTAssertEqual(delegate.imports, [
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Desktop/Example Model.stl").path,
        ])
        #endif
    }

    func testImportWithNonLeadingTilde() throws {
        let program = try parse("import \"Models/Example~Model.stl\"")
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        try? program.evaluate(in: context) // Throws file not found, but we can ignore
        XCTAssertEqual(delegate.imports, ["Models/Example~Model.stl"])
    }

    func testImportWithStringInterpolation() throws {
        let program = try parse("import (\"File\" 1 \".shape\")")
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        try? program.evaluate(in: context) // Throws file not found, but we can ignore
        XCTAssertEqual(delegate.imports, ["File1.shape"])
    }

    func testImportWithStringInterpolationWithoutParens() throws {
        let program = try parse("import \"File\" 1 \".shape\"")
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        try? program.evaluate(in: context) // Throws file not found, but we can ignore
        XCTAssertEqual(delegate.imports, ["File1.shape"])
    }

    func testImportWithOptionOverrides() throws {
        try withTemporaryImportFile("""
        option foo 1
        option bar 2
        print foo bar
        """) { directory in
            let program = try parse("""
            import "Imported.shape" {
                foo 5
                bar 6
            }
            """)
            let delegate = TestDelegate(directory: directory)
            let context = EvaluationContext(source: program.source, delegate: delegate)
            try program.evaluate(in: context)
            XCTAssertEqual(delegate.imports, ["Imported.shape"])
            XCTAssertEqual(delegate.log.logDescription, "5 6")
        }
    }

    func testImportWithOptionOverrideExpressions() throws {
        try withTemporaryImportFile("""
        option foo 1
        option swatch #fff
        print foo swatch
        """) { directory in
            let program = try parse("""
            define amount 4
            import "Imported.shape" {
                foo amount + 1
                swatch 1 0 0
            }
            """)
            let delegate = TestDelegate(directory: directory)
            let context = EvaluationContext(source: program.source, delegate: delegate)
            try program.evaluate(in: context)
            XCTAssertEqual(delegate.imports, ["Imported.shape"])
            XCTAssertEqual(delegate.log.logDescription, "5 (1 0 0)")
        }
    }

    func testImportExpression() throws {
        let program = try parse("define foo import \"File1.shape\"")
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        try? program.evaluate(in: context) // Throws file not found, but we can ignore
        XCTAssertEqual(delegate.imports, ["File1.shape"])
    }

    func testImportTexture() throws {
        let program = try parse("define foo import \"Stars1.jpg\"")
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        try program.evaluate(in: context)
        XCTAssertEqual(delegate.imports, ["Stars1.jpg"])
    }

    func testImportFont() throws {
        let program = try parse("define foo import \"EdgeOfTheGalaxyRegular-OVEa6.otf\"")
        let delegate = TestDelegate()
        let context = EvaluationContext(source: program.source, delegate: delegate)
        try program.evaluate(in: context)
        XCTAssertEqual(delegate.imports, ["EdgeOfTheGalaxyRegular-OVEa6.otf"])
    }

    // MARK: Command invocation

    func testInvokeCustomVoidFunctionInsideExpression() {
        let program = """
        define foo() {}
        print foo
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testInvokeCustomVoidFunctionWithParamInsideExpression() {
        let program = """
        define foo(bar) {}
        print foo(3)
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testCommandParameterPrecedence() throws {
        let program = """
        define foo(bar) {}
        print (4 + 5) / 3
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3])
    }

    func testFunctionWithDuplicateArgumentName() throws {
        let program = """
        define foo(a a) { a + a }
        print foo(1 2)
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? ParserError)
            XCTAssertEqual(error?.message, "Duplicate function parameter 'a'")
        }
    }

    // MARK: Block invocation

    func testInvokePrimitive() {
        let program = "cube { size 2 }"
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testInvokePrimitiveWithoutBlock() {
        let program = "cube"
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testInvokeDefineWithoutBlock() {
        let program = """
        define foo {}
        foo
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testInvokeBuilderWithoutBlock() {
        let program = "lathe"
        let range = program.endIndex ..< program.endIndex
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Missing argument")
            XCTAssertEqual(error, RuntimeError(
                .missingArgument(for: "lathe", type: "path or block"), at: range
            ))
        }
    }

    func testInvokeGroupWithoutBlock() {
        let program = "group"
        let range = program.endIndex ..< program.endIndex
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Missing argument")
            XCTAssertEqual(error, RuntimeError(
                .missingArgument(for: "group", type: "mesh or block"), at: range
            ))
        }
    }

    func testInvokeExtrudeWithSingleArgument() throws {
        let program = "extrude square"
        let scene = try evaluate(parse(program), delegate: nil)
        XCTAssertEqual(scene.children.first?.type, .extrude([], .default))
        XCTAssertEqual(scene.children.first?.children.map(\.type), [.square])
    }

    func testInvokeExtrudeWithSingleArgumentInParens() throws {
        let program = "extrude(square)"
        let scene = try evaluate(parse(program), delegate: nil)
        XCTAssertEqual(scene.children.first?.type, .extrude([], .default))
        XCTAssertEqual(scene.children.first?.children.map(\.type), [.square])
    }

    func testExtrusionAlignmentUsesEnumAndSupportsAxisAligned() throws {
        let cases: [(String, Path.Alignment)] = [
            ("", .default),
            ("alignment default", .default),
            ("alignment axis", .axis),
            ("alignment pathAlignment.tangent", .tangent),
            ("axisAligned true", .axis),
            ("axisAligned false", .tangent),
            ("axisAligned true\nalignment default", .default),
        ]
        for (setting, expected) in cases {
            let scene = try evaluate(parse("""
            extrude {
                square
                along path {
                    point 0 0 0
                    point 0 0 2
                    point 1 1 2
                }
                \(setting)
            }
            """), delegate: nil)
            guard case let .extrude(_, options) = scene.children.first?.type else {
                return XCTFail("Expected extrude geometry")
            }
            XCTAssertEqual(options.align, expected, setting)
        }
    }

    func testExtrudeAndLatheOffsetTheirGuides() throws {
        let scene = try evaluate(parse("""
        define guide path {
            point 0 0
            point 5 0
            point 5 5
        }
        extrude {
            square
            along guide
            offset 2 1 3
        }
        lathe {
            path {
                point 0 0
                point -0.25 0
                point -0.25 1
                point 0 1
            }
            along guide
            offset 2 1 3
        }
        """), delegate: nil)
        XCTAssertEqual(scene.children.count, 2)
        let expected = [Vector(2, 1, 3), Vector(4, 1, 3), Vector(4, 5, 3)]
        for shape in scene.children {
            let guides: [Path]
            switch shape.type {
            case let .extrude(_, options): guides = options.along
            case let .lathe(_, options): guides = options.along
            default: return XCTFail("Expected extrusion or lathe")
            }
            let points = try XCTUnwrap(guides.first).points
            XCTAssertEqual(points.count, expected.count)
            for (point, position) in zip(points, expected) {
                XCTAssertTrue(point.position.isApproximatelyEqual(to: position), "\(point.position) vs \(position)")
            }
        }
        XCTAssertTrue(scene.build { false })
        XCTAssertTrue(scene.children.allSatisfy { $0.mesh()?.isWatertight == true })
    }

    func testGuideOffsetJoinsSkewEdgesInThreeDimensions() {
        let guide = Path([
            .point(0, 0, 0),
            .point(2, 0, 0),
            .point(2, 2, 0),
            .point(2, 2, 2),
        ])
        let offset = guide.offsetGuide(by: [0, 1, 0], miterLimit: .infinity, isCancelled: { false })
        XCTAssertEqual(offset.points.map(\.position), [
            [0, 1, 0], [1, 1, 0], [1, 2, 0], [2, 3, 0], [2, 3, 2],
        ])
    }

    func testExtrudeAndLatheOffsetWithoutAGuideUsesLocalSpace() throws {
        for (builder, profile) in [
            ("extrude", "square"),
            ("lathe", "square { position -0.5 }"),
        ] {
            func bounds(offset: String) throws -> Bounds {
                let scene = try evaluate(parse("""
                \(builder) {
                    position 4 0 0
                    size 2
                    \(offset)
                    \(profile)
                }
                """), delegate: nil)
                return scene.geometry.exactBounds(with: .identity)
            }
            let original = try bounds(offset: "")
            XCTAssertFalse(original.isEmpty, builder)
            XCTAssertTrue(try bounds(offset: "offset 1 2 3").isApproximatelyEqual(
                to: original.translated(by: [2, 4, 6])
            ), builder)
        }
    }

    func testInvokeLatheWithAlongPath() throws {
        let program = """
        lathe {
            path {
                point 0 -0.5
                point 0.2 -0.4
                point 0.2 0.4
                point 0 0.5
            }
            along path {
                point 0 -1 0
                point 0 0 1
                point 0 1 0
            }
        }
        """
        let scene = try evaluate(parse(program), delegate: nil)
        guard case let .lathe(paths, options) = scene.children.first?.type else {
            return XCTFail("Expected lathe geometry, got \(String(describing: scene.children.first?.type))")
        }
        XCTAssertEqual(paths.count, 1)
        XCTAssertEqual(options.segments, 16)
        XCTAssertEqual(options.along.count, 1)
        XCTAssertEqual(options.along.first?.points.count, 3)
    }

    func testInvokeLatheAlongMultiplePathsWithoutParens() {
        let program = """
        lathe {
            path {
                point 0 -0.5
                point 0.2 -0.4
                point 0.2 0.4
                point 0 0.5
            }
            along circle square
        }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testInvokeLatheAlongMiterLimit() throws {
        for (prefix, setting, expected) in [
            ("", "miterLimit 1", MiterLimit.ratio(1)),
            ("", "mitreLimit 1", .ratio(1)),
            ("miterLimit 2", "", .ratio(2)),
            ("miterLimit 2", "miterLimit 1", .ratio(1)),
            ("miterLimit 2", "miterLimit infinity", .infinity),
            ("miterLimit 2", "miterLimit ()", .infinity),
        ] {
            let scene = try evaluate(parse("""
            \(prefix)
            lathe {
                \(setting)
                path {
                    point -0.1 1
                    point -0.1 0
                }
                along path {
                    point 0 -2
                    point 0 0
                    point 0.5 -1
                }
            }
            """), delegate: nil)
            guard case let .lathe(_, options) = scene.children.first?.type else {
                return XCTFail("Expected lathe geometry")
            }
            XCTAssertEqual(options.miterLimit, expected)
        }
    }

    func testInvokeExtrudeWithMiterLimit() throws {
        let program = """
        extrude {
            miterLimit 1
            square
            along path {
                point 0
                point 1
                point 1 1
            }
        }
        """
        let scene = try evaluate(parse(program), delegate: nil)
        guard case let .extrude(paths, options) = scene.children.first?.type else {
            return XCTFail("Expected extrude geometry, got \(String(describing: scene.children.first?.type))")
        }
        XCTAssertEqual(paths + (scene.children.first?.children.flatMap {
            $0.paths(pretransformed: true)
        } ?? []), [.square()])
        XCTAssertEqual(options.miterLimit, 1)
    }

    func testExtrudeTaperUsesUniformScale() throws {
        let scene = try evaluate(parse("""
        extrude {
            square { size 2 }
            taper 0.5
        }
        """), delegate: nil)
        let geometry = try XCTUnwrap(scene.children.first)
        guard case let .extrude(_, options) = geometry.type else {
            return XCTFail("Expected extrusion")
        }
        XCTAssertEqual(options.taper, [0.5, 0.5, 1])
        let encoded = try JSONEncoder().encode(options)
        XCTAssertEqual(try JSONDecoder().decode(ExtrudeOptions.self, from: encoded), options)
        XCTAssertNil(geometry.cachedMesh)
        XCTAssertTrue(scene.build { false })
        let mesh = scene.geometry.merged()
        XCTAssertTrue(mesh.isWatertight)
        XCTAssertEqual(mesh.signedVolume, 7 / 3, accuracy: 1e-8)
        XCTAssertEqual(geometry.exactBounds(with: .identity), mesh.bounds)
    }

    func testExtrudeTaperCombinesWithTwist() throws {
        let scene = try evaluate(parse("""
        extrude {
            square { size 2 }
            twist 0.5
            taper 0 0.75
        }
        """), delegate: nil)
        let geometry = try XCTUnwrap(scene.children.first)
        let transform = Transform(rotation: .roll(.degrees(30)))
        let bounds = geometry.exactBounds(with: transform)
        XCTAssertTrue(scene.build { false })
        let mesh = scene.geometry.merged()
        XCTAssertTrue(mesh.isWatertight)
        let top = mesh.polygons.flatMap(\.vertices).map(\.position).filter { $0.z == 0.5 }
        XCTAssertEqual(Bounds(top).size, [0, 1.5, 0])
        XCTAssertTrue(bounds.isApproximatelyEqual(to: mesh.transformed(by: transform).bounds))
    }

    func testExtrudeTaperRejectsNegativeScale() throws {
        let program = try parse("extrude { square\n taper -0.5 }")
        XCTAssertThrowsError(try evaluate(program, delegate: nil)) {
            XCTAssertEqual(($0 as? RuntimeError)?.message, "Extrusion taper must use finite, nonnegative scale factors")
        }
    }

    func testExtrudeTaperAlongClosedPath() throws {
        let scene = try evaluate(parse("""
        extrude {
            square { size 0.1 }
            along circle { size 4 }
            taper 0.5
        }
        """), delegate: nil)
        XCTAssertTrue(scene.build { false })
        let mesh = scene.geometry.merged()
        XCTAssertFalse(mesh.isEmpty)
        XCTAssertTrue(mesh.isWatertight)
        XCTAssertGreaterThan(mesh.signedVolume, 0)
    }

    func testExtrudeTaperAlongBentPath() throws {
        let scene = try evaluate(parse("""
        extrude {
            square { size 0.2 }
            taper 0.5 0.75
            twist 0.25
            along path {
                point 0 0
                point 2 0
                point 2 4
            }
        }
        """), delegate: nil)
        let geometry = try XCTUnwrap(scene.children.first)
        let bounds = geometry.exactBounds(with: .identity)
        XCTAssertTrue(scene.build { false })
        let mesh = scene.geometry.merged()
        XCTAssertTrue(mesh.isWatertight)
        XCTAssertTrue(bounds.isApproximatelyEqual(to: mesh.bounds))
        let end = try XCTUnwrap(mesh.polygons.first { $0.vertices.allSatisfy { $0.position.y == 4 } })
        XCTAssertEqual(end.area, 0.015, accuracy: 1e-8)
    }

    func testInvokeExtrudeWithMitreLimit() throws {
        let program = """
        extrude {
            mitreLimit 1
            square
            along path {
                point 0
                point 1
                point 1 1
            }
        }
        """
        let scene = try evaluate(parse(program), delegate: nil)
        guard case let .extrude(paths, options) = scene.children.first?.type else {
            return XCTFail("Expected extrude geometry, got \(String(describing: scene.children.first?.type))")
        }
        XCTAssertEqual(paths + (scene.children.first?.children.flatMap {
            $0.paths(pretransformed: true)
        } ?? []), [.square()])
        XCTAssertEqual(options.miterLimit, 1)
    }

    func testInvokeStraightExtrudeWithMiterLimitIgnoresMiterLimit() throws {
        let program = """
        extrude {
            miterLimit 1
            square
        }
        """
        let scene = try evaluate(parse(program), delegate: nil)
        XCTAssertEqual(scene.children.first?.type, .extrude([], .default))
        XCTAssertEqual(scene.children.first?.children.map(\.type), [.square])
    }

    func testInvokeExtrudeInheritsMiterLimit() throws {
        let program = """
        miterLimit 1
        extrude {
            square
            along path {
                point 0
                point 1
                point 1 1
            }
        }
        """
        let scene = try evaluate(parse(program), delegate: nil)
        guard case let .extrude(paths, options) = scene.children.first?.type else {
            return XCTFail("Expected extrude geometry, got \(String(describing: scene.children.first?.type))")
        }
        XCTAssertEqual(paths + (scene.children.first?.children.flatMap {
            $0.paths(pretransformed: true)
        } ?? []), [.square()])
        XCTAssertEqual(options.miterLimit, 1)
    }

    func testInvokeExtrudeInheritsMitreLimit() throws {
        let program = """
        mitreLimit 1
        extrude {
            square
            along path {
                point 0
                point 1
                point 1 1
            }
        }
        """
        let scene = try evaluate(parse(program), delegate: nil)
        guard case let .extrude(paths, options) = scene.children.first?.type else {
            return XCTFail("Expected extrude geometry, got \(String(describing: scene.children.first?.type))")
        }
        XCTAssertEqual(paths + (scene.children.first?.children.flatMap {
            $0.paths(pretransformed: true)
        } ?? []), [.square()])
        XCTAssertEqual(options.miterLimit, 1)
    }

    func testInvokeExtrudeOverridesInheritedMiterLimit() throws {
        let program = """
        miterLimit 1
        extrude {
            miterLimit 2
            square
            along path {
                point 0
                point 1
                point 1 1
            }
        }
        """
        let scene = try evaluate(parse(program), delegate: nil)
        guard case let .extrude(paths, options) = scene.children.first?.type else {
            return XCTFail("Expected extrude geometry, got \(String(describing: scene.children.first?.type))")
        }
        XCTAssertEqual(paths + (scene.children.first?.children.flatMap {
            $0.paths(pretransformed: true)
        } ?? []), [.square()])
        XCTAssertEqual(options.miterLimit, 2)
    }

    func testInvokeExtrudeResetsInheritedMiterLimit() throws {
        let program = """
        miterLimit 1
        extrude {
            miterLimit ()
            square
            along path {
                point 0
                point 1
                point 1 1
            }
        }
        """
        let scene = try evaluate(parse(program), delegate: nil)
        guard case let .extrude(paths, options) = scene.children.first?.type else {
            return XCTFail("Expected extrude geometry, got \(String(describing: scene.children.first?.type))")
        }
        XCTAssertEqual(paths + (scene.children.first?.children.flatMap {
            $0.paths(pretransformed: true)
        } ?? []), [.square()])
        XCTAssertEqual(options.miterLimit, .infinity)
    }

    func testInvokeExtrudeWithInheritedMiterLimitAppliesToMultipleExtrusions() throws {
        let program = """
        miterLimit 1
        extrude {
            square
            along path {
                point 0
                point 1
                point 1 1
            }
        }
        extrude {
            circle
            along path {
                point 0
                point 1
                point 1 1
            }
        }
        """
        let scene = try evaluate(parse(program), delegate: nil)
        XCTAssertEqual(scene.children.count, 2)
        for child in scene.children {
            guard case let .extrude(_, options) = child.type else {
                return XCTFail("Expected extrude geometry, got \(child.type)")
            }
            XCTAssertEqual(options.miterLimit, 1)
        }
    }

    func testInvokeExtrudeWithInheritedMiterLimitDoesNotAffectSimpleExtrusion() throws {
        let program = """
        miterLimit 1
        extrude square
        """
        let scene = try evaluate(parse(program), delegate: nil)
        XCTAssertEqual(scene.children.first?.type, .extrude([], .default))
        XCTAssertEqual(scene.children.first?.children.map(\.type), [.square])
    }

    func testMiterLimitGetterDistinguishesUnsetFromInfinity() throws {
        let delegate = TestDelegate()
        let program = """
        assert miterLimit = none
        miterLimit 1
        print miterLimit
        miterLimit infinity
        print miterLimit
        miterLimit ()
        assert miterLimit = none
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1, Double.infinity])
    }

    func testInvokeExtrudeWithMultipleArguments() throws {
        let program = "extrude square circle"
        let scene = try evaluate(parse(program), delegate: nil)
        XCTAssertEqual(scene.children.first?.type, .extrude([], .default))
        XCTAssertEqual(scene.children.first?.children.map(\.type), [
            .square,
            .circle(segments: 16),
        ])
    }

    func testInvokeExtrudeWithSingleArgumentInsideExpression() throws {
        let program = "extrude text \"foo\""
        let scene = try evaluate(parse(program), delegate: nil)
        #if canImport(CoreText)
        XCTAssertEqual(scene.children.first?.type, .extrude([], .default))
        XCTAssertEqual(scene.children.first?.children.count, 1)
        XCTAssertEqual(scene.children.first?.children.first?.paths(pretransformed: true).count, 3)
        #endif
    }

    func testInvokeExtrudeWithSingleArgumentOfWrongType() throws {
        let program = "extrude sphere"
        let range = try XCTUnwrap(program.range(of: "sphere"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error?.hint, "The argument for 'extrude' should be a path or block, not a mesh.")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "extrude",
                expected: "path or block",
                got: "mesh"
            ), at: range))
        }
    }

    func testInvokeXorWithMultipleArguments() throws {
        let program = "xor cube sphere"
        let scene = try evaluate(parse(program), delegate: nil)
        XCTAssertEqual(scene.children.first?.type, .xor)
        XCTAssertEqual(scene.children.first?.children.map(\.type), [
            .cube, .sphere(segments: 16),
        ])
    }

    func testInvokeBlockInExpressionWithMultipleArgumentsWithoutParens() throws {
        let program = "print xor cube sphere"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual((delegate.log.first as? Geometry)?.type, .xor)
    }

    func testInvokeBlockInExpressionWithMultipleArgumentsInParens() throws {
        let program = "print (xor cube sphere)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual((delegate.log.first as? Geometry)?.type, .xor)
    }

    func testInvokeTextInExpressionWithoutParens() throws {
        let program = "print 1 + text \"foo\""
        let range = try XCTUnwrap(program.range(of: "text"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Missing argument")
            XCTAssertEqual(error, RuntimeError(
                .missingArgument(for: "text", type: "text or block"),
                at: range.upperBound ..< range.upperBound
            ))
        }
    }

    func testInvokeTextInExpressionWithParensButWrongArgumentType() throws {
        let program = "print 1 + (text cube)"
        let range = try XCTUnwrap(program.range(of: "cube"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "text",
                expected: "text or block",
                got: "mesh"
            ), at: range))
        }
    }

    func testAttemptToExtrudeMesh() throws {
        let program = """
        extrude {
            cube
        }
        """
        let range = try XCTUnwrap(program.range(of: "cube"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unused value")
            XCTAssertEqual(error, RuntimeError(.unusedValue(type: "mesh"), at: range))
        }
    }

    func testExtrudeTextWithParens() throws {
        let program = """
        extrude {
            (text "foo")
        }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testExtrudeTextWithoutParens() throws {
        let program = """
        extrude {
            text "foo"
        }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testExtrudeAlongTextWithParens() throws {
        let program = """
        extrude {
            square { size 0.01 }
            along (text "foo")
        }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testExtrudeAlongTextWithoutParens() throws {
        let program = """
        extrude {
            square { size 0.01 }
            along text "foo"
        }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testExtrudeAlongMultiplePathsWithoutParens() {
        let program = """
        extrude {
            square { size 0.01 }
            along circle square
        }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testExtrudeAlongNumber() throws {
        let program = """
        extrude {
            square { size 0.01 }
            along 2
        }
        """
        let range = try XCTUnwrap(program.range(of: "2"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error?.hint, "The argument for 'along' should be a path, not a number.")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "along",
                expected: "path",
                got: "number"
            ), at: range))
        }
    }

    func testExtrudeAlongPathAndNumber() throws {
        let program = """
        extrude {
            square { size 0.01 }
            along square 2
        }
        """
        let range = try XCTUnwrap(program.range(of: "2"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            // TODO: this message isn't really ideal - need different handling for paths arguments
            XCTAssertEqual(error?.hint, "The second argument for 'along' should be a path, not a number.")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "along",
                index: 1,
                expected: "path",
                got: "number"
            ), at: range))
        }
    }

    func testBlockReturnsGroupedMeshes() throws {
        let program = try parse("""
        define foo {
            cube { size 0.5 }
            cube { size 0.8 }
        }
        foo
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(context.state.children.count, 1)
    }

    func testBlockReturningMixedMeshTupleIsNotGrouped() throws {
        let program = try parse("""
        define foo {
            cube
            1
        }
        print foo.count
        print foo.last
        """)
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(program, delegate: delegate))
        XCTAssertEqual(delegate.log, [2, 1])
    }

    func testBlockReturningMixedMeshTupleCannotBeNamed() throws {
        let program = """
        define foo {
            cube
            1
        }
        print foo { name "Foo" }.count
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Blocks that return a number value cannot be assigned a name")
            XCTAssertNil(error?.hint)
        }
    }

    func testBlockReturningPathInsidePath() throws {
        let program = try parse("""
        define foo {
            path {
                point 0 0
                point 1 0
                point 1 1
            }
        }
        path { foo }
        """)
        XCTAssertNoThrow(try evaluate(program, delegate: nil))
    }

    func testBlockThatReturnsMeshDoesNotAllowTransforms() throws {
        let program = try parse("""
        define foo {
            orientation 0.5
            cube
        }
        foo
        """)
        XCTAssertThrowsError(try evaluate(program, delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unexpected symbol 'orientation'")
            XCTAssertEqual(error?.hint, """
            The 'orientation' property is not available in this context. Did you mean 'rotate'?
            """)
        }
    }

    func testBlockThatReturnsPathDoesNotAllowTransforms() throws {
        let program = try parse("""
        define foo {
            orientation 0.5
            circle
        }
        foo
        """)
        XCTAssertThrowsError(try evaluate(program, delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unexpected symbol 'orientation'")
            XCTAssertEqual(error?.hint, """
            The 'orientation' property is not available in this context. Did you mean 'rotate'?
            """)
        }
    }

    func testBlockThatReturnsPathsDoesNotAllowTransforms() throws {
        let program = try parse("""
        define foo {
            orientation 0.5
            text "hello"
        }
        foo
        """)
        XCTAssertThrowsError(try evaluate(program, delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unexpected symbol 'orientation'")
            XCTAssertEqual(error?.hint, """
            The 'orientation' property is not available in this context. Did you mean 'rotate'?
            """)
        }
    }

    func testBlockThatReturnsStringDoesNotAllowTransforms() throws {
        let program = try parse("""
        define foo {
            orientation 0.5
            "hello"
        }
        print foo
        """)
        XCTAssertThrowsError(try evaluate(program, delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unexpected symbol 'orientation'")
            XCTAssertEqual(error?.hint, """
            The 'orientation' property is not available in this context. Did you mean 'rotate'?
            """)
        }
    }

    func testBlockThatReturnsMeshAllowsChildTransforms() throws {
        let program = try parse("""
        define foo {
            rotate 0.5
            cube
        }
        foo
        """)
        let geometry = try evaluate(program, delegate: nil).children.first
        XCTAssertEqual(geometry?.transform.rotation, .roll(.halfturns(0.5)))
    }

    func testBlockThatReturnsPathAllowsChildTransforms() throws {
        let program = try parse("""
        define foo {
            rotate 0.25
            square
        }
        foo
        """)
        let geometry = try evaluate(program, delegate: nil).children.first
        XCTAssertEqual(geometry?.transform.rotation, .roll(.halfturns(0.25)))
        XCTAssertEqual(geometry?.path(pretransformed: true), Path.square().rotated(by: .roll(.halfturns(0.25))))
    }

    func testBlockThatReturnsPathsAllowsChildTransforms() throws {
        let program = try parse("""
        define foo {
            rotate 0.5
            text "hello"
        }
        foo
        """)
        let paths = try evaluate(program, delegate: nil).children.flatMap { $0.paths(pretransformed: true) }
        #if canImport(CoreText)
        XCTAssertEqual(paths, Path.text("hello").rotated(by: .roll(.halfturns(0.5))))
        #endif
    }

    func testBlockThatReturnsStringDoesNotAllowChildTransforms() throws {
        let program = try parse("""
        define foo {
            rotate 0.5
            "hello"
        }
        print foo
        """)
        // TODO: ideally we'd not allow this since it's meaningless
        XCTAssertNoThrow(try evaluate(program, delegate: nil))
    }

    func testBlockThatReturnsMeshIsTransformable() throws {
        let program = try parse("""
        define foo {
            cube
        }
        foo {
            orientation 0.5
            position 1
        }
        """)
        let cube = try evaluate(program, delegate: nil).children.first
        XCTAssertEqual(cube?.transform.rotation, .roll(.halfturns(0.5)))
    }

    func testBlockThatReturnsPathIsTransformable() throws {
        let program = try parse("""
        define foo {
            square
        }
        foo {
            orientation 0.25
            position 1
        }
        """)
        let geometry = try evaluate(program, delegate: nil).children.first
        XCTAssertEqual(geometry?.transform.rotation, .roll(.halfturns(0.25)))
        XCTAssertEqual(
            geometry?.path(pretransformed: true),
            Path.square().rotated(by: .roll(.halfturns(0.25))).translated(by: .unitX)
        )
    }

    func testBlockThatReturnsPathsIsTransformable() throws {
        let program = try parse("""
        define foo {
            text "hello"
        }
        foo {
            orientation 0.5
            position 1
        }
        """)
        let paths = try evaluate(program, delegate: nil).children.flatMap { $0.paths(pretransformed: true) }
        #if canImport(CoreText)
        XCTAssertEqual(paths, Path.text("hello").rotated(by: .roll(.halfturns(0.5))).translated(by: .unitX))
        #endif
    }

    func testBlockThatReturnsStringIsNotTransformable() throws {
        let program = try parse("""
        define foo {
            "hello"
        }
        print foo {
            orientation 0.5
            position 1
        }
        """)
        XCTAssertThrowsError(try evaluate(program, delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unexpected symbol 'orientation'")
            XCTAssertEqual(error?.hint, "The 'orientation' property is not available in this context.")
        }
    }

    func testBlockWithoutChildrenDoesNotSupportChildTransforms() throws {
        let program = try parse("""
        define foo {
            cube
        }
        foo {
            rotate 0.5
            translate 1
        }
        """)
        XCTAssertThrowsError(try evaluate(program, delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unexpected symbol 'rotate'")
            XCTAssertEqual(error?.hint, """
            The 'rotate' command is not available in this context. Did you mean 'orientation'?
            """)
        }
    }

    func testBlockWithNumericChildrenDoesNotSupportChildTransforms() throws {
        let program = try parse("""
        define foo {
            children + 3
        }
        foo {
            rotate 0.5
            translate 1
        }
        """)
        XCTAssertThrowsError(try evaluate(program, delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unexpected symbol 'rotate'")
            XCTAssertEqual(error?.hint, "The 'rotate' command is not available in this context.")
        }
    }

    func testBlockWithChildShapesSupportsChildTransforms() throws {
        let program = try parse("""
        define foo {
            union children
        }
        foo {
            rotate 0.5
            translate 1
            cube
        }
        """)
        XCTAssertNoThrow(try evaluate(program, delegate: nil))
    }

    func testBlockWithChildPointsSupportsChildTransforms() throws {
        let program = try parse("""
        define foo {
            path {
                children
            }
        }
        foo {
            color red
            point 0 0
            translate 1
            curve 0 0
            translate 0 1
            point 0 0
        }
        """)
        XCTAssertNoThrow(try evaluate(program, delegate: nil))
    }

    func testBlockWithUnknownChildTypesSupportsChildTransforms() throws {
        let program = try parse("""
        define foo {
            children
        }
        foo {
            rotate 0.5
            translate 1
        }
        """)
        XCTAssertNoThrow(try evaluate(program, delegate: nil))
    }

    func testBlockArgumentFunctionDoesNotInheritChildTransform() throws {
        let program = try parse("""
        define unitSquare() {
            square
        }
        define shape {
            translate -0.5
            fill unitSquare()
        }
        print shape.bounds.center.x
        """)
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(program, delegate: delegate))
        XCTAssertEqual(delegate.log.first as? Double, -0.5)
    }

    func testNestedBlockPosition() throws {
        let program = try parse("""
        define foo {
            cylinder {
                size (10 + 0.1 * 2)  20
                position 0  (20 / 2)
            }
            cylinder {
                size (10 * 1.5 + 0.1 * 2)  (20 / 2)
                position 0  (20 - 20 / 4)
            }
        }

        define bar {
            foo {
                position 17
            }
            foo {
                position 0
            }
        }

        bar {
            position 0  0  (108 / 2)
        }
        """)
        XCTAssertNoThrow(try evaluate(program, delegate: nil))
    }

    func testRadiansConvertedToSizeAndPosition() throws {
        let program = try parse("""
        define ROD_DIAMETER    10
        define BASE_THICKNESS  20

        sphere {
            size (ROD_DIAMETER / (pi / 2))
            position (ROD_DIAMETER / (pi / 2))  (BASE_THICKNESS / 2)
        }
        """)
        let scene = try evaluate(program, delegate: nil)
        let sphere = try XCTUnwrap(scene.children.first)
        let diameter = 20 / Double.pi
        XCTAssertEqual(sphere.transform.scale, Vector(size: diameter))
        XCTAssertEqual(sphere.transform.translation, Vector(diameter, 10, 0))
    }

    // MARK: Rotation / orientation

    func testRotateWithHalfTurns() throws {
        let program = """
        cube {
            orientation 1
            print orientation
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Rotation.roll(.pi)])
    }

    func testRotateWithAxisAngle() throws {
        let program = """
        cube {
            orientation 0.5 0 1 0
            print orientation
        }
        """
        let expected = try XCTUnwrap(Rotation(axis: .unitY, angle: .halfturns(0.5)))
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [expected])
    }

    func testRotateWithAngleAndVector() throws {
        let program = """
        cube {
            orientation 0.5 (0 1 0)
            print orientation
        }
        """
        let expected = try XCTUnwrap(Rotation(axis: .unitY, angle: .halfturns(0.5)))
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [expected])
    }

    func testRotateWithVectorAndAngle() throws {
        let program = """
        cube {
            orientation (0 1 0) 0.5
            print orientation
        }
        """
        let expected = try XCTUnwrap(Rotation(axis: .unitY, angle: .halfturns(0.5)))
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [expected])
    }

    func testRotateWithAxisAngleRejectsRadiansInAnglePosition() throws {
        let program = """
        cube {
            orientation pi 1 0 0
        }
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.type, .typeMismatch(
                for: "orientation",
                index: 0,
                expected: "angle in half-turns",
                got: "angle in radians"
            ))
            XCTAssertEqual(
                error?.hint,
                "The first argument for 'orientation' should be an angle in half-turns, not an angle in radians."
            )
        }
    }

    func testRotateWithTaggedAxisCoordinatesMatchesVectorForm() {
        let program = """
        define turn rotation(0.5)
        cube {
            orientation 0.5 0 turn.roll (pi / 2)
            print orientation
            orientation 0.5 (0 turn.roll (pi / 2))
            print orientation
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log.count, 2)
        XCTAssertEqual(delegate.log.first, delegate.log.last)
    }

    func testRotateWithAxisAngleRejectsRotationInAxisPosition() throws {
        let program = """
        define turn rotation(0.5)
        cube {
            orientation 1 0 0 turn
        }
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.type, .typeMismatch(
                for: "orientation",
                index: 3,
                expected: "number",
                got: "rotation"
            ))
            XCTAssertEqual(
                error?.hint,
                "The fourth argument for 'orientation' should be a number, not a rotation."
            )
        }
    }

    func testRotateWithAxisAngleRejectsZeroAxis() throws {
        let program = """
        define turn rotation(0.5)
        cube {
            orientation 1 0 (pi - pi) turn.yaw
        }
        """
        let range = try XCTUnwrap(program.range(of: "0 (pi - pi) turn.yaw"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .zeroAxisVector, at: range
            ))
            XCTAssertEqual(error?.message, "Axis vector must be nonzero")
            XCTAssertNil(error?.hint)
        }
    }

    func testRotateCommandWithAxisAngle() throws {
        let program = try parse("""
        define foo {
            rotate 0.5 0 1 0
            cube
        }
        foo
        """)
        let expected = try XCTUnwrap(Rotation(axis: .unitY, angle: .halfturns(0.5)))
        let geometry = try evaluate(program, delegate: nil).children.first
        XCTAssertEqual(geometry?.transform.rotation, expected)
    }

    func testRotateCommandWithVectorAndAngle() throws {
        let program = try parse("""
        define foo {
            rotate (0 1 0) 0.5
            cube
        }
        foo
        """)
        let expected = try XCTUnwrap(Rotation(axis: .unitY, angle: .halfturns(0.5)))
        let geometry = try evaluate(program, delegate: nil).children.first
        XCTAssertEqual(geometry?.transform.rotation, expected)
    }

    func testRotateCommandWithAngleAndVector() throws {
        let program = try parse("""
        define foo {
            rotate 0.5 (0 1 0)
            cube
        }
        foo
        """)
        let expected = try XCTUnwrap(Rotation(axis: .unitY, angle: .halfturns(0.5)))
        let geometry = try evaluate(program, delegate: nil).children.first
        XCTAssertEqual(geometry?.transform.rotation, expected)
    }

    func testRotateWithRadians() throws {
        for (angle, index, expectedType) in [("pi", -1, "rotation"), ("abs(pi)", 0, "angle in half-turns")] {
            let program = """
            cube {
                orientation \(angle)
                print orientation
            }
            """
            XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
                let error = try? XCTUnwrap(error as? RuntimeError)
                XCTAssertEqual(error?.type, .typeMismatch(
                    for: "orientation",
                    index: index,
                    expected: expectedType,
                    got: "angle in radians"
                ))
            }
        }
    }

    // MARK: Ranges

    func testRange() {
        let program = "print 0 to 3"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [RangeValue(from: 0, to: 3)])
    }

    func testInvalidRange() {
        let program = "print 4 to 3"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [RangeValue(from: 4, to: 3)])
    }

    func testNegativeRange() {
        let program = "print -3 to -2"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [RangeValue(from: -3, to: -2)])
    }

    func testFloatRange() {
        let program = "print 0.5 to 1.5"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [RangeValue(from: 0.5, to: 1.5)])
    }

    func testRangeWithStep() {
        let program = "print 0.5 to 1.5"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [RangeValue(from: 0.5, to: 1.5)])
    }

    func testRangePrecedence() throws {
        let program = "print 1 + 2 to 5 * 3 step 1 + 1"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, try [XCTUnwrap(RangeValue(from: 3, to: 15, step: 2))])
    }

    func testRangeWithNonNumericStartValue() throws {
        let program = "define range \"foo\" to 10"
        let range = try XCTUnwrap(program.range(of: "\"foo\""))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "to",
                index: 0,
                expected: "number",
                got: "string"
            ), at: range))
        }
    }

    func testRangeWithNonNumericEndValue() throws {
        let program = "define range 1 to \"bar\""
        let range = try XCTUnwrap(program.range(of: "\"bar\""))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "to",
                index: 1,
                expected: "number",
                got: "string"
            ), at: range))
        }
    }

    func testRangeWithNonNumericStepValue() throws {
        let program = "define range 1 to 5 step \"foo\""
        let range = try XCTUnwrap(program.range(of: "\"foo\""))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error?.hint, "The right operand for 'step' should be a number, not a string.")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "step",
                index: 1,
                expected: "number",
                got: "string"
            ), at: range))
        }
    }

    func testRangeWithZeroStepValue() throws {
        let program = "define range 1 to 5 step 0"
        let range = try XCTUnwrap(program.range(of: "0"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Step value must be nonzero")
            XCTAssertEqual(error, RuntimeError(.custom("Step value must be nonzero"), at: range))
        }
    }

    func testRangeExtendedByStepValue() throws {
        let program = """
        define range 1 to 5
        print range step 2
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, try [XCTUnwrap(RangeValue(from: 1, to: 5, step: 2))])
    }

    func testRangeWithStepExtendedByDifferentStepValue() throws {
        let program = """
        define range 1 to 5 step 3
        print range step 2
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, try [XCTUnwrap(RangeValue(from: 1, to: 5, step: 2))])
    }

    // MARK: Partial ranges

    func testPartialRange() {
        let program = """
        define range from 5
        print range
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [RangeValue(from: 5, to: nil)])
    }

    func testPartialRangeWithStep() throws {
        let program = """
        define range from 5 step 2
        print range
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, try [XCTUnwrap(RangeValue(from: 5, to: nil, step: 2))])
    }

    func testPartialRangeWithNegativeStep() {
        let program = """
        define range from 2 step -1
        define values 1 2 3 4
        print values[range]
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3, 2, 1])
    }

    func testValuesInNegativePartialRange() {
        let program = """
        define range from 5 step -1
        print 5 in range
        print 0 in range
        print 6 in range
        print -5000 in range
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true, true, false, true])
    }

    // MARK: For loops

    func testForLoopWithIndex() {
        let program = "for i in 1 to 3 { print i }"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1, 2, 3])
    }

    func testForLoopWithoutIndex() {
        let program = "for 1 to 3 { print 0 }"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0, 0, 0])
    }

    func testForLoopWithInvalidRange() {
        let program = "for 3 to 1 { print 0 }"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [])
    }

    func testForLoopWithNegativeRange() {
        let program = "for i in -3 to -2 { print i }"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [-3, -2])
    }

    func testForLoopWithFloatRange() {
        let program = "for i in 0.5 to 1.5 { print i }"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.5, 1.5])
    }

    func testForLoopWithFloatStep() {
        let program = "for i in 0 to 1 step 0.5 { print i }"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0, 0.5, 1])
    }

    func testForLoopWithPath() throws {
        let program = """
        define p path {
            point 0
            point 0.2
            point 1
        }
        for point in p { print point.position }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        let points = try XCTUnwrap(delegate.log as? [Vector])
        XCTAssertEqual(points.count, 3)
        for (point, x) in zip(points, [0.0, 0.2, 1]) {
            XCTAssertEqual(point.x, x, accuracy: 1e-8)
        }
    }

    func testPathLengthOption() {
        let program = """
        define p path {
            length 10
            position 3 4
            point 1 0
            point 3 0
        }
        print p.length
        for point in p { print point.position }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log.first as? Double, 10)
        XCTAssertEqual(Array(delegate.log.dropFirst()) as? [Vector], [[8, 4], [18, 4]])
    }

    func testPathLengthAndSizeAreMutuallyExclusive() {
        for properties in ["length 10\nsize 2", "size 2\nlength 10", "size 1\nlength 10"] {
            let program = """
            path {
                \(properties)
                point 0
                point 1
            }
            """
            XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
                XCTAssertEqual((error as? RuntimeError)?.message, "Path cannot have both length and size")
            }
        }
    }

    func testPathLengthAllowsNestedSize() {
        let program = """
        define p path {
            length 8
            path {
                size 2
                point 0
                point 1
            }
        }
        print p.length
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [8])
    }

    func testPathLengthAllowsParentSize() {
        let program = """
        define p path {
            size 2
            path {
                length 3
                point 0
                point 1
            }
        }
        print p.length
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [6])
    }

    func testForLoopWithPathStep() {
        let program = """
        define p path {
            point 0
            point 0.2
            point 1
        }
        for point in p step 0.25 { print point.position }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log as? [Vector], [[0, 0], [0.25, 0], [0.5, 0], [0.75, 0], [1, 0]])
    }

    func testForLoopWithHullPathStep() throws {
        let program = """
        define outlineFor(radius) {
            hull {
                circle {
                    position -1 0
                    size radius * 2
                }
                circle {
                    position 1 0
                    size radius * 2
                }
            }
        }
        define outline outlineFor(0.5)
        define samples for sample in outline step 0.2 { sample.position }
        print samples.count
        print outline.length
        """
        let delegate = TestDelegate()
        _ = try evaluate(parse(program), delegate: delegate)
        let count = try XCTUnwrap(delegate.log[0] as? Double)
        let length = try XCTUnwrap(delegate.log[1] as? Double)
        XCTAssertEqual(count, ceil(length / 0.2))
    }

    func testForLoopWithNegativePathStep() throws {
        let program = """
        define p path {
            point 0
            point 1
        }
        for point in p step -0.4 { print point.position }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        let points = try XCTUnwrap(delegate.log as? [Vector])
        XCTAssertEqual(points.count, 3)
        for (point, x) in zip(points, [1.0, 0.6, 0.2]) {
            XCTAssertEqual(point.x, x, accuracy: 1e-8)
        }
    }

    func testForLoopWithClosedPathStep() {
        let program = """
        define p path {
            point 0 0
            point 1 0
            point 1 1
            point 0 1
            point 0 0
        }
        for point in p.points.allButLast step 1 { print point.position }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log as? [Vector], [[0, 0], [1, 0], [1, 1], [0, 1]])
    }

    func testForLoopWithPathStepInDefinition() {
        let program = """
        define sample(p) {
            for point in p step 0.5 { print point.position }
        }
        sample path {
            point 0
            point 1
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log as? [Vector], [[0, 0], [0.5, 0], [1, 0]])
    }

    func testForLoopWithZeroPathStep() {
        let program = "for point in (path { point 0 }) step 0 { print point }"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            XCTAssertEqual((error as? RuntimeError)?.message, "Step value must be nonzero")
        }
    }

    func testForLoopWithDecimalPathStep() throws {
        let program = """
        define p path {
            point 0
            point 1
        }
        for point in p step 0.1 { print point.position.x }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        let values = try XCTUnwrap(delegate.log as? [Double])
        XCTAssertEqual(values.count, 11)
        for (i, value) in values.enumerated() {
            XCTAssertEqual(value, Double(i) / 10, accuracy: 1e-8)
        }
    }

    func testForLoopWithPathPrimitive() {
        let program = """
        for point in square { print point.position }
        for point in square.points.allButLast step 1 { print point.position }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log.count, 8)
    }

    func testSteppedPathReturnsPointsWithOriginalOrientations() throws {
        let program = """
        define samples square.points.allButLast step 2
        print samples.count
        for point in samples { print point }
        """
        let delegate = TestDelegate()
        _ = try evaluate(parse(program), delegate: delegate)
        XCTAssertEqual(delegate.log.first, 2)
        let path = Path.square()
        for (index, value) in delegate.log.dropFirst().enumerated() {
            XCTAssertEqual(value as? PathPoint, path.points[index * 2])
        }
    }

    func testClosedPathIterationOmitsClosingPointButPointsRetainsIt() throws {
        let program = """
        define p path {
            square
            square { position 2 }
        }
        define vertices for point in p { point }
        print vertices.count
        print p.points.count
        define storedPoints for point in square.points { point }
        print storedPoints.count
        """
        let delegate = TestDelegate()
        _ = try evaluate(parse(program), delegate: delegate)
        XCTAssertEqual(delegate.log, [8, 10, 5])
    }

    func testForLoopWithEmptyAndSinglePointPaths() {
        let program = """
        define empty path {}
        define single path { point 2 3 }
        for point in empty { print point.position }
        for point in empty step 0.1 { print point.position }
        for point in single { print point.position }
        for point in single step 0.1 { print point.position }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log as? [Vector], [[2, 3], [2, 3]])
    }

    func testForLoopWithSubpathStep() {
        let program = """
        define p path {
            path {
                point 0 0
                point 1 0
                point 1 1
                point 0 1
                point 0 0
            }
            path {
                point 10 0
                point 11 0
                point 11 1
                point 10 1
                point 10 0
            }
        }
        define points for point in p { point }
        for point in points step 3 { print point.position }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log as? [Vector], [[0, 0], [0, 1], [11, 1]])
    }

    func testForLoopWithNonRangeExpression() throws {
        let program = "for 1 { print i }"
        let range = try XCTUnwrap(program.range(of: "1"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "loop bounds",
                expected: "list, object, path, or range",
                got: "number"
            ), at: range))
        }
    }

    func testForLoopWithNonRangeExpression2() throws {
        let program = "for i in \"foo\" { print i }"
        let range = try XCTUnwrap(program.range(of: "\"foo\""))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "loop bounds",
                expected: "list, object, path, or range",
                got: "string"
            ), at: range))
        }
    }

    func testForLoopWithTuple() {
        let program = "for i in (3 1 4 1 5) { print i }"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3, 1, 4, 1, 5])
    }

    func testForLoopWithSingleElementTuple() {
        let program = "for i in (5) { print i }"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5])
    }

    func testForLoopWithEmptyTuple() {
        let program = "for i in () { print i }"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [])
    }

    func testForLoopWithNonNumericTuple() {
        let program = "for i in (\"hello\" \"world\") { print i }"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["hello", "world"])
    }

    func testForLoopWithRangeVariable() {
        let program = """
        define range 1 to 3
        for i in range { print i }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1, 2, 3])
    }

    func testForLoopWithRangeVariableAndNoIndex() {
        let program = """
        define range 1 to 3
        for range { print "a" }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["a", "a", "a"])
    }

    func testForLoopWithRangeVariableExtendedByStepValue() {
        let program = """
        define range 1 to 5
        for i in range step 2 { print i }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1, 3, 5])
    }

    func testForLoopWithRangeVariableExtendedByStepValueAndNoIndex() {
        let program = """
        define range 1 to 5
        for range step 2 { print "a" }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["a", "a", "a"])
    }

    func testForLoopWithTupleVariable() {
        let program = """
        define values 3 1 4 1 5
        for i in values { print i }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3, 1, 4, 1, 5])
    }

    func testForLoopWithSingleElementVariable() {
        let program = """
        define values 3
        for i in values { print i }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3])
    }

    func testForLoopWithExpressionInLoopRange() {
        let program = """
        define i 2
        for i + 1 to 3 + 2 step 2 - 1 { print "a" }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["a", "a", "a"])
    }

    func testForLoopWithColorProperty() throws {
        let program = "for i in color { print i }"
        let range = try XCTUnwrap(program.range(of: "color"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error?.hint, "The loop bounds should be a list, object, path, or range, not a color.")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "loop bounds",
                expected: "list, object, path, or range",
                got: "color"
            ), at: range))
        }
    }

    func testForLoopOverFunctionResultAppliesChildTransforms() throws {
        let program = """
        define shapes() {
            for i in 1 to 3 {
                cube
            }
        }
        for shape in shapes() {
            shape
            translate 0.2
        }
        """
        let scene = try evaluate(parse(program), delegate: nil)
        XCTAssertEqual(scene.children.count, 3)
        for (index, child) in scene.children.enumerated() {
            XCTAssertEqual(child.transform.translation.x, 0.2 * Double(index), accuracy: 1e-10)
            XCTAssertEqual(child.transform.translation.y, 0, accuracy: 1e-10)
            XCTAssertEqual(child.transform.translation.z, 0, accuracy: 1e-10)
        }
    }

    func testPrintTo() {
        let program = """
        define to 5
        print to
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? ParserError)
            guard case .unexpectedToken(_, expected: "end value") = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testPrintToInParens() {
        let program = """
        define to 5
        print (to)
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5])
    }

    func testForLoopRangePrecision() {
        for i in 1 ... 100 {
            let program = """
            define a \(i)
            define b 8
            define c (b/a)
            for i in 1 to b + (1 - c) step c {
                print(i)
            }
            """
            let delegate = TestDelegate()
            XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
            XCTAssertEqual(delegate.log.count, i)
        }
    }

    func testValueInRange() {
        let program = """
        define range -1 to 4
        print 1.5 in range
        print -1 in range
        print 4.0001 in range
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true, true, false])
    }

    func testValueInReverseRange() {
        let program = """
        define range 4 to 0
        print 1 in range
        print -1 in range
        print -4.0001 in range
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [false, false, false])
    }

    func testValueInNegativeRange() {
        let program = """
        define range 0 to -4
        print 1 in range
        print -1 in range
        print -4.0001 in range
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [false, false, false])
    }

    func testValueInRangeWithStep() {
        let program = """
        define range 0 to 4 step 1
        print 1.5 in range
        print 1 in range
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [false, true])
    }

    func testValueInFloatRangeWithStep() {
        let program = """
        define range 0.5 to 4 step 1
        print 1.5 in range
        print 1 in range
        print 3.5 in range
        print 4 in range
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true, false, true, false])
    }

    func testValueInNegativeRangeWithStep() {
        let program = """
        define range 0 to -4 step -1
        print 0 in range
        print 1 in range
        print -1 in range
        print -4 in range
        print -4.0001 in range
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true, false, true, true, false])
    }

    func testValueInRangeWithFractionalStep() {
        let program = """
        define range 0 to 4 step 0.5
        print 1.5 in range
        print 1 in range
        print 0.49 in range
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true, true, false])
    }

    // MARK: If/else

    func testIfTrue() {
        let program = "if true { print true }"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testIfFalse() {
        let program = "if false { print true }"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [])
    }

    func testIfFalseElse() {
        let program = "if false { print true } else { print false }"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [false])
    }

    func testIfColor() throws {
        let program = "if red { print i }"
        let range = try XCTUnwrap(program.range(of: "red"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error?.hint, "The if condition should be a boolean, not a color.")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "if condition",
                expected: "boolean",
                got: "color"
            ), at: range))
        }
    }

    func testIfNot() {
        let program = "if not 3 < 1 { print true }"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testIfInRange() {
        let program = "if 1 in 0 to 4 { print true }"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testIfInTuple() {
        let program = "if 3 in (1 2 3) { print true }"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testIfKeyInObject() {
        let program = """
        define foo object {
            a 1
            b 2
        }
        if "a" in foo { print true }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testIfKeyInVector() {
        let program = """
        define vector 1 2 3
        if "x" in vector { print true }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testIfWithMisspelledElse() {
        let program = "if true {} els {}"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unknown symbol 'els'")
            XCTAssertEqual(error?.hint, "Did you mean 'else'?")
        }
    }

    func testIfWithMisspelledElseIf() {
        let program = "if true {} els if false {}"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unknown symbol 'els'")
            XCTAssertEqual(error?.hint, "Did you mean 'else'?")
        }
    }

    func testIfWithMisspelledElseIf2() {
        let program = "if true {} elsif false {}"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unknown symbol 'elsif'")
            XCTAssertEqual(error?.hint, "Did you mean 'else'?")
        }
    }

    // MARK: Switch/case

    func testSwitchCase() {
        let program = """
        switch 3 {
        case 1
            print("a")
        case 3
            print("b")
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["b"])
    }

    func testSwitchCaseNoElse() {
        let program = """
        switch 5 {
        case 1
            print("a")
        case 3
            print("b")
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [])
    }

    func testSwitchCaseElse() {
        let program = """
        switch 1 {
        case 1
            print("a")
        case 3
            print("b")
        else
            print("c")
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["a"])
    }

    func testSwitchCaseElse2() {
        let program = """
        switch 5 {
        case 1
            print("a")
        case 3
            print("b")
        else
            print("c")
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["c"])
    }

    func testSwitchCaseGrouping() {
        let program = """
        switch 4 {
        case 1 2
            print("a")
        case 3 4 5
            print("b")
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["b"])
    }

    func testSwitchInlineBodyRunsOnlyForTheMatchingCase() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        switch 2 {
        case 1 print "unmatched"
        case (2 3) print "matched"
        case 4 print "unmatched"
        }
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["matched"])
    }

    func testSwitchPreservesAnEmptyParenthesizedTuplePattern() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        switch (false true) {
        case (false true)
        else print "unmatched"
        }
        """), delegate: delegate)
        XCTAssertTrue(delegate.log.isEmpty)
    }

    func testSwitchCaseRangeMatchesAnglesAsNumbers() {
        let program = """
        define turn rotation(0.5)
        for value in (turn.roll (pi / 8)) {
            switch value {
            case 0.25 to 0.75
                print "matched"
            }
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["matched", "matched"])
    }

    func testSwitchTruthTable() {
        let program = """
        define values (
            (false false)
            (true false)
            (false true)
            (true true)
        )
        for value in values {
            switch value {
            case (false false)
                print 1
            case (true false)
                print 2
            case (false true)
                print 3
            case (true true)
                print 4
            }
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1, 2, 3, 4])
    }

    func testEmptySwitch() {
        let program = """
        switch 1 {
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [])
    }

    func testSwitchDefaultSyntaxError() {
        let program = """
        switch 1 {
        case 1
            print "1"
        case 2
            print "2"
        default
            print "?"
        }
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("default", _) = error?.type else {
                XCTFail()
                return
            }
            XCTAssertEqual(error?.hint, "Did you mean 'else'?")
        }
    }

    // MARK: Math functions

    func testInvokeMonadicFunction() {
        let program = "print cos pi"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [cos(Double.pi)])
    }

    func testInvokeMonadicFunctionWithNoArgs() {
        let program = "print cos"
        let range = program.endIndex ..< program.endIndex
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .missingArgument(for: "cos", type: "angle in radians"), at: range
            ))
        }
    }

    func testInvokeMonadicFunctionWithTwoArgs() throws {
        let program = "print cos 1 2"
        let range = try XCTUnwrap(program.range(of: "2"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .unexpectedArgument(for: "cos", max: 1), at: range
            ))
        }
    }

    func testInvokeDyadicFunction() {
        let program = "print pow 1 2"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [pow(1.0, 2.0)])
    }

    func testInvokeDyadicFunctionWithNoArgs() {
        let program = "print pow"
        let range = program.endIndex ..< program.endIndex
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .missingArgument(for: "pow", type: "number"), at: range
            ))
        }
    }

    func testInvokeDyadicFunctionWithOneArg() {
        let program = "print pow 1"
        let range = program.endIndex ..< program.endIndex
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .missingArgument(for: "pow", index: 1, type: "number"), at: range
            ))
        }
    }

    func testInvokeDyadicFunctionWithThreeArgs() throws {
        let program = "print pow 1 2 3"
        let range = try XCTUnwrap(program.range(of: "3"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .unexpectedArgument(for: "pow", max: 2), at: range
            ))
        }
    }

    func testInvokeFunctionInExpressionWithParens() {
        let program = "print 1 + (sqrt 9) 5"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [4, 5])
    }

    func testInvokeFunctionInExpressionWithoutParens() throws {
        let program = "print 1 + sqrt 9"
        let range = try XCTUnwrap(program.range(of: "sqrt"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .missingArgument(for: "sqrt", type: "number"),
                at: range.upperBound ..< range.upperBound
            ))
        }
    }

    func testInvokeFunctionInExpressionWithParensButWrongArgumentType() throws {
        let program = "print 1 + (sqrt \"a\")"
        let range = try XCTUnwrap(program.range(of: "\"a\""))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "sqrt",
                expected: "number",
                got: "string"
            ), at: range))
        }
    }

    func testInvokeFunctionInExpressionWithParensButMissingArgument() throws {
        let program = "print 1 + (pow 1)"
        let range = try XCTUnwrap(program.range(of: ")"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .missingArgument(for: "pow", index: 1, type: "number"),
                at: range.lowerBound ..< range.lowerBound
            ))
        }
    }

    func testInvokeFunctionInExpressionWithParensButMissingArgument2() throws {
        let program = "print 1 + pow(1)"
        let range = try XCTUnwrap(program.range(of: ")"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .missingArgument(for: "pow", index: 1, type: "number"),
                at: range.lowerBound ..< range.lowerBound
            ))
        }
    }

    func testInvokeFunctionInExpressionWithParensButExtraArgument() throws {
        let program = "print 1 + (pow 1 2 3)"
        let range = try XCTUnwrap(program.range(of: "3"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .unexpectedArgument(for: "pow", max: 2), at: range
            ))
        }
    }

    func testInvokeFunctionInExpressionWithParensButExtraArgument2() throws {
        let program = "print 1 + pow(1 2 3)"
        let range = try XCTUnwrap(program.range(of: "3"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .unexpectedArgument(for: "pow", max: 2), at: range
            ))
        }
    }

    func testMinFunction() {
        let program = "print min 1 2"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1])
    }

    func testMinWithThreeArgs() {
        let program = "print min 1 2 -1"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [-1])
    }

    func testMinWithOneArg() {
        let program = "print min 1"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1])
    }

    func testMinWithNoArgs() throws {
        let program = "print min"
        let range = try XCTUnwrap(program.range(of: "min"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(
                .missingArgument(for: "min", type: "number"),
                at: range.upperBound ..< range.upperBound
            ))
        }
    }

    func testMinWithEmptyTuple() {
        let program = """
        define foo ()
        print min foo
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0])
    }

    func testMaxFunction() {
        let program = "print max 1 2"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [2])
    }

    func testSignFunction() {
        let program = """
        print sign -10
        print sign 7.5
        print sign 0
        print sign -0
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [-1, 1, 0, 0])
    }

    func testFunctionAmbiguity() {
        let program = "print -cos(pi) + sin(pi)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [-cos(Double.pi) + sin(.pi)])
    }

    func testFunctionAmbiguity2() {
        let program = """
        define a 1
        define b 2
        print -a (pi) + b (pi)
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [-1, Double.pi + 2, Double.pi])
    }

    func testFunctionAmbiguity3() {
        let program = """
        define a 1
        print -a (pi)
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [-1, Double.pi])
    }

    func testFunctionAmbiguity4() {
        let program = """
        define a 0.999999
        define b 1000
        define trunc() {
            floor(a * b) / b
        }
        print floor(a * b) / b
        print (floor a * b) / b
        print trunc()
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.999, 0.999, 0.999])
    }

    func testFunctionAmbiguity5() {
        let program = """
        define foo {
            option length 120
            print length
        }
        foo {
            length 40
        }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [40])
    }

    // MARK: Numeric comparison

    func testGT() {
        let program = "print 5 > 1"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testGT2() {
        let program = "print 5 > 6"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [false])
    }

    func testGT3() {
        let program = "print 5 > 5"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [false])
    }

    func testGTE() {
        let program = "print 2 >= 1"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testGTE2() {
        let program = "print 2 >= 5"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [false])
    }

    func testGTE3() {
        let program = "print -2 >= -2"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testLT() {
        let program = "print 1 < 2"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testLT2() {
        let program = "print 5 < 4"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [false])
    }

    func testLT3() {
        let program = "print -2 < -2"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [false])
    }

    func testLTE() {
        let program = "print 1 <= 2"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testLTE2() {
        let program = "print 5 <= 4"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [false])
    }

    func testLTE3() {
        let program = "print -2 <= -2"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    // MARK: Equality

    func testNumbersEqual() {
        let program = "print 5 = 5"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testNumbersEqual2() {
        let program = "print 5 = 2"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [false])
    }

    func testNumbersUnequal() {
        let program = "print 5 <> 5"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [false])
    }

    func testNumbersUnequal2() {
        let program = "print 5 <> 4"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testStringsEqual() {
        let program = "print \"foo\" = \"foo\""
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testStringsEqual2() {
        let program = "print \"foo\" = \"bar\""
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [false])
    }

    func testStringsUnequal() {
        let program = "print \"foo\" <> \"foo\""
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [false])
    }

    func testStringsUnequal2() {
        let program = "print \"foo\" <> \"bar\""
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testTuplesEqual() {
        let program = "print 1 2 3 = 1 2 3"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1, 2, false, 2, 3])
    }

    func testTuplesEqual2() {
        let program = "print (1 2 3) = (1 2 3)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testFunctionResultsEqual() {
        let program = "print min(1 2) = 1"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testMismatchedTypesEqual() {
        let program = "print \"foo\" = 5"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [false])
    }

    func testMismatchedTypesUnequal() {
        let program = "print \"foo\" <> 5"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testGeometriesEqual() {
        let program = """
        define a cube
        define b cube
        print a = b
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true])
    }

    func testDebugGeometriesEqual() {
        let program = """
        define a cube
        define b debug cube
        print a = b
        print a <> b
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true, false])
    }

    func testFocusedGeometriesEqual() {
        let program = """
        define a cube
        define b focus cube
        print a = b
        print a <> b
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true, false])
    }

    // MARK: Math operators

    func testNegateNumericExpression() {
        let program = """
        print -(1 + 2)
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [-3.0])
    }

    func testNegateNumericStringExpression() {
        let program = """
        print -(\"1\" + \"2\")
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [-3.0])
    }

    func testNegateNumericString() {
        let program = """
        print -\"42\"
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [-42.0])
    }

    func testCoerceNumericString() {
        let program = """
        print +\"42\"
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [42.0])
    }

    func testCoerceNumericStringExpression() {
        let program = """
        print +(\"1\" + \"2\")
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3.0])
    }

    func testModuloOperator() {
        let program = """
        print 3 % 3
        print 5 % 2
        print 5 % 3
        print 7 % 2
        print -7 % 2
        print -5 % 3
        print -5 % -3
        print 3 % 1.5
        print -4.5 % 1.25
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0, 1, 2, 1, -1, -2, -2, 0, -0.75])
    }

    func testTrigFunctions() {
        let program = """
        print acos(0)
        print cos(pi)
        print cos(pi * 2)
        print sin(pi / 2)
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Double.pi / 2, -1.0, 1.0, 1.0])
    }

    func testTrigWithNumericLiteral() {
        let program = """
        print cos(0)
        // not clear we should allow this?
        print sin(3.14159)
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log.first, 1.0)
        XCTAssertEqual(try XCTUnwrap(delegate.log.last as? Double), 0, accuracy: 0.0001)
    }

    // MARK: Boolean algebra

    func testLogicalAnd() {
        let program = """
        print true and true
        print true and false
        print false and true
        print false and false
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true, false, false, false])
    }

    func testLogicalOr() {
        let program = """
        print true or true
        print true or false
        print false or true
        print false or false
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true, true, true, false])
    }

    func testChainedLogicOperators() {
        let program = """
        print 1 > 3 or 1 < 3 and 2 = 2
        print 1 = 1 and 2 = 2 or false
        print false and true and true
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true, true, false])
    }

    func testPrintOr() {
        let program = """
        define or 5
        print or
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? ParserError)
            guard case .unexpectedToken(_, expected: "operand") = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testPrintOrInParens() {
        let program = """
        define or 5
        print (or)
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5])
    }

    func testNotVsComparisonOperators() {
        let program = """
        print not 1 > 3
        print not 1 < 3
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true, false])
    }

    func testNotVsEquality() {
        let program = """
        print not true = false
        print not true <> false
        print not 5 = 6
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true, false, true])
    }

    func testNotVsBooleanOperators() {
        let program = """
        print not true or false
        print not true or true
        print not true and true
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [false, true, false])
    }

    func testNotVsParens() {
        let program = """
        print (not true) = false
        print not(true) = false
        print true = (not false)
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [true, true, true])
    }

    func testPrintNot() {
        let program = """
        define not 5
        print not
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5])
    }

    func testMisspelledAndOperator() {
        let program = "print true AND false"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.suggestions, ["and"])
            guard case .unknownSymbol("AND", _) = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testMisspelledOrOperator() {
        let program = "print true OR false"
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.suggestions, ["or"])
            guard case .unknownSymbol("OR", _) = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testLogicalOrShortCircuits() {
        let program = """
        define foo() {
            print "foo"
            true
        }
        print foo() or foo()
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["foo", true])
    }

    func testLogicalAndShortCircuits() {
        let program = """
        define foo() {
            print "foo"
            false
        }
        print foo() and foo()
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["foo", false])
    }

    // MARK: Vector algebra

    func testNumericTupleNegation() {
        let program = "print -(1 0 -2)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [-1.0, 0, 2.0])
    }

    func testNumericStringTupleNegation() {
        let program = "print -(\"1\" \"0\" \"-2\")"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [-1.0, 0, 2.0])
    }

    func testNumericStringTupleCoercion() {
        let program = "print +(\"1\" \"0\" \"-2\")"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0, 0, -2.0])
    }

    func testNumericTupleScalarMultiply() {
        let program = "print (1 0 -2) * 3"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3.0, 0, -6.0])
    }

    func testNumericTupleMultiply() {
        let program = "print (1 0 -2) * (2 3 4)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [2.0, 0, -8.0])
    }

    func testRotationConstructor() throws {
        let program = """
        print rotation 0.5 0 1 0
        """
        let delegate = TestDelegate()
        let expected = try XCTUnwrap(Rotation(axis: .unitY, angle: .halfturns(0.5)))
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [expected])
    }

    func testRotationConstructorWithObject() throws {
        let program = """
        print rotation {
            axis 0 1 0
            angle 0.5
        }
        """
        let delegate = TestDelegate()
        let expected = try XCTUnwrap(Rotation(axis: .unitY, angle: .halfturns(0.5)))
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [expected])
    }

    func testRotationMultiply() throws {
        let program = """
        print (rotation 0.5 1 0 0) * (rotation 0.5 0 1 0)
        """
        let delegate = TestDelegate()
        let expected = try? XCTUnwrap(Rotation(axis: .unitX, angle: .halfturns(0.5))) *
            XCTUnwrap(Rotation(axis: .unitY, angle: .halfturns(0.5)))
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [expected])
    }

    func testRotationScalarMultiply() throws {
        let program = """
        print (rotation 0.5 0 1 0) * 0.5
        """
        let delegate = TestDelegate()
        let r1 = try? XCTUnwrap(Rotation(axis: .unitY, angle: .halfturns(0.5)))
        let expected = r1.map { $0 * 0.5 }
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [expected])
    }

    func testRotationScalarDivide() throws {
        let program = """
        print (rotation 0.5 0 1 0) / 2
        """
        let delegate = TestDelegate()
        let r1 = try? XCTUnwrap(Rotation(axis: .unitY, angle: .halfturns(0.5)))
        let expected = r1.map { $0 * 0.5 }
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [expected])
    }

    func testNumericTupleMultiplyShorten() {
        let program = "print (1 0 -2) * (2 3)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [2.0, 0])
    }

    func testNumericTupleMultiplyNoWiden() {
        let program = "print (1 0) * (2 3 4)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [2.0, 0])
    }

    func testNumericTupleScalarDivide() {
        let program = "print (-1 3) / 2"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [-0.5, 1.5])
    }

    func testNumericStringTupleScalarMultiply() {
        let program = "print (\"1\" \"-2\") * \"3\""
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3.0, -6.0])
    }

    func testNonNumericStringTupleScalarMultiply() throws {
        let program = "print (\"foo\" \"bar\") * 3"
        let range = try XCTUnwrap(program.range(of: "(\"foo\" \"bar\")"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "*",
                index: 0,
                expected: "number, texture, or vector",
                got: "list of strings"
            ), at: range))
        }
    }

    func testTextureIntensityMultiply() throws {
        let program = """
        texture "Stars1.jpg" * 0.5
        print texture
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, try [Texture.file(
            name: "Stars1.jpg", url: testsDirectory.appendingPathComponent("Stars1.jpg"), intensity: 0.5
        )])
    }

    func testNumericTupleScalarAdd() {
        let program = "print (-1 3) + 2"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0, 5.0])
    }

    func testNumericTupleAdd() {
        let program = "print (-1 3) + (2 1)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0, 4.0])
    }

    func testNumericTupleSubtract() {
        let program = "print (-1 3) - (2 1)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [-3.0, 2.0])
    }

    func testPathPointsCanBeUsedAsCoordinates() throws {
        let program = try parse("""
        define track path {
            point 1 2 3
            point 4 6 8
        }
        define start track.points.first
        define end track.points.last
        define displacement(a b) { b - a }
        define delta { end - start }
        print displacement(start end)
        print delta.last
        print start + (1 0)
        print (1 0 0) + start
        print start.isCurved
        cube { position start }
        translate end
        cube
        """)
        let delegate = TestDelegate()
        let scene = try evaluate(program, delegate: delegate)
        XCTAssertEqual(delegate.log, [3.0, 4.0, 5.0, 5.0, 2.0, 2.0, 3.0, 2.0, 2.0, 3.0, false])
        XCTAssertEqual(scene.children.map(\.transform.translation), [Vector(1, 2, 3), Vector(4, 6, 8)])
    }

    func testPathPointAdditionRequiresCoordinateOperands() throws {
        let source = """
        define p point(1 2 3)
        """
        for expression in ["p - 1", "1 + p", "p + (1 2 3 4)"] {
            let program = try parse("\(source)\nprint \(expression)")
            XCTAssertThrowsError(try evaluate(program, delegate: nil)) { error in
                XCTAssertEqual((error as? RuntimeError)?.message, "Type mismatch")
            }
        }
    }

    func testNumericTupleAddNoShorten() {
        let program = "print (-1 3 2) + (2 1)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0, 4.0, 2.0])
    }

    func testNumericTupleAddNoWiden() {
        let program = "print (-1 3) + (2 1 2)"
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [1.0, 4.0])
    }

    func testMixedVectorTypeMultiplication() {
        let program = """
        define axis 0 1 0
        print axis * cube.bounds.size    
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.0, 1.0, 0.0])
    }

    // MARK: Recursion

    func testRecursiveLookupInBlockDefinition() {
        let program = """
        define foo {
            foo
        }
        foo
        """
        let range = program.range(of: "foo", range: program.range(of: "{\n    foo"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.range, range)
            guard case .custom("Too much recursion", nil)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testRecursiveLookupInFunctionDefinition() {
        let program = """
        define foo() {
            foo()
        }
        foo
        """
        let range = program.range(of: "foo()", range: program.range(of: "{\n    foo()"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.range, range)
            guard case .custom("Too much recursion", nil)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testRecursionWhenCallingBlock() {
        let program = """
        define foo {
            cube {
                position foo
            }
        }
        foo
        """
        let range = program.range(of: "foo", range: program.range(of: "position foo"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.range, range)
            guard case .custom("Too much recursion", nil)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testRecursionWhenCallingFunction() {
        let program = """
        define foo() {
            cube {
                position foo
            }
        }
        foo()
        """
        let range = program.range(of: "foo", range: program.range(of: "position foo"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.range, range)
            guard case .custom("Too much recursion", nil)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testRecursiveMemberLookup() {
        let program = """
        define foo {
            cube {
                position foo.x
            }
        }
        foo
        """
        let range = program.range(of: "foo", range: program.range(of: "position foo"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.range, range)
            guard case .custom("Too much recursion", nil)? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    // MARK: Custom functions

    func testCustomFunctionDoesntInheritChildrenOfParentScope() {
        let program = """
        sphere
        define foo(a b) { a + b }
        print foo(1 2)
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3])
    }

    func testCustomFunctionInheritsSymbolsFromParentScope() {
        let program = """
        define c 3
        define foo(a b) { a + b + c }
        print foo(1 2)
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [6])
    }

    func testCustomFunctionDoesntInheritSymbolsFromCallerScope() {
        let program = """
        define foo(a b) { a + b + c }
        define bar {
            define c 3
            print foo(1 2)
        }
        bar
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownSymbol("c", options: _) = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testCustomFunctionDoesntOverrideSymbolsFromParentScope() {
        let program = """
        define c 3
        define foo() {
            define c 4
        }
        foo()
        print c
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3])
    }

    func testCustomFunctionCanUseGlobalsymbols() {
        let program = """
        define foo(a b) { a + b + cos(pi) }
        print foo(1 2)
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [2])
    }

    func testCustomFunctionCanAffectMaterial() {
        let program = """
        define foo() { color 1 0 0 }
        foo()
        print color
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Color.red])
    }

    func testCustomFunctionCanAffectTransform() throws {
        let program = try parse("""
        define foo() { translate 1 }
        foo()
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssertEqual(context.state.childTransform.translation, .init(1, 0, 0))
    }

    func testValidUseOfPointInCustomFunction() {
        let program = """
        define foo(x y) { point x y }
        path {
            foo(1 0)
            foo(1 1)
            foo(0 1)
        }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testPointCanBeCreatedGlobally() {
        let program = """
        define foo(x y) { point x y }
        define bar point {
            position 0 1
            color red
            isCurved true
        }
        print foo(1 0).position
        print bar.position
        print bar.color
        print bar.isCurved
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [Vector(1, 0), Vector(0, 1), Color.red, true])
    }

    func testCallFunctionBeforeDeclaration() {
        let program = """
        foo 5
        define foo(x) { x }
        """
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Forward reference")
            XCTAssertEqual(error?.hint, "The symbol 'foo' was used before it was defined.")
            guard case .forwardReference("foo")? = error?.type else {
                XCTFail()
                return
            }
        }
    }

    func testReferenceFunctionBeforeDeclaration() {
        let program = """
        define bar(x) { foo(x) }
        define foo(x) { x }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testNestedFunctionReferenceBeforeDeclaration() {
        let program = """
        define foo() {
            define bar { baz }
            define baz { 5 }
            bar
        }
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testMaterialPropertiesAcceptFunctionAndConditionalResults() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define tint() { red }
        define amount() { 0.5 }
        color tint()
        opacity amount()
        glow if true { green } else { red }
        roughness amount()
        metallicity amount()
        print color opacity glow roughness metallicity
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, [Color.red, 0.5, Color.green, 0.5, 0.5])
    }

    func testScaleRotationAndTextureReturnedByFunctions() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define turn() { rotation 0.5 0 1 0 }
        define pattern() { import "Stars1.jpg" }
        print turn() / 2
        print pattern() * 0.5
        """), delegate: delegate)
        let turn = try XCTUnwrap(Rotation(axis: .unitY, angle: .halfturns(0.5)))
        let texture = try Texture.file(
            name: "Stars1.jpg", url: testsDirectory.appendingPathComponent("Stars1.jpg"), intensity: 0.5
        )
        XCTAssertEqual(delegate.log, [turn * 0.5, texture])
    }

    func testIndexAndRangeReturnedByFunctions() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define indices() { 0 to 1 }
        define index() { 1 }
        define values 10 20 30
        print values[index()]
        print values[indices()]
        print (index() in indices())
        print (indices() step 0.5)
        """), delegate: delegate)
        let range = try XCTUnwrap(RangeValue(from: 0, to: 1, step: 0.5))
        XCTAssertEqual(delegate.log, [20, 10, 20, true, range])
    }

    func testSwitchMatchesFunctionResults() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define index() { 1 }
        define location() { point 0 1 }
        switch index() {
            case 1 print "literal"
        }
        switch 1 {
            case index() print "function"
        }
        switch location() {
            case (point 0 1) print "point"
        }
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["literal", "function", "point"])
    }

    func testTupleReturnedByFunctionPreservesComponents() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define values() { (1 2 3) }
        print values() + (1 2)
        print (2 in values())
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, [2, 4, 3, true])
    }

    func testPointAndCurveApplyFunctionResultTransformOnce() throws {
        for command in ["point", "curve"] {
            let scene = try evaluate(parse("""
            define location() { point 1 2 }
            path {
                translate 3
                \(command) location()
                point 0 3
            }
            """), delegate: nil)
            let path = try XCTUnwrap(scene.children.first?.path())
            XCTAssertEqual(path.points.first?.position, Vector(4, 2), command)
        }
    }

    func testCustomFunctionDoesntDoubleApplyTransform() {
        let program = """
        define foo() {
            mesh {
                polygon{
                    point 1 0
                    point 0.5 1
                    point 0 0
                }
            }
        }
        translate 1
        foo
        """
        let context = EvaluationContext(source: program, delegate: nil)
        XCTAssertNoThrow(try parse(program).evaluate(in: context))
        let mesh = context.state.children.first?.value as? Geometry
        XCTAssertEqual(mesh?.transform.translation, .init(1, 0, 0))
    }

    // MARK: Text command

    func testNumberConvertedToText() {
        let program = """
        text 5
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testNumberConvertedToTextInsidePrintCommand() {
        let program = """
        print text 5
        print text "5"
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        #if canImport(CoreText)
        XCTAssert(delegate.log.first is Path)
        XCTAssertEqual(delegate.log.count, 2)
        XCTAssertEqual(delegate.log.first, delegate.log.last)
        #endif
    }

    func testNumberConvertedToTextInBlock() {
        let program = """
        print text { 5 2 }
        print text { "5 2" }
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        #if canImport(CoreText)
        XCTAssert(delegate.log.first is Path)
        guard delegate.log.count == 4 else {
            XCTFail()
            return
        }
        XCTAssertEqual(delegate.log[0], delegate.log[2])
        XCTAssertEqual(delegate.log[1], delegate.log[3])
        #endif
    }

    func testNumericLiteralFollowedByText() {
        let program = """
        text { 5 "foo" }
        """
        let context = EvaluationContext(source: program, delegate: nil)
        XCTAssertNoThrow(try parse(program).evaluate(in: context))
        #if canImport(CoreText)
        XCTAssertEqual(
            context.state.children.compactMap { $0.value as? Geometry }
                .flatMap { $0.paths(pretransformed: true) }.count,
            4
        )
        #endif
    }

    func testNumericVariableFollowedByText() {
        let program = """
        define apples 5
        text { apples "foo" }
        """
        let context = EvaluationContext(source: program, delegate: nil)
        XCTAssertNoThrow(try parse(program).evaluate(in: context))
        #if canImport(CoreText)
        XCTAssertEqual(
            context.state.children.compactMap { $0.value as? Geometry }
                .flatMap { $0.paths(pretransformed: true) }.count,
            4
        )
        #endif
    }

    func testUnbracedTextCoalesced() {
        let program = """
        define apples 1
        text apples "111"
        """
        let context = EvaluationContext(source: program, delegate: nil)
        XCTAssertNoThrow(try parse(program).evaluate(in: context))
        #if canImport(CoreText)
        let chars = context.state.children.compactMap { $0.value as? Geometry }
        let paths = chars.flatMap { $0.paths(pretransformed: true) }
        XCTAssertEqual(paths.count, 4)
        XCTAssertEqual(paths.first?.bounds.min.y, paths.last?.bounds.min.y)
        #endif
    }

    func testFontOutsideText() {
        let program = """
        text "a"
        font "Courier"
        text "a"
        """
        let context = EvaluationContext(source: program, delegate: nil)
        XCTAssertNoThrow(try parse(program).evaluate(in: context))
        #if canImport(CoreText)
        let chars = context.state.children.compactMap { $0.value as? Geometry }
        XCTAssertEqual(chars.count, 2)
        XCTAssertNotEqual(chars.first?.overestimatedBounds.size, chars.last?.overestimatedBounds.size)
        #endif
    }

    func testFontOutsideTextFunction() {
        let program = """
        define aText {
            text "a"
        }
        aText
        font "Courier"
        aText
        """
        let context = EvaluationContext(source: program, delegate: nil)
        XCTAssertNoThrow(try parse(program).evaluate(in: context))
        #if canImport(CoreText)
        let chars = context.state.children.compactMap { $0.value as? Geometry }
        XCTAssertEqual(chars.count, 2)
        XCTAssertNotEqual(chars.first?.overestimatedBounds.size, chars.last?.overestimatedBounds.size)
        #endif
    }

    func testFontOutsideTextBlock() {
        let program = """
        text { "a" }
        font "Courier"
        text { "a" }
        """
        let context = EvaluationContext(source: program, delegate: nil)
        XCTAssertNoThrow(try parse(program).evaluate(in: context))
        #if canImport(CoreText)
        let chars = context.state.children.compactMap { $0.value as? Geometry }
        XCTAssertEqual(chars.count, 2)
        XCTAssertNotEqual(chars.first?.overestimatedBounds.size, chars.last?.overestimatedBounds.size)
        #endif
    }

    func testFontOutsideTextBlockFunction() {
        let program = """
        define aText {
            text { "a" }
        }
        aText
        font "Courier"
        aText
        """
        let context = EvaluationContext(source: program, delegate: nil)
        XCTAssertNoThrow(try parse(program).evaluate(in: context))
        #if canImport(CoreText)
        let chars = context.state.children.compactMap { $0.value as? Geometry }
        XCTAssertEqual(chars.count, 2)
        XCTAssertNotEqual(chars.first?.overestimatedBounds.size, chars.last?.overestimatedBounds.size)
        #endif
    }

    func testFontInsideTextBlock() {
        let program = """
        text {
            "a"
            font "Courier"
            "a"
        }
        """
        let context = EvaluationContext(source: program, delegate: nil)
        XCTAssertNoThrow(try parse(program).evaluate(in: context))
        #if canImport(CoreText)
        let chars = context.state.children.compactMap { $0.value as? Geometry }
        let paths = chars.flatMap { $0.paths(pretransformed: true) }
        XCTAssertEqual(paths.count, 2)
        XCTAssertNotEqual(paths.first?.bounds.size, paths.last?.bounds.size)
        #endif
    }

    // MARK: SVGPath command

    func testSVGPath() throws {
        let program = try parse("fill svgpath \"M150 0 L75 200 225 200 Z\"")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        guard case let .fill(paths) = geometry.type else {
            XCTFail()
            return
        }
        XCTAssertEqual(paths.first?.points.count, 4)
    }

    // MARK: Lights

    func testDefaultLight() throws {
        let program = try parse("light")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let light = try XCTUnwrap(geometry.light)
        XCTAssertEqual(light.color, .white)
        XCTAssertFalse(light.hasPosition)
        XCTAssertFalse(light.hasOrientation)
    }

    func testAmbientLight() throws {
        let program = try parse("light { color yellow }")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let light = try XCTUnwrap(geometry.light)
        XCTAssertEqual(light.color, .yellow)
        XCTAssertFalse(light.hasPosition)
        XCTAssertFalse(light.hasOrientation)
    }

    func testDirectionalLight() throws {
        let program = try parse("""
        light {
            color yellow
            orientation 0.5
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        guard case let .light(light) = geometry.type else {
            XCTFail()
            return
        }
        XCTAssertEqual(light.color, .yellow)
        XCTAssertFalse(light.hasPosition)
        XCTAssert(light.hasOrientation)
        XCTAssertEqual(geometry.transform, .init(rotation: .roll(.halfPi)))
    }

    func testPointLight() throws {
        let program = try parse("""
        light {
            color yellow
            position 1
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let light = try XCTUnwrap(geometry.light)
        XCTAssertEqual(light.color, .yellow)
        XCTAssert(light.hasPosition)
        XCTAssertFalse(light.hasOrientation)
        XCTAssertEqual(geometry.transform, .init(translation: .init(1, 0, 0)))
    }

    func testSpotlight() throws {
        let program = try parse("""
        light {
            color yellow
            position 1
            orientation 0.5
        }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let light = try XCTUnwrap(geometry.light)
        XCTAssertEqual(light.color, .yellow)
        XCTAssert(light.hasPosition)
        XCTAssert(light.hasOrientation)
        XCTAssertEqual(geometry.transform, .init(
            rotation: .roll(.halfPi),
            translation: .init(1, 0, 0)
        ))
    }

    func testLightWithColour() throws {
        let program = try parse("light { colour yellow }")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        let light = try XCTUnwrap(geometry.light)
        XCTAssertEqual(light.color, .yellow)
    }

    // MARK: Debug command

    func testDebugCube() throws {
        let program = try parse("debug cube")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssert((context.state.children.first?.value as? Geometry)?.debug == true)
    }

    func testDebugText() throws {
        let program = try parse("debug extrude text \"M\"")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        XCTAssert((context.state.children.first?.value as? Geometry)?.debug == true)
    }

    func testDebugColorCommand() throws {
        let program = "debug color #f00"
        let range = try XCTUnwrap(program.range(of: "color"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error?.hint, "The argument for 'debug' should be a mesh or block, not a color.")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "debug",
                expected: "mesh or block",
                got: "color"
            ), at: range))
        }
    }

    func testColorDebugColor() throws {
        let program = """
        define r #f00
        color debug r
        """
        let range = try XCTUnwrap(program.range(of: "r", range: program.range(of: "debug r")))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error?.hint, "The argument for 'debug' should be a mesh or block, not a color.")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "debug",
                expected: "mesh or block",
                got: "color"
            ), at: range))
        }
    }

    func testDebugMixedTuple() throws {
        let program = """
        debug fill square 1
        """
        let range = try XCTUnwrap(program.range(of: "1"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error?.hint, "The second argument for 'fill' should be a path, not a number.")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "fill",
                index: 1,
                expected: "path",
                got: "number"
            ), at: range))
        }
    }

    func testDebugBlockDoesNotGroupChildren() throws {
        let scene = try evaluate(parse("""
        difference {
            debug {
                cylinder {
                    size 1 0.2
                }
                cylinder {
                    position 0.4
                    size 1 0.2
                }
            }
        }
        """), delegate: nil)
        let geometry = try XCTUnwrap(scene.children.first)

        XCTAssertEqual(geometry.children.count, 2)
        XCTAssertTrue(geometry.children.allSatisfy(\.debug))
    }

    // MARK: Focus command

    func testFocusCube() throws {
        let program = try parse("focus cube")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertTrue(geometry.isFocused)
        XCTAssertFalse(geometry.debug)
    }

    func testDebugFocusCube() throws {
        let program = try parse("debug focus cube")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertTrue(geometry.isFocused)
        XCTAssertTrue(geometry.debug)
    }

    func testFocusMultipleGeometry() throws {
        let scene = try evaluate(parse("""
        focus cube
        focus sphere
        cube
        """), delegate: nil)
        XCTAssertEqual(scene.children.count, 3)
        XCTAssertTrue(scene.children[0].isFocused)
        XCTAssertTrue(scene.children[1].isFocused)
        XCTAssertFalse(scene.children[2].isFocused)
    }

    func testFocusBlockFocusesChildren() throws {
        let scene = try evaluate(parse("""
        focus {
            cube
            sphere
        }
        """), delegate: nil)
        XCTAssertEqual(scene.children.count, 2)
        XCTAssertTrue(scene.children.allSatisfy(\.isFocused))
    }

    func testFocusBlockDoesNotGroupChildren() throws {
        let scene = try evaluate(parse("""
        difference {
            focus {
                cylinder {
                    size 1 0.2
                }
                cylinder {
                    position 0.4
                    size 1 0.2
                }
            }
        }
        """), delegate: nil)
        let geometry = try XCTUnwrap(scene.children.first)

        XCTAssertEqual(geometry.children.count, 2)
        XCTAssertTrue(geometry.children.allSatisfy(\.isFocused))
    }

    func testFocusColorCommand() throws {
        let program = "focus color #f00"
        let range = try XCTUnwrap(program.range(of: "color"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error?.hint, "The argument for 'focus' should be a mesh or block, not a color.")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "focus",
                expected: "mesh or block",
                got: "color"
            ), at: range))
        }
    }

    // MARK: Hide command

    func testHideCube() throws {
        let program = try parse("hide cube")
        let context = EvaluationContext(source: program.source, delegate: nil)
        XCTAssertNoThrow(try program.evaluate(in: context))
        let geometry = try XCTUnwrap(context.state.children.first?.value as? Geometry)
        XCTAssertTrue(geometry.isHidden)
        XCTAssertFalse(geometry.isFocused)
        XCTAssertFalse(geometry.debug)
    }

    func testHideBlockHidesChildren() throws {
        let scene = try evaluate(parse("""
        hide {
            cube
            sphere
        }
        """), delegate: nil)
        XCTAssertEqual(scene.children.count, 2)
        XCTAssertTrue(scene.children.allSatisfy(\.isHidden))
    }

    func testHideColorCommand() throws {
        let program = "hide color #f00"
        let range = try XCTUnwrap(program.range(of: "color"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error?.hint, "The argument for 'hide' should be a mesh or block, not a color.")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "hide",
                expected: "mesh or block",
                got: "color"
            ), at: range))
        }
    }

    // MARK: Tuples

    func testTupleDeclarationNotFlattened() throws {
        let program = """
        define vertices {
            (
                (0 sqrt(3)/3 0)
                (-1/2 -sqrt(3)/6 0)
                (+1/2 -sqrt(3)/6 0)
            )
        }
        print vertices.count
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3])
    }

    func testTupleDeclarationNotFlattened2() throws {
        let program = """
        define vertices {
            (0 sqrt(3)/3 0)
            (-1/2 -sqrt(3)/6 0)
            (+1/2 -sqrt(3)/6 0)
        }
        print vertices.count
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3])
    }

    func testTupleDeclarationNotFlattened3() throws {
        let program = """
        define vertices {
            0 sqrt(3)/3 0
            -1/2 -sqrt(3)/6 0
            +1/2 -sqrt(3)/6 0
        }
        print vertices.count
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [3])
    }

    func testMultilineFillCommandsInTuple() throws {
        let program = """
        (
            fill path {
                point -1 -1
                point -1 1
                point 1 1
                point 1 -1
                point -1 -1
            }
            fill square
        )
        """
        let parsed = try parse(program)
        guard case let .expression(expression) = parsed.statements.first?.type,
              case let .tuple(expressions) = expression
        else {
            return XCTFail("Expected tuple expression")
        }
        XCTAssertEqual(expressions.count, 2)
        let scene = try evaluate(parsed, delegate: nil)
        XCTAssertEqual(scene.children.count, 2)
    }

    func testMultilineFillCommandsWithoutBlocksInTuple() throws {
        let program = """
        (
            fill circle
            fill square
        )
        """
        let parsed = try parse(program)
        guard case let .expression(expression) = parsed.statements.first?.type,
              case let .tuple(expressions) = expression
        else {
            return XCTFail("Expected tuple expression")
        }
        XCTAssertEqual(expressions.count, 2)
        let scene = try evaluate(parsed, delegate: nil)
        XCTAssertEqual(scene.children.count, 2)
    }

    // MARK: Empty arguments

    func testPrintNothing() {
        let program = "print"
        let range = program.endIndex ..< program.endIndex
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Missing argument")
            XCTAssertEqual(error?.hint, "The 'print' command expects an argument.")
            XCTAssertEqual(error, RuntimeError(
                .missingArgument(for: "print", type: "any"),
                at: range
            ))
        }
    }

    func testPrintEmptyTuple() {
        let program = "print ()"
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testPrintEmptyStringBetweenNonEmptyStrings() {
        let program = """
        print "foo"
        print ""
        print "bar"
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, ["foo", "", "bar"])
    }

    func testCallVoidCommandWithoutArgs() throws {
        let program = """
        define foo {
            rnd
        }
        print foo
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testCallVoidCommandWithEmptyParens() throws {
        let program = """
        define foo {
            rnd()
        }
        print foo
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testCallVoidCommandWithEmptyBlock() throws {
        let program = """
        define foo {
            rnd {}
        }
        print foo
        """
        let range = try XCTUnwrap(program.range(of: "{}"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unexpected argument")
            XCTAssertEqual(error?.hint, "The 'rnd' function does not expect any arguments.")
            XCTAssertEqual(error, RuntimeError(
                .unexpectedArgument(for: "rnd", max: 0),
                at: range
            ))
        }
    }

    func testCallVoidFunctionWithoutArgs() throws {
        let program = """
        define foo rnd
        print foo
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testCallVoidFunctionWithEmptyParens() throws {
        let program = """
        define foo rnd()
        print foo
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testCallVoidFunctionWithEmptyParensInTuple() throws {
        let program = """
        seed 1
        print rnd() rnd()
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [0.23645552527159452, 0.3692706737201661])
    }

    func testCallVoidFunctionWithEmptyBlock() throws {
        let program = """
        define foo rnd {}
        print foo
        """
        let range = try XCTUnwrap(program.range(of: "{}"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unexpected argument")
            XCTAssertEqual(error?.hint, "The 'rnd' function does not expect any arguments.")
            XCTAssertEqual(error, RuntimeError(
                .unexpectedArgument(for: "rnd", max: 0),
                at: range
            ))
        }
    }

    func testCallCustomFunctionWithoutArguments() {
        let program = """
        define foo() { 2 + 3 }
        print foo
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5])
    }

    func testCallCustomFunctionWithEmptyArguments() {
        let program = """
        define foo() { 2 + 3 }
        print foo()
        """
        let delegate = TestDelegate()
        XCTAssertNoThrow(try evaluate(parse(program), delegate: delegate))
        XCTAssertEqual(delegate.log, [5])
    }

    func testCallNumberReturningFunctionInValidContext() throws {
        let program = try parse("""
        detail if true { 32 } else { 64 }
        sphere
        """)

        let scene = try evaluate(program, delegate: nil, cache: nil)
        XCTAssertEqual(scene.children.map(\.type), [.sphere(segments: 32)])
    }

    func testCallNumberReturningFunctionAtRootIsUnusedValue() throws {
        let program = """
        define foo() { 2 + 3 }
        foo()
        """
        let range = try XCTUnwrap(program.range(of: "foo()", options: .backwards))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            XCTAssertEqual(error as? RuntimeError, RuntimeError(
                .unusedValue(type: "number"),
                at: range
            ))
        }
    }

    func testCallCustomFunctionWithEmptyBlock() throws {
        let program = """
        define foo() { 2 + 3 }
        print foo {}
        """
        let range = try XCTUnwrap(program.range(of: "{}"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Unexpected argument")
            XCTAssertEqual(error?.hint, "The 'foo' symbol does not expect any arguments.")
            XCTAssertEqual(error, RuntimeError(
                .unexpectedArgument(for: "foo", max: 0),
                at: range
            ))
        }
    }

    func testCallNonVoidCustomFunctionWithEmptyBlock() throws {
        let program = """
        define foo(bar) { bar + 3 }
        print foo {}
        """
        let range = try XCTUnwrap(program.range(of: "{}"))
        XCTAssertThrowsError(try evaluate(parse(program), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error?.hint, "The argument for 'foo' should be a number or vector, not a block.")
            XCTAssertEqual(error, RuntimeError(.typeMismatch(
                for: "foo",
                expected: "number or vector",
                got: "block"
            ), at: range))
        }
    }

    func testCallPropertyWithEmptyBlock() {
        let program = """
        define foo cube
        print foo {}
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testCallBlockWithoutArgs() throws {
        let program = """
        define foo {
            sphere
        }
        print foo
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testCallBlockWithEmptyParens() throws {
        let program = """
        define foo {
            sphere
        }
        print foo()
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testCallStdlibBlockWithEmptyParens() throws {
        let program = "cube()"
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testCallBlockWithEmptyBlock() throws {
        let program = """
        define foo {
            sphere
        }
        print foo {}
        """
        XCTAssertNoThrow(try evaluate(parse(program), delegate: nil))
    }

    func testCustomFunctionRecursionUsesVirtualStack() throws {
        let program = """
        define sum(n) {
            if n > 0 {
                sum(n - 1) + 1
            } else {
                0
            }
        }
        print sum(100)
        """
        let delegate = TestDelegate()
        _ = try evaluate(parse(program), delegate: delegate)
        XCTAssertEqual(delegate.log, [100])
    }

    func testCustomBlockRecursionUsesVirtualStack() throws {
        let program = """
        define sum {
            if children.first > 0 {
                sum(children.first - 1) + 1
            } else {
                0
            }
        }
        print sum(100)
        """
        let delegate = TestDelegate()
        _ = try evaluate(parse(program), delegate: delegate)
        XCTAssertEqual(delegate.log, [100])
    }

    func testCustomFunctionAndBlockShareVirtualStack() throws {
        let program = """
        define sum(n) {
            if n > 0 {
                (step (n - 1)) + 1
            } else {
                0
            }
        }
        define step {
            sum(children.first)
        }
        print sum(100)
        """
        let delegate = TestDelegate()
        _ = try evaluate(parse(program), delegate: delegate)
        XCTAssertEqual(delegate.log, [100])
    }

    func testImportedRecursiveBlockErrorUsesItsOwnSource() throws {
        try withTemporaryImportFile("""
        define recalculate {
            option amount 0
            if amount <= 0 {
                define p point(4 5 6)
                print p - 1
            } else {
                recalculate { amount amount - 1 }
            }
        }
        """) { directory in
            let source = """
            import "Imported.shape"
            define screwHoleExtraPadding 3
            recalculate { amount 1 }
            """
            let documentURL = directory.appendingPathComponent("Main.shape")
            let importedURL = directory.appendingPathComponent("Imported.shape")
            let program = try parse(source, at: documentURL)
            XCTAssertThrowsError(try evaluate(program, delegate: TestDelegate(directory: directory))) { error in
                let error = ProgramError(error)
                XCTAssertEqual(error.shapeFileURL(relativeTo: documentURL), importedURL)
                XCTAssertEqual(
                    error.messageAndLocation(with: source),
                    "Error in imported file 'Imported.shape': Type mismatch on line 5."
                )
                XCTAssertEqual(error.errorLineAndRange(with: source)?.line, "print p - 1")
            }
        }
    }

    func testCallEvaluateUsesCurrentFrameActiveCallStack() throws {
        let source = "probe"
        let range = source.startIndex ..< source.endIndex
        let context = EvaluationContext(source: source, delegate: nil)
        let recorder = ActiveCallRecorder()
        context.define("probe", as: .function(.void, .void) { _, context in
            recorder.calls.append(context.callState.active)
            return .void
        })
        let block = Block(statements: [
            Statement(
                type: .command(Identifier(name: "probe", range: range), nil),
                range: range
            ),
        ], range: range)
        let function = UserFunction(names: [], block: block, declarationContext: context)
        let call = Call.function(function, .void)

        context.callState.active = [call]
        _ = try call.evaluate(in: context)

        XCTAssertEqual(recorder.calls, [[call]])
    }

    func testNestedNonRecursiveCustomBlocksDoNotUseVirtualStack() throws {
        let program = """
        define leaf {
            children.first + 1
        }
        define row {
            for i in 1 to 50 {
                leaf i
            }
        }
        define column {
            for i in 1 to 50 {
                row
            }
        }
        print column.count
        """
        let delegate = TestDelegate()
        _ = try evaluate(parse(program), delegate: delegate)
        XCTAssertEqual(delegate.log, [50])
    }

    private func withTemporaryImportFile(
        _ contents: String,
        _ body: (URL) throws -> Void
    ) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }
        try contents.write(
            to: directory.appendingPathComponent("Imported.shape"),
            atomically: true,
            encoding: .utf8
        )
        try body(directory)
    }
}
