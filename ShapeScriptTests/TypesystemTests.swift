//
//  TypesystemTests.swift
//  ShapeScriptTests
//
//  Created by Nick Lockwood on 19/05/2022.
//  Copyright © 2022 Nick Lockwood. All rights reserved.
//

@testable import ShapeScript
import Euclid
import XCTest

private func expressionType(_ source: String) throws -> ValueType {
    let program = try parse(source)
    let context = EvaluationContext(source: "", delegate: nil)
    do {
        try program.evaluate(in: context)
    } catch let error as RuntimeError {
        switch error.type {
        case .fileNotFound, .unusedValue:
            break
        default:
            throw error
        }
    }
    return try program.statements.last?.staticType(in: context) ?? .void
}

private func symbol(for name: String? = nil, in definition: String) throws -> Symbol? {
    let program = try parse(definition)
    let context = EvaluationContext(source: "", delegate: nil)
    try program.evaluate(in: context)
    if let name {
        return context.symbol(for: name)?.getter
    }
    guard case let .define(identifier, _) = program.statements.last?.type else {
        return nil
    }
    return context.symbol(for: identifier.name)?.getter
}

private func functionType(
    for name: String? = nil,
    in definition: String,
    file: StaticString = #file,
    line: UInt = #line
) throws -> FunctionType {
    guard case let .function(functionType, _) = try symbol(for: name, in: definition) else {
        XCTFail("Function definition not found", file: file, line: line)
        return (.any, .any)
    }
    return functionType
}

private func blockType(
    for name: String? = nil,
    in definition: String,
    file: StaticString = #file,
    line: UInt = #line
) throws -> BlockType {
    guard case let .block(blockType, _) = try symbol(for: name, in: definition) else {
        XCTFail("Block definition not found", file: file, line: line)
        return .init([:], [:], .any, .any)
    }
    return blockType
}

private func evaluate(
    _ source: String,
    as type: ValueType = .any,
    file: StaticString = #file,
    line: UInt = #line
) throws -> Value {
    var lines = source.split(separator: "\n")
    lines[lines.count - 1] = "define foo_ \(lines[lines.count - 1])"
    let source = lines.joined(separator: "\n")
    let program = try parse(source)
    guard case let .define(_, definition) = program.statements.last?.type,
          case let .expression(expression) = definition.type
    else {
        XCTFail("Expression not found", file: file, line: line)
        return .void
    }
    let delegate = TestDelegate()
    let context = EvaluationContext(source: source, delegate: delegate)
    try program.evaluate(in: context)
    return try expression.evaluate(as: type, for: "", in: context)
}

final class TypesystemTests: XCTestCase {
    func testImportTypesFromURLs() {
        let cases: [(String, ImportType)] = [
            ("source.SHAPE", .shape), ("data.TXT", .text), ("data.json", .json),
            ("image.png", .image), ("image.JPG", .image), ("font.OTF", .font),
            ("font.ttf", .font), ("model.CSG", .csg), ("model.obj", .wavefront),
            ("model.stl", .stereolithography), ("model.STLA", .stereolithography),
            ("model.off", .object), ("model.COFF", .object), ("model.dae", .model), ("model.custom", .model),
            ("folder.with.dot/file", .unknown),
        ]
        for (path, expected) in cases {
            XCTAssertEqual(ImportType(URL(fileURLWithPath: path)), expected, path)
        }
    }

    func testImportedFileStaticTypes() throws {
        for file in ["image.png", "image.JPG", "image.heic"] {
            XCTAssertEqual(try expressionType("import \"\(file)\""), .texture, file)
        }
        for file in ["font.ttf", "font.OTF", "font.ttc"] {
            XCTAssertEqual(try expressionType("import \"\(file)\""), .font, file)
        }
        for file in ["model.csg", "model.stl", "model.obj", "model.off"] {
            XCTAssertEqual(try expressionType("import \"\(file)\""), .mesh, file)
        }
        XCTAssertEqual(try expressionType("import \"file.TXT\""), .string)
        for file in ["file.shape", "file.json", "folder.with.dot/file"] {
            XCTAssertEqual(try expressionType("import \"\(file)\""), .any, file)
        }
        XCTAssertEqual(try expressionType("define path \"font.ttf\"\nimport path"), .any)
    }

    // MARK: Value helpers

    func testOptionalValueBridge() {
        XCTAssertEqual(Value.optional(nil), .void)
        XCTAssertNil(Value.void.optionalValue)
        XCTAssertNil(Value.pretransformed(.void).optionalValue)
        XCTAssertEqual(Value.optional(.number(0)).optionalValue, .number(0))
        XCTAssertEqual(Value.list([]).optionalValue, .list([]))
    }

    func testScriptLookupPreservesExplicitNoneInObjectMembers() throws {
        let program = try parse("""
        define unset none
        define settings object { width none }
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        try program.evaluate(in: context)
        XCTAssertNil(context.value(for: "unset")?.optionalValue)
        XCTAssertEqual(context.value(for: "unset"), .void)
        XCTAssertEqual(
            context.value(for: "settings")?.unwrapped(recursive: true),
            .object(["width": .void])
        )
    }

    func testPretransformedOnlyMarksGeometryInCollections() {
        let point = Value.point(.point(1, 2))
        let value = Value.tuple([1, .list([point, .color(.red)])])
        let result = value.pretransformed()
        XCTAssertEqual(result, .tuple([1, .list([.pretransformed(point), .color(.red)])]))
        XCTAssertEqual(result.pretransformed(), result)
        XCTAssertEqual(result.unpretransformed(), value)
    }

    func testOptionalValueTypeIsSubtypeOfWrappedType() {
        XCTAssertTrue(ValueType.optional(.rotation).isSubtype(of: .rotation))
        XCTAssertFalse(ValueType.void.isSubtype(of: .rotation))
        XCTAssertTrue(ValueType.rotation.isSubtype(of: .rotation))
        XCTAssertFalse(ValueType.optional(.number).isSubtype(of: .rotation))
    }

    func testFiniteConstraintAppliesToIndividualTupleArguments() throws {
        let type = ValueType.tuple([.finite(.number), .number])
        XCTAssertEqual(try evaluate("1 (1 / 0)", as: type), .tuple([1, .number(.infinity)]))
        XCTAssertThrowsError(try evaluate("(1 / 0) 1", as: type)) { error in
            XCTAssertEqual((error as? RuntimeError)?.type, .nonFiniteValue)
        }
        XCTAssertTrue(type.isSubtype(of: .tuple([.number, .number])))
        XCTAssertFalse(ValueType.tuple([.number, .number]).isSubtype(of: type))
    }

    func testConstraintsCanBeComposedAfterCoercion() throws {
        let type = ValueType.constrained(.finite(.number), .nonNegative())
        XCTAssertEqual(try evaluate("\"2\"", as: type), .number(2))
        XCTAssertThrowsError(try evaluate("-2", as: type)) { error in
            XCTAssertEqual((error as? RuntimeError)?.message, "Value must be non-negative")
        }
        XCTAssertThrowsError(try evaluate("1 / 0", as: type)) { error in
            XCTAssertEqual((error as? RuntimeError)?.type, .nonFiniteValue)
        }
        let unrestrictedMagnitude = ValueType.constrained(.number, .nonNegative())
        XCTAssertEqual(try evaluate("1 / 0", as: unrestrictedMagnitude), .number(.infinity))
    }

    func testMatchingUnionAlternativeValidatesBeforeCoercion() throws {
        let type = ValueType.union([.finite(.number), .string])
        XCTAssertEqual(try evaluate("1", as: type), .number(1))
        XCTAssertEqual(try evaluate("\"value\"", as: type), .string("value"))
        XCTAssertThrowsError(try evaluate("1 / 0", as: type)) { error in
            XCTAssertEqual((error as? RuntimeError)?.type, .nonFiniteValue)
        }
    }

    func testIntrinsicFinitenessAlsoAppliesToUnionCasts() throws {
        let color = Value.color(.init(white: .infinity, alpha: 1))
        let texture = Value.texture(.checkerboard.withIntensity(.infinity))
        let cases: [(Value, ValueType)] = [
            (color, .color),
            (color, .colorOrTexture),
            (texture, .texture),
            (texture, .colorOrTexture),
            (texture, .numberOrTexture),
            (.number(.infinity), .numberOrTexture),
        ]
        for (value, type) in cases {
            XCTAssertThrowsError(try value.as(type, in: nil)) { error in
                XCTAssertEqual(error as? RuntimeErrorType, .nonFiniteValue)
            }
        }
    }

    func testConstrainedListCoercesAndValidatesColorComponents() throws {
        let type = ValueType.list(.constrained(.number, .nonZero()))
        XCTAssertEqual(try evaluate("white", as: type), .list([1, 1, 1, 1]))
        XCTAssertThrowsError(try evaluate("red", as: type)) { error in
            XCTAssertEqual((error as? RuntimeError)?.message, "Value must be nonzero")
        }
    }

    // MARK: Static type

    func testNumericLiteralType() throws {
        XCTAssertEqual(try expressionType("5"), .number)
    }

    func testArithmeticExpressionType() {
        XCTAssertEqual(try expressionType("1 + 2"), .number)
    }

    func testArithmeticExpressionType2() {
        XCTAssertEqual(try expressionType("(1 + 2) * 3"), .number)
    }

    func testArithmeticExpressionType3() {
        XCTAssertEqual(try expressionType("\"1\" + 2"), .number)
    }

    func testVectorExpressionType() {
        XCTAssertEqual(try expressionType("(1 2) * 3"), .list(.number))
    }

    func testVectorExpressionType2() {
        XCTAssertEqual(try expressionType("2 + (3 4)"), .list(.number))
    }

    func testVectorExpressionType3() {
        XCTAssertEqual(try expressionType("(\"1\" \"2\") * 3"), .list(.number))
    }

    func testRotationMultiplyExpressionType() {
        XCTAssertEqual(try expressionType("(rotation 0.5 1 0 0) * (rotation 0.5 0 1 0)"), .rotation)
    }

    func testRotationScalarMultiplyExpressionType() {
        XCTAssertEqual(try expressionType("(rotation 0.5 0 1 0) * 0.5"), .rotation)
    }

    func testRotationScalarDivideExpressionType() {
        XCTAssertEqual(try expressionType("(rotation 0.5 0 1 0) / 2"), .rotation)
    }

    func testRotationConstructorExpressionType() {
        XCTAssertEqual(try expressionType("rotation 0.5 0 1 0"), .rotation)
    }

    func testTextureMultiplyExpressionType() {
        XCTAssertEqual(try expressionType("texture * 0.5"), .texture)
    }

    func testColorMultiplyExpressionType() {
        XCTAssertEqual(try expressionType("red * 0.5"), .list(.number))
    }

    func testColorOrTextureMultiplyExpressionType() {
        XCTAssertEqual(
            try expressionType("background * 0.5"),
            ValueType.union([.list(.number), .texture]).simplified()
        )
    }

    func testNumberOrTextureMultiplyExpressionType() {
        XCTAssertEqual(
            try expressionType("opacity * 0.5"),
            ValueType.union([.number, .texture]).simplified()
        )
    }

    func testOptionalColorMemberExpressionType() throws {
        let type = try expressionType("""
        (path {
            color red
            point 0 0
            point 1 0
        }).points.first.color.red
        """)
        XCTAssertEqual(type, .number)
    }

    func testBooleanLiteral() {
        XCTAssertEqual(try expressionType("true"), .boolean)
    }

    func testBooleanExpression() {
        XCTAssertEqual(try expressionType("1 < 2"), .boolean)
    }

    func testStringLiteralType() {
        XCTAssertEqual(try expressionType("\"foo\""), .string)
    }

    func testNumericTupleExpressionType() throws {
        // Note: interpreted as list instead of tuple to improve option inference
        XCTAssertEqual(try expressionType("1 5"), .list(.number))
    }

    func testNumericTupleExpressionType2() throws {
        // TODO: seems like we can do something better here?
        XCTAssertEqual(try expressionType("(pi 5)"), .list(.any))
    }

    func testNumericTupleExpressionType3() throws {
        XCTAssertEqual(try expressionType("(1 5)"), .list(.number))
    }

    func testMixedTupleExpressionType() throws {
        // TODO: should this be a tuple or color list instead?
        XCTAssertEqual(try expressionType("1 red"), .list(.any))
    }

    func testBlockExpressionType() {
        XCTAssertEqual(try expressionType("cube"), .mesh)
    }

    func testBlockExpressionType2() {
        XCTAssertEqual(try expressionType("cube { size 1 }"), .mesh)
    }

    func testBlockExpressionType3() {
        XCTAssertEqual(try expressionType("square"), .path)
    }

    func testFunctionExpressionType() {
        XCTAssertEqual(try expressionType("rnd"), .number)
    }

    func testFunctionExpressionType2() {
        XCTAssertEqual(try expressionType("(cos pi)"), .number)
    }

    func testFunctionExpressionType3() {
        XCTAssertEqual(try expressionType("cos(pi)"), .number)
    }

    func testCustomBlockReturnType() {
        XCTAssertEqual(try expressionType("""
        define foo { 5 }
        foo
        """), .number)
    }

    func testCustomBlockExpressionReturnType() {
        XCTAssertEqual(try expressionType("""
        define foo { 5 + 1 }
        foo
        """), .number)
    }

    func testCustomBlockDefineReturnType() {
        XCTAssertEqual(try expressionType("""
        define foo {
            define bar "hello"
            bar
        }
        foo
        """), .string)
    }

    func testCustomBlockOptionReturnType() {
        XCTAssertEqual(try expressionType("""
        define foo {
            option bar "hello"
            bar
        }
        foo { bar "goodbye" }
        """), .string)
    }

    func testCustomBlockCallReturnType() {
        XCTAssertEqual(try expressionType("""
        define foo {
            define bar "hello"
            bar
        }
        define bar {
            define baz foo()
            "dog" baz
        }
        bar
        """), .list(.string))
    }

    func testCustomBlockConditionalReturnType() {
        XCTAssertEqual(try expressionType("""
        define foo {
            option bar true
            if bar {
                "Hello"
            } else {
                55
            }
        }
        foo { bar true }
        """), .union([.string, .number]))
    }

    func testCustomBlockLoopReturnType() {
        XCTAssertEqual(try expressionType("""
        define foo {
            option count 1
            for i in 1 to count {
                i
            }
        }
        foo { count 5 }
        """), .list(.number))
    }

    func testPathStepReturnType() {
        XCTAssertEqual(try expressionType("square step 0.1"), .path)
        XCTAssertEqual(try expressionType("(union { square }) step 0.1"), .path)
    }

    func testPathPointsStepReturnType() {
        XCTAssertEqual(try expressionType("""
        define p path {
            point 0
            point 1
        }
        p.points step 2
        """), .list(.point))
    }

    func testCustomBlockRecursiveReturnType() {
        XCTAssertEqual(try expressionType("""
        define foo {
            option count 1
            if count > 0 {
                count
                foo { count count - 1 }
            }
        }
        foo { count 5 }
        """), .list(.any)) // TODO: .list(.number)
    }

    func testCustomFunctionReturnType() {
        XCTAssertEqual(try expressionType("""
        define foo() { 5 + 1 }
        foo
        """), .number)
    }

    func testCustomFunctionReturnType2() {
        XCTAssertEqual(try expressionType("""
        define foo(bar) { bar + 1 }
        foo(1)
        """), .number)
    }

    func testCustomFunctionReturnType3() {
        XCTAssertEqual(try expressionType("""
        define foo(bar baz) { bar < baz }
        (foo 1 2)
        """), .boolean)
    }

    func testPropertySetterReturnsVoid() {
        XCTAssertEqual(try expressionType("""
        define foo() { color red }
        foo()
        """), .void)
    }

    func testColorPropertyMemberType() {
        XCTAssertEqual(try expressionType("color.red"), .number)
    }

    func testColorPropertyMemberTypes() {
        XCTAssertEqual(try expressionType("color.red"), .number)
        XCTAssertEqual(try expressionType("color.green"), .number)
        XCTAssertEqual(try expressionType("color.blue"), .number)
        XCTAssertEqual(try expressionType("color.alpha"), .number)
    }

    func testColorFactoryFunctionTypes() {
        XCTAssertEqual(try expressionType("rgb 0.25 0.5 0.75"), .color)
        XCTAssertEqual(try expressionType("hsb 0.5 1 0.75"), .color)
    }

    func testRotationPropertyMemberTypes() {
        XCTAssertEqual(ValueType.rotation.memberType("roll"), .halfturns)
        XCTAssertEqual(ValueType.rotation.memberType("yaw"), .halfturns)
        XCTAssertEqual(ValueType.rotation.memberType("pitch"), .halfturns)
        XCTAssertEqual(ValueType.rotation.memberType("axis"), .vector)
        XCTAssertEqual(ValueType.rotation.memberType("angle"), .halfturns)
    }

    func testBlockMemberType() {
        XCTAssertEqual(try expressionType("cube.bounds"), .bounds)
    }

    func testBlockExpressionMemberType() {
        XCTAssertEqual(try expressionType("path { point 0 }.bounds"), .bounds)
    }

    func testCustomConstantMemberType() {
        XCTAssertEqual(try expressionType("""
        define foo red
        foo.green
        """), .number)
    }

    func testCustomBlockResultMemberType() {
        XCTAssertEqual(try expressionType("""
        define foo { cube }
        foo.bounds
        """), .bounds)
    }

    func testCustomFunctionResultMemberType() {
        XCTAssertEqual(try expressionType("""
        define foo() { red }
        foo.blue
        """), .number)
    }

    func testEmptyTupleCountType() {
        XCTAssertEqual(try expressionType("""
        define foo ()
        foo.count
        """), .number)
    }

    func testUnionMemberType() {
        XCTAssertEqual(try expressionType("""
        define foo () {
            if rnd > 0.5 {
                (1 2 1)
            } else {
                "#f00"
            }
        }
        foo.blue
        """), .number)
    }

    func testPolygonsMemberType() {
        XCTAssertEqual(try expressionType("""
        cube.polygons
        """), .list(.polygon))
    }

    func testPolygonPointsMemberType() {
        XCTAssertEqual(try expressionType("""
        cube.polygons.first.points
        """), .list(.point))
    }

    func testPointColorMemberType() {
        XCTAssertEqual(try expressionType("""
        (square { color red }).points.first.color
        """), .optional(.color))
    }

    func testPointColorMemberType2() {
        XCTAssertEqual(try expressionType("""
        square.points.first.color
        """), .optional(.color))
    }

    func testPointCurvedMemberType() {
        XCTAssertEqual(try expressionType("""
        square.points.first.isCurved
        """), .boolean)
    }

    func testImportShapeType() {
        XCTAssertEqual(try expressionType("""
        import "foo.shape"
        """), .any)
    }

    func testImportModelType() {
        XCTAssertEqual(try expressionType("""
        import "foo.obj"
        """), .mesh)
    }

    func testImportModelType2() {
        XCTAssertEqual(try expressionType("""
        define foo {
            import "foo.obj"
        }
        foo
        """), .mesh)
    }

    func testImportTextType() {
        XCTAssertEqual(try expressionType("""
        import "foo.txt"
        """), .string)
    }

    func testImportJSONType() {
        XCTAssertEqual(try expressionType("""
        import "foo.json"
        """), .any)
    }

    // MARK: Function parameter inference

    func testInferSimpleFunctionParameter() throws {
        let type = try functionType(in: "define foo(bar) { bar + 1 }")
        XCTAssertEqual(type.parameterType, .tuple([.numberOrVector]))
        XCTAssertEqual(type.returnType, .number)
    }

    func testInferSimpleFunctionParameters() throws {
        let type = try functionType(in: "define foo(bar baz) { bar + baz }")
        XCTAssertEqual(type.parameterType, .tuple([.additiveOperand, .additiveOperand]))
        XCTAssertEqual(type.returnType, .union([.number, .list(.number)]))
    }

    func testInferFunctionParameterInBlock() throws {
        let type = try functionType(in: """
        define foo(bar) {
            cube {
                color bar
            }
        }
        """)
        XCTAssertEqual(type.parameterType, .tuple([.color]))
        XCTAssertEqual(type.returnType, .mesh)
    }

    func testInferFunctionParameterUsedInImport() throws {
        let type = try functionType(in: """
        define foo(bar) {
            import bar
        }
        """)
        XCTAssertEqual(type.parameterType, .tuple([.string]))
        XCTAssertEqual(type.returnType, .any)
    }

    func testComplexNestedFunctionParameters() throws {
        let type = try functionType(in: """
        define foo(bar) { bar + 1 }
        define bar(baz quux) {
            foo(baz) + 1
            print quux
        }
        """)
        XCTAssertEqual(type.parameterType, .tuple([.numberOrVector, .list(.any)]))
        XCTAssertEqual(type.returnType, .number)
    }

    func testConditionalFunctionParameter() throws {
        let type = try functionType(in: """
        define foo(bar) {
            if bar {
                "hello"
            }
        }
        """)
        XCTAssertEqual(type.parameterType, .tuple([.boolean]))
        XCTAssertEqual(type.returnType, .union([.string, .void]))
    }

    func testConditionalFunctionParameter2() throws {
        let type = try functionType(in: """
        define foo(bar) {
            if bar < 3 {
                "hello"
            }
        }
        """)
        XCTAssertEqual(type.parameterType, .tuple([.number]))
        XCTAssertEqual(type.returnType, .union([.string, .void]))
    }

    func testConditionalFunctionParameters() throws {
        let type = try functionType(in: """
        define foo(bar baz) {
            if bar = baz {
                bar + 1
            } else {
                print baz
            }
        }
        """)
        XCTAssertEqual(type.parameterType, .tuple([.numberOrVector, .list(.any)]))
        XCTAssertEqual(type.returnType, .union([.number, .void]))
    }

    func testConditionalFunctionParameters2() throws {
        let type = try functionType(in: """
        define foo(bar baz) {
            if bar > 1 {
                print bar + 1
            } else {
                print not baz
            }
        }
        """)
        XCTAssertEqual(type.parameterType, .tuple([.number, .any]))
        XCTAssertEqual(type.returnType, .void)
    }

    func testConditionalFunctionParameters3() throws {
        let type = try functionType(in: """
        define foo(bar baz) {
            if baz > 1 {
                print bar
            } else {
                print bar + 1
            }
        }
        """)
        XCTAssertEqual(type.parameterType, .tuple([.union([.number, .radians, .halfturns, .list(.any)]), .number]))
        XCTAssertEqual(type.returnType, .void)
    }

    func testConditionalFunctionParameters4() throws {
        let type = try functionType(in: """
        define foo(bar) {
            if true {
                print bar + 1
                texture bar
            } else {
                print bar + 1
            }
        }
        """)
        XCTAssertEqual(type.parameterType, .tuple([.union([.numberOrVector, .texture]).simplified()]))
        XCTAssertEqual(type.returnType, .void)
    }

    func testFunctionParameterInferenceInsideTuple() throws {
        let type = try functionType(in: """
        define foo(bar baz) {
            (bar and baz 2)
        }
        """)
        XCTAssertEqual(type.parameterType, .tuple([.boolean, .boolean]))
    }

    func testFunctionParameterInferenceInsideMember() throws {
        let type = try functionType(in: """
        define foo(bar) {
            (bar + 3 2).count
        }
        """)
        XCTAssertEqual(type.parameterType, .tuple([.numberOrVector]))
    }

    func testFunctionParameterInferenceInsideSubscript() throws {
        let type = try functionType(in: """
        define foo(bar baz) {
            (-bar 2)[baz]
        }
        """)
        XCTAssertEqual(type.parameterType, .tuple([.numberOrVector, .union([.number, .string])]))
    }

    func testFunctionParameterInferenceInsideNestedDefine() throws {
        let type = try functionType(in: """
        define foo(bar) {
            define baz bar + 1
        }
        """)
        XCTAssertEqual(type.parameterType, .tuple([.numberOrVector]))
    }

    func testFunctionParameterInferenceInsideNestedFunctionDefine() throws {
        let type = try functionType(in: """
        define foo(bar) {
            define baz() {
                bar + 1
            }
        }
        """)
        XCTAssertEqual(type.parameterType, .tuple([.numberOrVector]))
    }

    func testFunctionParameterInferenceInsideNestedBlockDefine() throws {
        let type = try functionType(in: """
        define foo(bar) {
            define baz() {
                bar + 1
            }
        }
        """)
        XCTAssertEqual(type.parameterType, .tuple([.numberOrVector]))
    }

    func testErrorThrowingArgumentHasCorrectRange() throws {
        #if canImport(CoreGraphics) && canImport(CoreText)
        let name = ""
        let program = try parse("""
        define foo(bar baz) {
            if baz {
                font bar
            }
        }
        foo("\(name)" true)
        """)
        let range = program.source.range(of: "\"\(name)\"")
        let context = EvaluationContext(source: "", delegate: nil)
        XCTAssertThrowsError(try program.evaluate(in: context)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            guard case .unknownValue("", name: "font", options: _)? = error?.type else {
                return XCTFail("Expected a blank font error")
            }
            XCTAssertEqual(error?.range, range)
        }
        #endif
    }

    func testFunctionWithForwardReferenceToConstant() throws {
        let type = try functionType(for: "foo", in: """
        define foo() {
            bar
        }
        define bar 3
        """)
        XCTAssertEqual(type.parameterType, .void)
        XCTAssertEqual(type.returnType, .number)
    }

    func testFunctionWithForwardReferenceToFunction() throws {
        let type = try functionType(for: "foo", in: """
        define foo() {
            bar
        }
        define bar() {
            3
        }
        """)
        XCTAssertEqual(type.parameterType, .void)
        XCTAssertEqual(type.returnType, .number)
    }

    func testFunctionWithNestedForwardReferenceToFunction() throws {
        let type = try functionType(for: "foo", in: """
        define foo() {
            bar
        }
        define bar() {
            baz
        }
        define baz() {
            3
        }
        """)
        XCTAssertEqual(type.parameterType, .void)
        // TODO: this should actually be a number
        XCTAssertEqual(type.returnType, .any)
    }

    // MARK: Block type inference

    func testEmptyBlock() throws {
        let type = try blockType(in: """
        define foo {}
        """)
        XCTAssertEqual(type.childTypes, .void)
        XCTAssertEqual(type.returnType, .void)
    }

    func testBlockPrintingChildren() throws {
        let type = try blockType(in: """
        define foo {
            print children
        }
        """)
        XCTAssertEqual(type.childTypes, .any)
        XCTAssertEqual(type.returnType, .void)
    }

    func testBlockLoopingOverChildren() throws {
        let type = try blockType(in: """
        define foo {
            for child in children { child }
        }
        """)
        XCTAssertEqual(type.childTypes, .any)
        XCTAssertEqual(type.returnType, .list(.any))
    }

    func testBlockWithChildMeshes() throws {
        let type = try blockType(in: """
        define foo {
            union children
        }
        """)
        XCTAssertEqual(type.childTypes, .mesh)
        XCTAssertEqual(type.returnType, .mesh)
    }

    func testBlockWithMixedChildTypes() throws {
        let input = """
        define foo {
            define foo children + 1
            union children
        }
        """
        let type = try blockType(in: input)
        XCTAssertEqual(type.childTypes, .union([.mesh, .numberOrVector]).simplified())
        XCTAssertEqual(type.returnType, .mesh)

        // No arguments
        XCTAssertThrowsError(try evaluate("\(input)\nfoo")) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Missing argument")
            XCTAssertEqual(error?.hint, """
            The 'foo' symbol expects an argument of type mesh, number, vector, or block.
            """)
        }

        // Empty block argument
        XCTAssertEqual(try evaluate("\(input)\nfoo {}").type, .mesh)

        // Empty tuple argument
        XCTAssertEqual(try evaluate("\(input)\nfoo ()").type, .mesh)

        // Mesh argument
        XCTAssertThrowsError(try evaluate("\(input)\nfoo cube")) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error?.hint, """
            The left operand for '+' should be a number, point, or vector, not a mesh.
            """)
        }

        // Numeric argument
        XCTAssertThrowsError(try evaluate("\(input)\nfoo 1")) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error?.hint, """
            The argument for 'union' should be a mesh or block, not a number.
            """)
        }
    }

    func testBlockWithIncompatibleChild() throws {
        let input = """
        define foo {
            define objects children cube
            union objects
        }
        """
        let type = try blockType(in: input)
        XCTAssertEqual(type.childTypes, .any)
        XCTAssertEqual(type.returnType, .mesh)
        XCTAssertThrowsError(try evaluate("\(input)\nfoo 1")) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.message, "Type mismatch")
            XCTAssertEqual(error?.hint, """
            The argument for 'union' should be a mesh or block, not a tuple.
            """)
        }
    }

    // MARK: Type unions

    func testTypeUnionIsOrderIndependent() {
        let type = ValueType.union([.string, .number])
        XCTAssertEqual(type, .union([.number, .string]))
    }

    func testSimpleTypeUnion() {
        let type = ValueType.string.union(.number)
        XCTAssertEqual(type, .union([.string, .number]))
    }

    func testSubtypeUnion() {
        let type = ValueType.string.union(.any)
        XCTAssertEqual(type, .any)
    }

    func testSubtypeUnion2() {
        let type = ValueType.any.union(.number)
        XCTAssertEqual(type, .any)
    }

    func testSimpleTypeUnionWithUnion() {
        var type = ValueType.string.union(.number)
        type.formUnion(.boolean)
        XCTAssertEqual(type, .union([.string, .number, .boolean]))
    }

    func testMergeSimpleTypeUnions() {
        var type = ValueType.union([.string, .number])
        type.formUnion(.union([.number, .boolean]))
        XCTAssertEqual(type, .union([.string, .number, .boolean]))
    }

    func testMergeTypeUnionsWithSubtypes() {
        var type = ValueType.union([.number, .any])
        type.formUnion(.union([.number, .boolean]))
        XCTAssertEqual(type, .any)
    }

    func testUnionSubtypeSimplification() {
        XCTAssertEqual(ValueType.union([.number, .any]).simplified(), .any)
        XCTAssertEqual(ValueType.union([.any, .boolean]).simplified(), .any)
        XCTAssertEqual(ValueType.union([.list(.any), .list(.number)]).simplified(), .list(.any))
    }

    func testNestedUnionSimplification() {
        XCTAssertEqual(
            ValueType.union([.boolean, .union([.number, .string])]).simplified(),
            .union([.boolean, .number, .string])
        )
        XCTAssertEqual(
            ValueType.list(.union([.number, .any])).simplified(),
            .list(.any)
        )
        XCTAssertEqual(
            ValueType.tuple([.union([.number, .any]), .union([.any, .boolean])]).simplified(),
            .tuple([.any, .any])
        )
        XCTAssertEqual(
            ValueType.object(["foo": .union([.number, .any]), "bar": .union([.any, .boolean])]).simplified(),
            .object(["foo": .any, "bar": .any])
        )
    }

    // MARK: Type conversion

    func testCastNumberToNumberTuple() {
        XCTAssert(Value(1).isConvertible(to: .tuple([.number])))
        XCTAssertEqual(try evaluate("1", as: .tuple([.number])), .tuple([.number(1)]))
    }

    func testCastNumberToNumberList() {
        XCTAssert(Value(1).isConvertible(to: .list(.number)))
        XCTAssertEqual(try evaluate("1", as: .list(.number)), [.number(1)])
    }

    func testCastVectorToSizeAndViceVersa() {
        XCTAssert(Value.vector(.one).isConvertible(to: .size))
        XCTAssert(Value.size(.one).isConvertible(to: .vector))
        XCTAssertEqual(try evaluate("cube.bounds.size", as: .vector), .vector(.one))
    }

    func testCastNumberToColor() {
        XCTAssert(Value(1).isConvertible(to: .color))
        XCTAssertEqual(try evaluate("1", as: .color), .color(.white))
    }

    func testCastNumberToColorList() {
        XCTAssert(Value(1).isConvertible(to: .list(.color)))
        XCTAssertEqual(try evaluate("1", as: .list(.color)), [.color(.white)])
    }

    func testCastNumericCoupletToColor() {
        XCTAssert(Value(1, 0.5).isConvertible(to: .color))
        XCTAssertEqual(
            try evaluate("1 0.5", as: .color),
            .color(.white.withAlphaComponent(0.5))
        )
    }

    func testCastNumericTripletToColor() {
        XCTAssert(Value(1, 0.5, 0.1).isConvertible(to: .color))
        XCTAssertEqual(
            try evaluate("1 0.5 0.1", as: .color),
            .color(Color(red: 1, green: 0.5, blue: 0.1))
        )
    }

    func testCastNumericQuadrupletToColor() {
        XCTAssert(Value(1, 0.5, 0.1, 0.2).isConvertible(to: .color))
        XCTAssertEqual(
            try evaluate("1 0.5 0.1 0.2", as: .color),
            .color(Color(red: 1, green: 0.5, blue: 0.1, alpha: 0.2))
        )
    }

    func testCastNumericQuintupletToColor() {
        XCTAssertFalse(Value(1, 0.5, 0.1, 0.2, 0.3).isConvertible(to: .color))
        XCTAssertThrowsError(try evaluate("1 0.5 0.1 0.2 0.3", as: .color)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.type, .unexpectedArgument(for: "", max: 4))
        }
    }

    func testCastVoidToColor() {
        XCTAssertFalse(Value.void.isConvertible(to: .color))
        XCTAssertThrowsError(try evaluate("()", as: .color)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.type, .typeMismatch(
                for: "", expected: "color", got: "empty tuple"
            ))
        }
    }

    func testCastColorWithAlphaToColor() {
        XCTAssert(Value(.color(.red), 0.5).isConvertible(to: .color))
        XCTAssertEqual(
            try evaluate("red 0.5", as: .color),
            .color(.red.withAlphaComponent(0.5))
        )
    }

    func testCastColorToNumberList() {
        XCTAssert(Value.color(.red).isConvertible(to: .list(.number)))
        XCTAssertEqual(try evaluate("red", as: .list(.number)), [1, 0, 0, 1])
    }

    func testCastColorWithAlphaToNumberList() {
        XCTAssert(Value(.color(.red), 0.5).isConvertible(to: .list(.number)))
        XCTAssertEqual(
            try evaluate("red 0.5", as: .list(.number)),
            [1, 0, 0, 0.5]
        )
    }

    func testCastNumericCoupletToNumberList() {
        XCTAssert(Value(1, 0.5).isConvertible(to: .list(.number)))
        XCTAssertEqual(try evaluate("1 0.5", as: .list(.number)), [1, 0.5])
    }

    func testCastNumericCoupletToAnyList() {
        XCTAssert(Value(1, 0.5).isConvertible(to: .list(.any)))
        XCTAssertEqual(try evaluate("1 0.5", as: .list(.any)), [1, 0.5])
    }

    func testCastMixedTupleToStringList() {
        XCTAssert(Value("foo", 0.5, true).isConvertible(to: .list(.string)))
        XCTAssertEqual(
            try evaluate("\"foo\" 0.5 true", as: .list(.string)),
            ["foo", "0.5", "true"]
        )
    }

    func testCastNumericCoupletToNumberTuple() {
        let type = ValueType.tuple([.number, .number])
        XCTAssert(Value(1, 0.5).isConvertible(to: type))
        XCTAssertEqual(try evaluate("1 0.5", as: type), .tuple([1, 0.5]))
    }

    func testCastNumericCoupletToAnyTuple() {
        let type = ValueType.tuple([.any, .any])
        XCTAssert(Value(1, 0.5).isConvertible(to: type))
        XCTAssertEqual(try evaluate("1 0.5", as: type), .tuple([1, 0.5]))
    }

    func testCastMixedTupleToMixedTuple() {
        let type = ValueType.tuple([.string, .number, .boolean])
        XCTAssert(Value("foo", 0.5, true).isConvertible(to: type))
        XCTAssertEqual(
            try evaluate("\"foo\" 0.5 true", as: type),
            .tuple(["foo", 0.5, true])
        )
    }

    func testCastMixedTupleToStringTuple() {
        let type = ValueType.tuple([.string, .string, .string])
        XCTAssert(Value("foo", 0.5, true).isConvertible(to: type))
        XCTAssertEqual(
            try evaluate("\"foo\" 0.5 true", as: type),
            .tuple(["foo", "0.5", "true"])
        )
    }

    func testCastMixedTupleToString() {
        XCTAssert(Value("foo", 0.5, true).isConvertible(to: .string))
        XCTAssertEqual(
            try evaluate("\"foo\" 0.5 true", as: .string),
            "foo0.5 true"
        )
    }

    func testCastMixedNestedTupleToString() {
        XCTAssert(Value("foo", Value(0.5, 1), "bar", true).isConvertible(to: .string))
        XCTAssertEqual(
            try evaluate("\"foo\" (0.5 1) \"bar\" true", as: .string),
            "foo0.5 1bartrue"
        )
    }

    func testCastTextureToString() throws {
        let url = TestDelegate().resolveURL(for: "Stars1.jpg")
        let texture = try Texture.file(name: "Stars1.jpg", url: url)
        XCTAssert(Value.texture(texture).isConvertible(to: .string))
        XCTAssertEqual(try evaluate("""
        texture "Stars1.jpg"
        define foo texture
        foo
        """, as: .string), .string(url.path))
    }

    func testCheckerboardConstantType() throws {
        #if canImport(CoreGraphics) && canImport(ImageIO)
        XCTAssertEqual(try expressionType("checkerboard"), .texture)
        XCTAssertEqual(try evaluate("checkerboard", as: .texture), .texture(.checkerboard))
        #endif
    }

    func testCastFontToString() throws {
        #if canImport(CoreGraphics)
        XCTAssert(Value.font("times").isConvertible(to: .string))
        XCTAssertEqual(try evaluate("""
        font "EdgeOfTheGalaxyRegular-OVEa6.otf"
        define foo font
        foo
        """, as: .string), .string("Edge of the Galaxy Regular"))
        #endif
    }

    func testCastFontToTexture() throws {
        #if canImport(CoreGraphics)
        XCTAssertFalse(Value.font("times").isConvertible(to: .texture))
        XCTAssertThrowsError(try evaluate("font \"times\"\nfont", as: .texture)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.type, .typeMismatch(for: "", index: -1, expected: "texture", got: "font"))
        }
        #endif
    }

    func testCastTextureToFont() throws {
        #if canImport(CoreGraphics)
        let url = TestDelegate().resolveURL(for: "Stars1.jpg")
        let texture = try Texture.file(name: "Stars1.jpg", url: url)
        XCTAssertFalse(Value.texture(texture).isConvertible(to: .font))
        XCTAssertThrowsError(try evaluate("texture \"Stars1.jpg\"\ntexture", as: .font)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.type, .typeMismatch(for: "", index: -1, expected: "font", got: "texture"))
        }
        #endif
    }

    func testCastPathToMesh() throws {
        XCTAssert(Value.path(.square()).isConvertible(to: .mesh))
        XCTAssertNotNil(try evaluate("square", as: .mesh))
    }

    func testCastPolygonToPath() throws {
        XCTAssertNotNil(try evaluate("""
        define triangle polygon {
            point 0 0
            point 1 0
            point 1 1
        }
        triangle
        """, as: .path))
    }

    func testCastPolygonToMesh() throws {
        XCTAssertNotNil(try evaluate("""
        define triangle polygon {
            point 0 0
            point 1 0
            point 1 1
        }
        triangle
        """, as: .mesh))
    }

    func testCastStringToInt() throws {
        XCTAssertEqual(try evaluate("\"1\" + 2", as: .any), 3)
        XCTAssertEqual(try evaluate("\"2\" * \"3\"", as: .any), 6)
        XCTAssertEqual(try evaluate("3 - \"4\"", as: .any), -1)
        XCTAssertEqual(try evaluate("+\"5\"", as: .any), 5)
        XCTAssertEqual(try evaluate("-\"7\"", as: .any), -7)
    }

    func testCastStringToDouble() throws {
        XCTAssertEqual(try evaluate("\"1.5\" + \"2.3\"", as: .any), 3.8)
    }

    func testCastStringTupleToVector() throws {
        XCTAssertEqual(try evaluate("\"1.5\" \"2.3\" \"0\"", as: .vector), .vector([1.5, 2.3, 0]))
    }

    func testCastStringToNumberOrList() throws {
        let type = ValueType.union([.list(.any), .number])
        XCTAssertEqual(try evaluate("\"foo\"", as: type), ["foo"])
    }

    func testCastHexStringToColor() throws {
        XCTAssertEqual(try evaluate("\"#f00\"", as: .color), .color(.red))
    }

    func testCastNamedColors() throws {
        for (name, hex) in [
            ("red", "#FF0000"), ("GREEN", "#008000"), ("lime", "#00FF00"),
            ("RebeccaPurple", "#663399"), ("cornflowerblue", "#6495ED"),
            ("gray", "#808080"), ("grey", "#808080"),
            ("darkslategrey", "#2F4F4F"), ("darkslategray", "#2F4F4F"),
            ("cyan", "#00FFFF"), ("aqua", "#00FFFF"),
            ("transparent", "#00000000"),
        ] {
            let expected = try XCTUnwrap(Color(hexString: hex))
            XCTAssertEqual(try evaluate("\"\(name)\"", as: .color), .color(expected), name)
        }
        XCTAssertEqual(try evaluate("\"red\" 0.5", as: .color), .color(Color.red.withAlphaComponent(0.5)))
        XCTAssertNil(Value.string("notacolor").as(.color))
        XCTAssertNil(Value.string("currentColor").as(.color))
    }

    func testCastObjectToColor() {
        let type = ValueType.color
        let value = Value.object([
            "red": .number(0.25),
            "green": .number(0.5),
            "blue": .number(0.75),
            "alpha": .number(0.8),
        ])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .color(Color(red: 0.25, green: 0.5, blue: 0.75, alpha: 0.8)))
    }

    func testCastObjectToColorDefaultsAlpha() {
        let type = ValueType.color
        let value = Value.object([
            "red": .number(0.25),
            "green": .number(0.5),
            "blue": .number(0.75),
        ])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .color(Color(red: 0.25, green: 0.5, blue: 0.75, alpha: 1)))
    }

    func testCastObjectToColorDefaultsMissingComponents() {
        let type = ValueType.color
        let value = Value.object(["green": .number(0.5)])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .color(Color(red: 0, green: 0.5, blue: 0, alpha: 1)))
    }

    func testCastObjectToColorCoercesStringComponents() {
        let type = ValueType.color
        let value = Value.object([
            "red": .string("0.25"),
            "green": .string("0.5"),
            "blue": .string("0.75"),
            "alpha": .string("0.8"),
        ])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .color(Color(red: 0.25, green: 0.5, blue: 0.75, alpha: 0.8)))
    }

    func testCastObjectToColorWithHSBComponents() {
        let type = ValueType.color
        let value = Value.object([
            "hue": .number(0.5),
            "saturation": .number(1),
            "brightness": .number(0.75),
            "alpha": .number(0.8),
        ])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .color(Color(hue: 0.5, saturation: 1, brightness: 0.75, alpha: 0.8)))
    }

    func testCastInvalidObjectToColor() {
        let type = ValueType.color
        let value = Value.object(["red": .number(0.25), "hue": .number(0.5)])
        XCTAssertFalse(value.isConvertible(to: type))
    }

    func testCastObjectToColorRejectsMixedRGBAndHSBMembers() {
        let type = ValueType.color
        for rgbMember in ["red", "green", "blue"] {
            let value = Value.object([
                rgbMember: .number(0.25),
                "hue": .number(0.5),
                "saturation": .number(1),
                "brightness": .number(0.75),
            ])
            XCTAssertFalse(value.isConvertible(to: type), """
            Expected mixed \(rgbMember) and hue/saturation/brightness to be rejected
            """)
            XCTAssertThrowsError(try value.as(type, in: nil)) { error in
                XCTAssertEqual(error as? RuntimeErrorType, .custom(
                    "Color initializer cannot mix red/green/blue with hue/saturation/brightness"
                ))
            }
        }
    }

    func testCastObjectToVectorUsesMemberwiseConstructor() {
        let type = ValueType.vector
        let value = Value.object([
            "x": .number(1),
            "y": .number(2),
        ])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .vector(Vector(1, 2, 0)))
    }

    func testCastObjectToSizeUsesMemberwiseConstructor() {
        let type = ValueType.size
        let value = Value.object([
            "width": .number(2),
            "depth": .number(4),
        ])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .size(Vector(2, 1, 4)))
    }

    func testCastObjectToPolygonUsesMemberwiseConstructor() throws {
        let type = ValueType.polygon
        let value = Value.object([
            "points": .tuple([
                .point(PathPoint(0, 0)),
                .point(PathPoint(1, 0)),
                .point(PathPoint(0, 1)),
            ]),
        ])
        let polygon = try XCTUnwrap(value.as(type)?.value as? Euclid.Polygon)
        XCTAssertEqual(polygon.vertices.map(\.position), [
            Vector(0, 0, 0),
            Vector(1, 0, 0),
            Vector(0, 1, 0),
        ])
    }

    func testCastObjectToPolygonPreservesExplicitMaterialAndVertexColors() throws {
        let material = Material(color: .blue)
        let type = ValueType.polygon
        let value = Value.object([
            "points": .tuple([
                .point(PathPoint(0, 0, color: .red)),
                .point(PathPoint(1, 0, color: .red)),
                .point(PathPoint(0, 1, color: .red)),
            ]),
            "material": .material(material),
        ])
        let polygon = try XCTUnwrap(value.as(type)?.value as? Euclid.Polygon)
        XCTAssertEqual(polygon.material as? Material, material)
        XCTAssertEqual(polygon.vertices.map(\.color), [.red, .red, .red])
    }

    func testCastJSONLikeObjectToPolygonUsesMemberwiseConstructor() throws {
        let type = ValueType.polygon
        let value = Value.object([
            "points": .tuple([
                .object(["position": .tuple([.number(0), .number(0)])]),
                .object(["position": .tuple([.number(1), .number(0)])]),
                .object(["position": .tuple([.number(0), .number(1)])]),
            ]),
        ])
        let polygon = try XCTUnwrap(value.as(type)?.value as? Euclid.Polygon)
        XCTAssertEqual(polygon.vertices.map(\.position), [
            Vector(0, 0, 0),
            Vector(1, 0, 0),
            Vector(0, 1, 0),
        ])
    }

    func testCastObjectToMeshUsesMemberwiseConstructor() throws {
        let polygon = try XCTUnwrap(Euclid.Polygon([[0, 0], [1, 0], [0, 1]]))
        let type = ValueType.mesh
        let value = Value.object([
            "name": .string("triangle"),
            "polygons": .tuple([.polygon(polygon)]),
        ])
        let geometry = try XCTUnwrap(value.as(type)?.value as? Geometry)
        XCTAssertEqual(geometry.name, "triangle")
        XCTAssertEqual(geometry.polygons { false }.count, 2)
        XCTAssertEqual(geometry.polygons { false }.first, polygon)
    }

    func testCastObjectToMeshPreservesExplicitMaterialAndVertexColors() throws {
        let material = Material(color: .blue)
        let polygon = try XCTUnwrap(Euclid.Polygon([
            Vertex(0, 0, color: .red),
            Vertex(1, 0, color: .red),
            Vertex(0, 1, color: .red),
        ]))
        let type = ValueType.mesh
        let value = Value.object([
            "name": .string("triangle"),
            "polygons": .tuple([.polygon(polygon)]),
            "material": .material(material),
        ])
        let geometry = try XCTUnwrap(value.as(type)?.value as? Geometry)
        let outputPolygon = try XCTUnwrap(geometry.polygons { false }.first)
        XCTAssertEqual(geometry.material, material)
        XCTAssertEqual(outputPolygon.material as? Material, material)
        XCTAssertEqual(outputPolygon.vertices.map(\.color), [.red, .red, .red])
    }

    func testCastJSONLikeObjectToMeshUsesMemberwiseConstructor() throws {
        let type = ValueType.mesh
        let value = Value.object([
            "name": .string("triangle"),
            "polygons": .tuple([
                .object([
                    "points": .tuple([
                        .object(["position": .tuple([.number(0), .number(0)])]),
                        .object(["position": .tuple([.number(1), .number(0)])]),
                        .object(["position": .tuple([.number(0), .number(1)])]),
                    ]),
                ]),
            ]),
        ])
        if case let .object(values) = value {
            if case let .tuple(polygons)? = values["polygons"] {
                XCTAssertNotNil(try polygons.first?.as(.polygon, in: nil))
            }
            XCTAssertNotNil(try values["polygons"]?.as(.list(.any), in: nil))
            XCTAssertNotNil(try values["polygons"]?.as(.list(.polygon), in: nil))
        }
        let geometry = try XCTUnwrap(value.as(type)?.value as? Geometry)
        XCTAssertEqual(geometry.name, "triangle")
        XCTAssertEqual(geometry.polygons { false }.count, 2)
    }

    func testCastObjectToPathUsesMemberwiseConstructor() throws {
        let type = ValueType.path
        let value = Value.object([
            "points": .tuple([
                .point(PathPoint(0, 0)),
                .point(PathPoint(1, 0)),
                .point(PathPoint(1, 1)),
            ]),
            "fillrule": .string("nonZero"),
        ])
        let path = try XCTUnwrap(value.as(type)?.value as? Path)
        XCTAssertEqual(path.windingRule, .nonZero)
        XCTAssertEqual(path.points.map(\.position), [
            Vector(0, 0, 0),
            Vector(1, 0, 0),
            Vector(1, 1, 0),
        ])
    }

    func testCastObjectToPathPreservesExistingPointColorsWhenColorIsUnset() throws {
        let points = Value.tuple([
            .point(PathPoint(0, 0, color: .red)),
            .point(PathPoint(1, 0, color: .green)),
            .point(PathPoint(1, 1)),
        ])
        for color in [nil, Value.void] {
            var fields = ["points": points]
            fields["color"] = color
            let path = try XCTUnwrap(Value.object(fields).as(.path)?.value as? Path)
            XCTAssertEqual(path.points.map(\.color), [.red, .green, nil])
        }
    }

    func testCastObjectToPointAllowsUnsetColorAndDetail() {
        let value = Value.object(["x": 2, "color": .void, "detail": .void])
        XCTAssertEqual(value.as(.point), .point(PathPoint(2, 0)))
    }

    func testCastObjectToPathAppliesOptionalColorToAllPoints() throws {
        let type = ValueType.path
        let value = Value.object([
            "points": .tuple([
                .point(PathPoint(0, 0, color: .red)),
                .point(PathPoint(1, 0)),
                .point(PathPoint(1, 1, color: .green)),
            ]),
            "color": .color(.blue),
        ])
        let path = try XCTUnwrap(value.as(type)?.value as? Path)
        XCTAssertEqual(path.points.map(\.color), [.blue, .blue, .blue])
    }

    func testCastJSONLikeObjectToPathAppliesOptionalColorToAllPoints() throws {
        let type = ValueType.path
        let value = Value.object([
            "points": .tuple([
                .object(["position": .tuple([.number(0), .number(0)])]),
                .object(["position": .tuple([.number(1), .number(0)])]),
                .object(["position": .tuple([.number(1), .number(1)])]),
            ]),
            "color": .color(.blue),
        ])
        let path = try XCTUnwrap(value.as(type)?.value as? Path)
        XCTAssertEqual(path.points.map(\.position), [
            Vector(0, 0, 0),
            Vector(1, 0, 0),
            Vector(1, 1, 0),
        ])
        XCTAssertEqual(path.points.map(\.color), [.blue, .blue, .blue])
    }

    func testCastObjectToPointUsesMemberwiseConstructor() throws {
        let type = ValueType.point
        let value = Value.object([
            "position": .vector(Vector(1, 2, 3)),
            "z": .number(4),
            "color": .color(.red),
            "isCurved": .boolean(true),
        ])
        let point = try XCTUnwrap(value.as(type)?.value as? PathPoint)
        XCTAssertEqual(point.position, Vector(1, 2, 4))
        XCTAssertEqual(point.color, .red)
        XCTAssertTrue(point.isCurved)
    }

    func testCastNestedTupleArguments() throws {
        let type = ValueType.tuple([.list(.string), .string])
        XCTAssert(Value(Value("foo", "bar"), "baz").isConvertible(to: type))
        XCTAssertEqual(
            try evaluate("(\"foo\" \"bar\") \"baz\"", as: type),
            .tuple([["foo", "bar"], "baz"])
        )
    }

    func testCastObjectToAnyList() {
        let type = ValueType.list(.any)
        let value = Value.object(["foo": "bar", "baz": "quux"])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), [value])
    }

    func testCastObjectToStringTupleList() {
        let type = ValueType.list(.tuple([.string, .string]))
        let value = Value.object(["foo": "bar", "baz": "quux"])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), [.tuple(["baz", "quux"]), .tuple(["foo", "bar"])])
    }

    func testCastObjectToStringNumberTupleList() {
        let type = ValueType.list(.tuple([.string, .number]))
        let value = Value.object(["foo": 1, "baz": 2])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), [.tuple(["baz", 2]), .tuple(["foo", 1])])
    }

    func testCastObjectToTuple() {
        let type = ValueType.tuple([.tuple([.string, .boolean]), .tuple([.string, .number])])
        let value = Value.object(["foo": 1, "baz": true])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .tuple([.tuple(["baz", true]), .tuple(["foo", 1])]))
    }

    func testCastValueToOptional() {
        let type = ValueType.optional(.boolean)
        XCTAssert(Value.boolean(true).isConvertible(to: type))
        XCTAssert(Value.void.isConvertible(to: type))
        XCTAssertFalse(Value.number(5).isConvertible(to: type))
        XCTAssertThrowsError(try evaluate("5", as: type)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.type, .typeMismatch(
                for: "",
                index: -1,
                expected: "boolean", // Note: empty tuple not mentioned
                got: "number"
            ))
        }
    }

    func testCastValueToTupleWithOptional() {
        let type = ValueType.tuple([.boolean, .optional(.string)])
        let value = Value.boolean(true)
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .tuple([true]))
    }

    func testCastSingleElementTupleToList() {
        let type = ValueType.list(.number)
        let value = Value.tuple([5])
        XCTAssertEqual(value.as(type), [5])
    }

    func testCastSingleElementTupleToNumber() {
        let type = ValueType.number
        let value = Value.tuple([5])
        XCTAssertEqual(value.as(type), 5.0)
    }

    func testCastSingleElementTupleToRange() {
        let type = ValueType.range
        let range = RangeValue(from: 5, to: 6)
        let value = Value.tuple([.range(range)])
        XCTAssertEqual(value.as(type), .range(range))
    }

    func testCastSingleElementTupleToRangeOrString() {
        let type = ValueType.union([.range, .string])
        let range = RangeValue(from: 5, to: 6)
        let value = Value.tuple([.range(range)])
        XCTAssertEqual(value.as(type), .range(range))
    }

    func testCastSingleElementTupleToString() {
        let type = ValueType.string
        let value = Value.tuple([5])
        XCTAssertEqual(value.as(type), "5")
    }

    func testCastSingleElementTupleToAny() {
        let type = ValueType.any
        let value = Value.tuple(["foo"])
        XCTAssertEqual(value.as(type), "foo")
    }

    func testCastObjectToMaterial() {
        let type = ValueType.material
        let value = Value.object(["color": .color(.red), "metallicity": .number(0.5), "wrapmode": .string("box")])
        XCTAssertEqual(value.as(type), .material(.init(
            opacity: nil,
            albedo: .color(.red),
            normals: nil,
            metallicity: .color(.init(white: 0.5, alpha: 0.5)),
            roughness: nil,
            glow: nil,
            wrapMode: .box
        )))
    }

    func testCastInvalidObjectToMaterial() {
        let type = ValueType.material
        let value = Value.object(["color": .color(.red), "metalicity": .number(0.5)])
        XCTAssertFalse(value.isConvertible(to: type))
    }

    func testCastObjectToCompatibleObjectType() {
        let type = ValueType.object(["foo": .color, "bar": .string])
        let value = Value.object(["foo": .number(1), "bar": .boolean(true)])
        XCTAssertEqual(value.as(type), .object(["foo": .color(.white), "bar": .string("true")]))
    }

    func testCastObjectToAnyObjectType() {
        let type = ValueType.anyObject
        let value = Value.object(["foo": .color(.red), "bar": .string("baz")])
        XCTAssertEqual(value.as(type), value)
    }

    // MARK: Angle type conversions

    func testAnglesCastLikeNumbersInScalarContexts() {
        for angle in [Value.radians(0.5), .halfturns(0.5)] {
            for type: ValueType in [.color, .vector, .size, .point, .string, .text] {
                let expected = Value.number(0.5).as(type)
                XCTAssertNotNil(expected)
                XCTAssertEqual(angle.as(type), expected, "\(angle.type) to \(type)")
            }
            XCTAssertEqual(Value(angle, 0.25).as(.color), Value(0.5, 0.25).as(.color))
        }
    }

    func testAnglesCanSupplyAlphaInNumericColorLists() {
        for alpha in [Value.number(0.5), .radians(0.5), .halfturns(0.5)] {
            let color = Value(.color(.red), alpha)
            XCTAssertEqual(color.as(.list(.number)), [1, 0, 0, 0.5])
            XCTAssertEqual(color.as(.numberOrVector)?.values, [1, 0, 0, 0.5])
        }
    }

    func testCastRadiansToNumber() {
        let type = ValueType.number
        let value = Value.radians(.pi)
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .number(.pi))
    }

    func testCastRadiansToVector() {
        let type = ValueType.vector
        let value = Value.radians(.pi)
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .vector([.pi, 0, 0]))
    }

    func testCastRadiansToSize() {
        let type = ValueType.size
        let value = Value.radians(.pi)
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .size(Vector(size: .pi)))
    }

    func testCastHalfturnsToNumber() {
        let type = ValueType.number
        let value = Value.halfturns(1)
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .number(1))
    }

    func testCastNumberToRadians() {
        let type = ValueType.radians
        let value = Value.number(.pi)
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .radians(.pi))
    }

    func testCastNumberToHalfturns() {
        let type = ValueType.halfturns
        let value = Value.number(1)
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .halfturns(1))
    }

    func testCastRadiansToHalfturns() {
        let type = ValueType.halfturns
        let value = Value.radians(.pi)
        XCTAssertFalse(value.isConvertible(to: type))
        XCTAssertThrowsError(try evaluate("pi", as: .halfturns))
        XCTAssertThrowsError(try evaluate("pi * 2", as: .halfturns))
        XCTAssertThrowsError(try evaluate("pi / 2", as: .halfturns))
        XCTAssertThrowsError(try evaluate("asin(0.5) / 2", as: .halfturns))
    }

    func testRadiansMathTypes() {
        XCTAssertEqual(try evaluate("pi", as: .any), .radians(.pi))
        XCTAssertEqual(try evaluate("-pi", as: .any), .radians(-.pi))
        XCTAssertEqual(try evaluate("pi + pi", as: .any), .radians(.pi + .pi))
        XCTAssertEqual(try evaluate("pi - pi / 2", as: .any), .radians(.pi / 2))
        XCTAssertEqual(try evaluate("pi * 2", as: .any), .radians(.pi * 2))
        XCTAssertEqual(try evaluate("-pi / 2", as: .any), .radians(-.pi / 2))
        XCTAssertEqual(try evaluate("2 * pi / pi", as: .any), .number(2))
        XCTAssertEqual(try evaluate("-(2 * pi) / pi", as: .any), .number(-2))
        XCTAssertEqual(try evaluate("2 * pi * 0.5 + 2 // perimeter", as: .any), .number(.pi + 2))
        XCTAssertEqual(try evaluate("180 / pi", as: .any), .number(180 / .pi))
        XCTAssertEqual(try evaluate("pi * pi", as: .any), .number(.pi * .pi)) // TODO: should this error?
    }

    func testAbsoluteValuePreservesNumericType() throws {
        XCTAssertEqual(try evaluate("abs(-2)"), .number(2))
        XCTAssertEqual(try evaluate("abs(\"-2\")"), .number(2))
        XCTAssertEqual(try evaluate("abs(-pi)"), .radians(.pi))
        let angle = try evaluate("""
        define turn rotation(-0.5)
        abs(turn.roll)
        """)
        guard case let .halfturns(magnitude) = angle else {
            return XCTFail("Expected a half-turn angle")
        }
        XCTAssertEqual(magnitude, 0.5, accuracy: 1e-9)
    }

    func testHalfturnArithmeticPreservesUnits() throws {
        let definition = "define turn rotation(0.5)\ndefine angleValue turn.roll\n"
        let halfturns = try evaluate(definition + "angleValue").doubleValue
        for (expression, expected) in [
            ("+angleValue", halfturns),
            ("-angleValue", -halfturns),
            ("abs(-angleValue)", halfturns),
            ("angleValue * 2", halfturns * 2),
            ("2 * angleValue", halfturns * 2),
            ("angleValue / 2", halfturns / 2),
            ("angleValue + angleValue", halfturns * 2),
            ("angleValue + 0", halfturns),
            ("angleValue - angleValue", 0),
            ("angleValue % 1", halfturns),
        ] {
            XCTAssertEqual(try evaluate(definition + expression), .halfturns(expected), expression)
        }
        XCTAssertEqual(try evaluate(definition + "angleValue / angleValue"), .number(1))
        XCTAssertEqual(try evaluate(definition + "angleValue * angleValue"), .number(halfturns * halfturns))
        XCTAssertEqual(try evaluate(definition + "1 / angleValue"), .number(1 / halfturns))
        XCTAssertEqual(try evaluate(definition + "angleValue * pi"), .radians(halfturns * .pi))
        XCTAssertEqual(try evaluate(definition + "pi * angleValue"), .radians(halfturns * .pi))
        XCTAssertThrowsError(try evaluate(definition + "angleValue * 1", as: .radians))
        XCTAssertEqual(try evaluate(definition + "(angleValue 2) * 2"), .tuple([.halfturns(halfturns * 2), 4]))
        XCTAssertEqual(try evaluate(definition + "-(angleValue 2)"), .tuple([.halfturns(-halfturns), -2]))
    }

    func testHalfturnArithmeticInCustomDefinitions() throws {
        let definition = """
        define turn rotation(0.5)
        define doubled { turn.roll * 2 }
        define double(value) { value * 2 }

        """
        let halfturns = try evaluate(definition + "turn.roll").doubleValue
        XCTAssertEqual(try evaluate(definition + "doubled"), .halfturns(halfturns * 2))
        XCTAssertEqual(try evaluate(definition + "doubled {}"), .halfturns(halfturns * 2))
        XCTAssertEqual(try evaluate(definition + "double(turn.roll)").unpretransformed(), .halfturns(halfturns * 2))
    }

    func testRoundingPreservesAngleUnits() {
        let definition = "define turn rotation(0.75)\n"
        XCTAssertEqual(try evaluate(definition + "ceil(turn.roll)"), .halfturns(1))
        XCTAssertEqual(try evaluate(definition + "floor(turn.roll)"), .halfturns(0))
        XCTAssertEqual(try evaluate(definition + "round(turn.roll)"), .halfturns(1))
        XCTAssertEqual(try evaluate("ceil(pi)"), .radians(4))
        XCTAssertEqual(try evaluate("floor(pi)"), .radians(3))
        XCTAssertEqual(try evaluate("round(pi)"), .radians(3))
        XCTAssertEqual(try evaluate("round(2.5)"), .number(3))
    }

    func testDegreesToRadiansExpressions() throws {
        XCTAssertEqual(try evaluate("30 / 180 * pi", as: .radians), .radians(.pi / 6))
        XCTAssertEqual(try evaluate("30 / 180 * pi", as: .number), .number(.pi / 6))
        XCTAssertEqual(try evaluate("""
        define DEG_TO_RAD pi / 180
        30 * DEG_TO_RAD
        """, as: .radians), .radians(.pi / 6))
        XCTAssertEqual(try evaluate("""
        define DEG_TO_RAD pi / 180
        30 * DEG_TO_RAD
        """, as: .number), .number(.pi / 6))
        XCTAssertEqual(try evaluate("""
        define RAD_TO_DEG 1 / pi * 180
        30 / RAD_TO_DEG
        """, as: .radians), .radians(.pi / 6))
    }

    func testRadiansToDegreesExpressions() throws {
        XCTAssertEqual(try evaluate("""
        define RAD_TO_DEG 180 / pi
        pi / 2 * RAD_TO_DEG
        """, as: .number), .number(90))
        XCTAssertEqual(try evaluate("""
        define DEG_TO_RAD pi / 180
        pi * 0.25 / DEG_TO_RAD
        """, as: .number), .number(45))
    }

    // MARK: Rotation type conversions

    func testCastNumberToRotation() {
        let type = ValueType.rotation
        let value = Value.number(0.5)
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .rotation(.roll(.halfturns(0.5))))
    }

    func testCastNumberTupleToRotation() {
        let type = ValueType.rotation
        let value = Value.tuple([0, 0.5, 0])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .rotation(.yaw(.halfturns(0.5))))
    }

    func testCastHalfTurnsToRotation() {
        let type = ValueType.rotation
        let value = Value.halfturns(0.5)
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .rotation(.roll(.halfturns(0.5))))
    }

    func testCastHalfturnsTupleToRotation() {
        let type = ValueType.rotation
        let value = Value.tuple([0, 0, .halfturns(0.5)])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .rotation(.pitch(.halfturns(0.5))))
    }

    func testCastAxisAngleTupleToRotation() {
        let type = ValueType.rotation
        let value = Value.tuple([.halfturns(0.5), 0, 1, 0])
        let expected = Rotation(axis: .unitY, angle: .halfturns(0.5))
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), expected.map { .rotation($0) })
    }

    func testCastNumberAxisAngleTupleToRotation() {
        let type = ValueType.rotation
        let value = Value.tuple([0.5, 0, 1, 0])
        let expected = Rotation(axis: .unitY, angle: .halfturns(0.5))
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), expected.map { .rotation($0) })
    }

    func testCastAngleAndVectorTupleToRotation() {
        let type = ValueType.rotation
        let value = Value.tuple([.halfturns(0.5), .vector(.unitY)])
        let expected = Rotation(axis: .unitY, angle: .halfturns(0.5))
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), expected.map { .rotation($0) })
    }

    func testCastVectorAndAngleTupleToRotation() {
        let type = ValueType.rotation
        let value = Value.tuple([.vector(.unitY), .halfturns(0.5)])
        let expected = Rotation(axis: .unitY, angle: .halfturns(0.5))
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), expected.map { .rotation($0) })
    }

    func testCastAngleAndUnnormalizedVectorTupleToRotation() {
        let type = ValueType.rotation
        let value = Value.tuple([.halfturns(0.5), .vector(Vector(0, 2, 0))])
        let expected = Rotation(axis: .unitY, angle: .halfturns(0.5))
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), expected.map { .rotation($0) })
    }

    func testCastAxisAngleExpressionToRotation() throws {
        let expected = Rotation(axis: .unitY, angle: .halfturns(0.5))
        XCTAssertEqual(try evaluate("0.5 0 1 0", as: .rotation), expected.map { .rotation($0) })
    }

    func testCastAngleAndVectorExpressionToRotation() throws {
        let expected = Rotation(axis: .unitY, angle: .halfturns(0.5))
        XCTAssertEqual(try evaluate("0.5 (0 1 0)", as: .rotation), expected.map { .rotation($0) })
    }

    func testCastVectorAndAngleExpressionToRotation() throws {
        let expected = Rotation(axis: .unitY, angle: .halfturns(0.5))
        XCTAssertEqual(try evaluate("(0 1 0) 0.5", as: .rotation), expected.map { .rotation($0) })
    }

    func testCastTwoNumberTupleToRotationStillUsesEulerOrder() {
        let type = ValueType.rotation
        let value = Value.tuple([1, 0.5])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .rotation(Rotation(roll: .pi, yaw: .halfPi)))
    }

    func testCastParenthesizedTwoNumberTupleToRotationStillUsesEulerOrder() throws {
        let expected = Rotation(roll: .pi, yaw: .halfturns(2.0 / 21.0))
        XCTAssertEqual(try evaluate("1 (2 / 21)", as: .rotation), .rotation(expected))
    }

    func testCastHalfturnsInFourPartTupleToRotationIsAcceptedInAnglePosition() {
        let type = ValueType.rotation
        let value = Value.tuple([.halfturns(0.5), 0, 1, 0])
        let expected = Rotation(axis: .unitY, angle: .halfturns(0.5))
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), expected.map { .rotation($0) })
    }

    func testCastTaggedAnglesInFourPartTupleToRotationAsAxisCoordinates() {
        let value = Value.tuple([0.5, 0, .radians(1), .halfturns(0.5)])
        let expected = Rotation(axis: Vector(0, 1, 0.5), angle: .halfturns(0.5))
        XCTAssertEqual(value.as(.rotation), expected.map { .rotation($0) })
    }

    func testCastObjectToRotation() {
        let type = ValueType.rotation
        let value = Value.object([
            "roll": .halfturns(0.25),
            "yaw": .halfturns(0.5),
            "pitch": .halfturns(0.125),
        ])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .rotation(.init(
            roll: .halfturns(0.25),
            yaw: .halfturns(0.5),
            pitch: .halfturns(0.125)
        )))
    }

    func testCastObjectToRotationDefaultsMissingComponents() {
        let type = ValueType.rotation
        let value = Value.object(["yaw": .halfturns(0.5)])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .rotation(.yaw(.halfturns(0.5))))
    }

    func testCastObjectToAxisAngleRotation() {
        let type = ValueType.rotation
        let value = Value.object([
            "axis": .vector(.unitY),
            "angle": .halfturns(0.5),
        ])
        let expected = Rotation(axis: .unitY, angle: .halfturns(0.5))
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), expected.map { .rotation($0) })
    }

    func testCastObjectToAxisAngleRotationDefaultsAngle() {
        let type = ValueType.rotation
        let value = Value.object(["axis": .vector(.unitY)])
        XCTAssert(value.isConvertible(to: type))
        XCTAssertEqual(value.as(type), .rotation(.identity))
    }

    func testCastObjectToAxisAngleRotationRejectsZeroAxis() {
        let type = ValueType.rotation
        let value = Value.object([
            "axis": .vector(.zero),
            "angle": .halfturns(0.5),
        ])
        XCTAssertFalse(value.isConvertible(to: type))
        XCTAssertThrowsError(try value.as(type, in: nil)) { error in
            XCTAssertEqual(error as? RuntimeErrorType, .zeroAxisVector)
        }
    }

    func testCastObjectToRotationRejectsMixedEulerAndAxisAngleMembers() {
        let type = ValueType.rotation
        for eulerMember in ["roll", "yaw", "pitch"] {
            let value = Value.object([
                eulerMember: .halfturns(0.25),
                "axis": .vector(.unitY),
                "angle": .halfturns(0.5),
            ])
            XCTAssertFalse(value.isConvertible(to: type), """
            Expected mixed \(eulerMember) and axis/angle to be rejected
            """)
            XCTAssertThrowsError(try value.as(type, in: nil)) { error in
                XCTAssertEqual(error as? RuntimeErrorType, .custom(
                    "Rotation initializer cannot mix roll/yaw/pitch with axis/angle"
                ))
            }
        }
    }

    func testCastAxisAngleWithZeroVectorToRotation() {
        let type = ValueType.rotation
        let value = Value.tuple([0.5, 0, 0, 0])
        XCTAssertFalse(value.isConvertible(to: type))
    }

    func testCastRadiansToRotation() {
        let type = ValueType.rotation
        let value = Value.radians(.pi / 2)
        XCTAssertFalse(value.isConvertible(to: type))
        XCTAssertThrowsError(try evaluate(parse("rotate pi"), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.type, .typeMismatch(
                for: "rotate",
                index: -1,
                expected: "rotation",
                got: "angle in radians"
            ))
        }
    }

    func testCastRadiansInTupleToRotation() {
        let type = ValueType.rotation
        let value = Value.tuple([0, .radians(.pi / 2), 0])
        XCTAssertFalse(value.isConvertible(to: type))
        XCTAssertThrowsError(try evaluate(parse("rotate pi"), delegate: nil)) { error in
            let error = try? XCTUnwrap(error as? RuntimeError)
            XCTAssertEqual(error?.type, .typeMismatch(
                for: "rotate",
                index: -1,
                expected: "rotation",
                got: "angle in radians"
            ))
        }
    }

    func testCastVectorToRotation() {
        let type = ValueType.rotation
        let value = Value.vector([0, 0, 0.5])
        XCTAssertFalse(value.isConvertible(to: type))
    }
}
