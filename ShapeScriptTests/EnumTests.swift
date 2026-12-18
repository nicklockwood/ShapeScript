@testable import ShapeScript
import XCTest

final class EnumTests: XCTestCase {
    func testMembershipUsesEnumEquality() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define finish enum { satin\nmatte }
        define grade enum { satin\ngloss }
        print satin = finish.satin
        print satin in finish.cases
        print finish.satin in finish.cases
        print grade.satin in finish.cases
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, [true, true, true, false])
    }

    func testNamedValuesPrintAndConvertToText() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define missingCode 404
        define httpStatus enum {
            notFound missingCode
            error 500
        }
        define finish enum {
            matte
            satin
        }
        print httpStatus.notFound httpStatus.error.name httpStatus.error.value
        print finish.matte finish.satin.value
        print trim("HTTP " httpStatus.notFound)
        print abs(httpStatus.notFound.value)
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, [404, "error", 500, "matte", "satin", "HTTP 404", 404])
    }

    func testEnumDeclarationRequiresACaseWhenUsedInAnExpression() throws {
        let source = """
        define httpStatus enum { notFound 404 }
        print httpStatus
        """
        XCTAssertThrowsError(try evaluate(parse(source), delegate: nil)) { error in
            let error = error as? RuntimeError
            XCTAssertEqual(error?.message, "Enum 'httpStatus' requires a case name")
            XCTAssertEqual(error?.hint, "Use a qualified case such as 'httpStatus.notFound'.")
            XCTAssertEqual(error.map { String(source[$0.range]) }, "httpStatus")
        }
    }

    func testAutoSuggestsDefaultWhenAvailableInTheEnum() throws {
        for (source, argument) in [
            ("path { fillrule auto }", "auto"),
            ("path { fillrule windingRule.auto }", "auto"),
            (#"path { fillrule "auto" }"#, #""auto""#),
            (#"path { fillrule " AUTO " }"#, #"" AUTO ""#),
            ("wrapmode auto", "auto"),
        ] {
            XCTAssertThrowsError(try evaluate(parse(source), delegate: nil), source) { error in
                let error = error as? RuntimeError
                XCTAssertEqual(error?.hint, "Did you mean 'default'?", source)
                XCTAssertEqual(error.map { String(source[$0.range]) }, argument, source)
            }
        }
    }

    func testAutoDoesNotSuggestDefaultWhenTheEnumHasNoDefaultCase() throws {
        for source in ["text { direction auto }", #"text { direction "auto" }"#] {
            XCTAssertThrowsError(try evaluate(parse(source), delegate: nil), source) { error in
                XCTAssertFalse((error as? RuntimeError)?.suggestions.contains("default") ?? true, source)
            }
        }
    }

    func testEnumStringSuggestionOverridesCanMatchRawValues() throws {
        let source = """
        define profile enum {
            rectangular "square"
            rounded "soft"
        }
        define panel {
            option shape profile.rectangular
        }
        panel { shape "rect" }
        """
        XCTAssertThrowsError(try evaluate(parse(source), delegate: nil)) { error in
            XCTAssertEqual((error as? RuntimeError)?.hint, "Did you mean 'square'?")
        }
    }

    func testEnumDeclarationStoresAnglesAsNumbers() throws {
        let program = try parse("""
        define constants enum {
            angle pi
            count 2
        }
        define rawAngle constants.angle.value
        """)
        let context = EvaluationContext(source: program.source, delegate: nil)
        try program.evaluate(in: context)
        XCTAssertEqual(context.value(for: "rawAngle")?.unwrapped(recursive: true), .number(.pi))
    }

    func testEnumOptionsAcceptColorsByNameOrValue() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define palette enum {
            ocean #00F
            flame #F00
        }
        define swatch {
            option paint palette.ocean
            print paint.name (paint.value = #F00)
        }
        swatch { paint "flame" }
        swatch { paint #F00 }
        swatch { paint "#F00" }
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["flame", true, "flame", true, "flame", true])
    }

    func testEnumOptionsCoerceVectorsAndTuplesFromArrays() throws {
        let program = try parse("""
        define reference cube { size 2 }
        define offsets enum {
            middle reference.bounds.center
            corner reference.bounds.max
        }
        define axes enum {
            horizontal (1 0 0)
            vertical (0 1 0)
        }
        option offset offsets.middle
        option axis axes.horizontal
        print offset.name axis.name offset.value.z axis.value.y
        """)
        let delegate = TestDelegate()
        _ = try evaluate(program, options: ["offset": [1, 1, 1], "axis": [0, 1, 0]], delegate: delegate, cache: nil)
        XCTAssertEqual(delegate.log, ["corner", "vertical", 1, 1])
    }

    func testEnumOptionsMatchListValuesWithoutUnwrappingThem() throws {
        let delegate = TestDelegate()
        let program = try parse("""
        define sizes enum {
            small smallList
            large largeList
        }
        option sizePreset sizes.small
        print sizePreset.name sizePreset.value.count
        """)
        let context = EvaluationContext(source: program.source, delegate: delegate)
        context.define("smallList", as: .constant(.list([1])))
        context.define("largeList", as: .constant(.list([1, 2, 3])))
        try program.evaluate(in: context, options: ["sizePreset": .list([1, 2, 3])])
        XCTAssertEqual(delegate.log, ["large", 3])
    }

    func testEnumCasesCanBeUsedAsBackingValues() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define finish enum {
            matte
            satin
        }
        define production enum {
            draft finish.matte
            final finish.satin
        }
        define describe {
            option preset production.draft
            print preset.name preset.value.name preset
        }
        describe { preset finish.satin }
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["final", "satin", "satin"])
    }

    func testQualifiedCaseCanBeSelectedByAnIndexOrThroughGrouping() throws {
        let delegate = TestDelegate()
        let program = try parse("""
        define finish enum {
            matte
            satin
        }
        define key "satin"
        option surface finish["matte"]
        print surface (finish).matte finish[key]
        """)
        _ = try evaluate(program, options: ["surface": "satin"], delegate: delegate, cache: nil)
        XCTAssertEqual(delegate.log, ["satin", "matte", "satin"])
    }

    func testPrintAndLoopOverEnumCasesInDeclarationOrder() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define httpStatus enum {
            unavailable 503
            error 500
            notFound 404
        }
        print httpStatus.cases
        for status in httpStatus {
            print status.name
        }
        for status in httpStatus step -1 {
            print status
        }
        print verticalAlignment.cases
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, [
            503, 500, 404,
            "unavailable", "error", "notFound",
            404, 500, 503,
            "baseline", "top", "center", "bottom",
        ])
    }

    func testDeclaredCaseCanBeNamedCases() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define example enum {
            zebra
            cases
        }
        print example.cases.name
        for item in example {
            print item
        }
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["cases", "zebra", "cases"])
    }

    func testSharedCaseResolvesIndependentlyInTypedOptions() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define finish enum {
            standard "matte"
        }
        define grade enum {
            standard "A"
        }
        define selection standard
        define label {
            option surface finish.standard
            option rating grade.standard
            print surface rating
        }
        label {
            surface selection
            rating selection
        }
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["matte", "A"])
    }

    func testBlockOptionsCastStringsAndNumbersUsingTheDeclaredEnum() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define httpStatus enum { notFound 404 }
        define surfaceFinish enum { satin "satin finish" }
        define describe {
            option status httpStatus.notFound
            option finish surfaceFinish.satin
            print status.name finish.name
        }
        if true {
            define httpStatus enum { other 404 }
            define rawStatus "4.04e2"
            describe {
                status "notFound"
                finish "satin finish"
            }
            describe {
                status rawStatus
                finish "satin"
            }
            describe {
                status 404
            }
        }
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["notFound", "satin", "notFound", "satin", "notFound", "satin"])
    }

    func testUnmatchedEmptyEnumStringReportsSpecificError() throws {
        let argument = #""""#
        let source = "wrapmode \(argument)"
        XCTAssertThrowsError(try evaluate(parse(source), delegate: nil)) { error in
            let error = error as? RuntimeError
            XCTAssertEqual(error?.message, "TextureWrap value cannot be blank")
            XCTAssertNil(error?.hint)
            XCTAssertEqual(error.map { String(source[$0.range]) }, argument)
        }
    }

    func testEnumStringsCanMatchBlankRawValues() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define finish enum {
            uncoated ""
            blank " "
        }
        define panel {
            option surface finish.uncoated
            print surface.name
        }
        panel { surface "" }
        panel { surface " " }
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["uncoated", "blank"])
    }

    func testMisspelledEnumStringsSuggestCaseNamesAndRawValues() throws {
        for (input, hint) in [
            ("northPnael", "Did you mean 'northPanel'?"),
            ("walnu", "Did you mean 'walnut' or 'wallnut'?"),
        ] {
            let argument = "\"\(input)\""
            let source = """
            define finish enum {
                northPanel "walnut"
                southPanel "wallnut"
            }
            define panel {
                option surface finish.northPanel
            }
            panel { surface \(argument) }
            """
            XCTAssertThrowsError(try evaluate(parse(source), delegate: nil)) { error in
                let error = error as? RuntimeError
                XCTAssertEqual(error?.message, "Unknown finish value '\(input)'")
                XCTAssertEqual(error?.hint, hint)
                XCTAssertEqual(error.map { String(source[$0.range]) }, argument)
            }
        }
    }

    func testMisspelledEnumStringDoesNotSuggestAmbiguousSpellings() throws {
        let source = """
        define finish enum {
            matte "flat"
            satin "matte"
        }
        define panel {
            option surface finish.matte
        }
        panel { surface "matt" }
        """
        XCTAssertThrowsError(try evaluate(parse(source), delegate: nil)) { error in
            let error = error as? RuntimeError
            XCTAssertEqual(error?.message, "Unknown finish value 'matt'")
            XCTAssertEqual(error?.hint, "Expected 'flat' or 'satin'.")
        }
    }

    func testUnmatchedEnumStringListsValidValuesOnlyForShortLists() throws {
        let cases: [(String, String?)] = [
            (#"path { fillrule "xyz" }"#, "Expected 'default', 'evenOdd', or 'nonZero'."),
            (#"wrapmode "xyz""#, nil),
        ]
        for (source, hint) in cases {
            XCTAssertThrowsError(try evaluate(parse(source), delegate: nil), source) { error in
                let error = error as? RuntimeError
                XCTAssertEqual(error?.suggestions, [], source)
                XCTAssertEqual(error?.hint, hint, source)
            }
        }
    }

    func testCastingDetectsNameAndValueCollisionsBetweenDifferentCases() throws {
        let source = """
        define finish enum {
            matte "flat"
            satin "matte"
        }
        define panel {
            option surface finish.matte
            print surface.name
        }
        panel { surface finish.matte }
        panel { surface "satin" }
        panel { surface "matte" }
        """
        let delegate = TestDelegate()
        XCTAssertThrowsError(try evaluate(parse(source), delegate: delegate)) { error in
            let error = error as? RuntimeError
            XCTAssertEqual(error?.message, "'matte' matches multiple cases in enum 'finish'")
            XCTAssertEqual(error?.hint, "Use one of 'finish.matte', 'finish.satin'.")
            XCTAssertEqual(error.map { String(source[$0.range]) }, #""matte""#)
        }
        XCTAssertEqual(delegate.log, ["matte", "satin"])
    }

    func testBlockOptionCastsAgainstAnEnumDeclaredInsideTheBlock() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define panel {
            option missingCode 404
            define status enum {
                ok 200
                notFound missingCode
            }
            option response status.ok
            print response.name response.value
        }
        panel {
            missingCode 405
            response "405"
        }
        panel { response "404" }
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["notFound", 405, "notFound", 404])
    }

    func testCastingAcceptsAStringThatMatchesBothTheNameAndValueOfOneCase() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define finish enum { matte }
        define panel {
            option surface finish.matte
            print surface.name
        }
        panel { surface "matte" }
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["matte"])
    }

    func testExhaustiveEnumSwitchSkipsUnmatchedStringPatterns() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define finish enum { matte }
        switch finish.matte {
        case "other" print "unexpected"
        case "matte" print "matched"
        }
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["matched"])
    }

    func testEmptyTupleSelectsTheNoneCaseInAnEnumOption() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define finish enum {
            matte 1
            none 0
        }
        define empty none
        print (empty = ()) (empty = finish.none)
        define panel {
            option surface finish.matte
            print surface.name surface.value
        }
        panel { surface none }
        panel { surface () }
        panel { surface empty }
        switch finish.none {
            case matte print "matte"
            case none print "matched none"
        }
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, [true, false, "none", 0, "none", 0, "none", 0, "matched none"])
    }

    func testOptionalEnumPreservesTheEmptyTuple() throws {
        let finish = Enum.named("finish", ["matte", "none"])
        let none = try XCTUnwrap(finish.member("none")?.value)
        let optionalType = ValueType.optional(finish.caseType)
        XCTAssertEqual(Value.void.as(optionalType), .void)
        XCTAssertEqual(none.as(optionalType), none)
        XCTAssertNil(Value.void.as(Enum.named("surface", ["matte"]).caseType))
    }

    func testEmptyTupleCastDetectsNameAndRawValueCollisions() throws {
        let program = try parse("""
        define finish enum {
            matte ()
            none ()
        }
        define panel {
            option surface finish.matte
        }
        panel { surface finish.none }
        panel { surface none }
        """)
        XCTAssertThrowsError(try evaluate(program, delegate: nil)) { error in
            let error = error as? RuntimeError
            XCTAssertEqual(error?.message, "'()' matches multiple cases in enum 'finish'")
            XCTAssertEqual(error?.hint, "Use one of 'finish.matte', 'finish.none'.")
        }
    }

    func testCaseResolutionHonorsLexicalShadowingAndNominalTypes() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define finish enum { matte }
        define surface enum { matte }
        define chosen finish.matte
        print (chosen = matte) (chosen = surface.matte) (chosen = "matte")
        if true {
            define matte 10
            print matte finish.matte
        }
        switch chosen {
        case surface.matte
            print "wrong"
        case matte
            print "matched"
        }
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, [true, false, false, 10, "matte", "matched"])
    }

    func testExhaustiveEnumSwitchAcceptsGroupedCasesAndRawValues() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define widths enum {
            narrow 1
            regular 2
            wide 3
        }
        define profile enum { regular }
        for width in widths {
            define category switch width {
            case widths.narrow regular
                "compact"
            case "3"
                "wide"
            }
            print category
        }
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["compact", "compact", "wide"])
    }

    func testEnumSwitchCanProduceInlineValues() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define finish enum {
            matte
            satin
        }
        for selected in finish {
            define label switch selected {
            case matte "flat"
            case satin "smooth"
            }
            print label
        }
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["flat", "smooth"])
    }

    func testNonexhaustiveEnumSwitchFailsBeforeRunningAMatchingCase() throws {
        let source = """
        define finish enum {
            matte
            satin
            gloss
        }
        define other enum { satin }
        switch finish.matte {
        case finish.matte
            print "matched"
        case other.satin
            print "wrong enum"
        }
        """
        let delegate = TestDelegate()
        XCTAssertThrowsError(try evaluate(parse(source), delegate: delegate)) { error in
            let error = error as? RuntimeError
            XCTAssertEqual(error?.message, "Switch over enum 'finish' is not exhaustive")
            XCTAssertEqual(error?.hint, "Add cases for 'finish.satin' and 'finish.gloss', or add an 'else' clause.")
            XCTAssertEqual(error.map { String(source[$0.range]) }, "finish.matte")
        }
        XCTAssertTrue(delegate.log.isEmpty)
    }

    func testNonexhaustiveEnumSwitchHintForOneMissingCase() throws {
        let program = try parse("""
        define axis enum {
            x
            y
        }
        switch axis.x {
        case axis.x
        }
        """)
        XCTAssertThrowsError(try evaluate(program, delegate: nil)) { error in
            XCTAssertEqual((error as? RuntimeError)?.hint, "Add a case for 'axis.y', or add an 'else' clause.")
        }
    }

    func testEnumSwitchWithElseHandlesMissingCases() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define finish enum {
            matte
            satin
        }
        for selected in finish {
            switch selected {
            case matte
                print "matte"
            else
                print "fallback"
            }
        }
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["matte", "fallback"])
    }

    func testBareCaseCapturesCandidatesFromItsDefinitionScope() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define finish enum { standard "matte" }
        define selection standard
        define grade enum { standard "A" }
        print selection
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["matte"])
    }

    func testImportedDefinitionKeepsItsCaseCandidates() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try """
        define finish enum { standard "matte" }
        define selection standard
        """.write(to: directory.appendingPathComponent("defaults.shape"), atomically: true, encoding: .utf8)
        let delegate = TestDelegate(directory: directory)
        let program = try parse("""
        import "defaults.shape"
        define grade enum { standard "A" }
        print selection
        """, at: directory.appendingPathComponent("test.shape"))
        _ = try evaluate(program, delegate: delegate)
        XCTAssertEqual(delegate.log, ["matte"])
    }

    func testAmbiguousCasesCanPrintWhenTheirDisplayValuesAgree() throws {
        let delegate = TestDelegate()
        _ = try evaluate(parse("""
        define firstMode enum { shared 12 }
        define secondMode enum { shared "12" }
        print shared shared.name trim("Shared " shared)
        """), delegate: delegate)
        XCTAssertEqual(delegate.log, ["12", "shared", "Shared 12"])
    }

    func testAmbiguousDisplayValuesSuggestQualifiedCases() throws {
        let source = """
        define finish enum { standard "matte" }
        define grade enum { standard "A" }
        print standard
        """
        XCTAssertThrowsError(try evaluate(parse(source), delegate: nil)) { error in
            let error = error as? RuntimeError
            XCTAssertEqual(error?.message, "Enum case 'standard' is ambiguous")
            XCTAssertEqual(error?.hint, "Use one of 'finish.standard', 'grade.standard'.")
        }
    }

    func testEnumCaseDoesNotConvertToItsNumericValue() throws {
        XCTAssertThrowsError(try evaluate(parse("""
        define httpStatus enum { error 500 }
        print abs(httpStatus.error)
        """), delegate: nil)) { error in
            XCTAssertEqual((error as? RuntimeError)?.message, "Type mismatch")
        }
    }

    func testTopLevelEnumOptionAcceptsAQualifiedOverride() throws {
        let program = try parse("""
        define finish enum {
            matte
            satin
        }
        option surface finish.matte
        print surface
        """)
        let delegate = TestDelegate()
        _ = try evaluate(program, options: ["surface": "finish.satin"], delegate: delegate, cache: nil)
        XCTAssertEqual(delegate.log, ["satin"])
    }

    func testTopLevelEnumOptionSuggestsACloseMatchForATypo() throws {
        let program = try parse("option surface verticalAlignment.center")
        XCTAssertThrowsError(try evaluate(
            program,
            options: ["surface": "cneter"],
            delegate: nil,
            cache: nil
        )) { error in
            let error = error as? RuntimeError
            XCTAssertEqual(error?.message, "Unknown verticalAlignment value 'cneter'")
            XCTAssertEqual(error?.hint, "Did you mean 'center'?")
            XCTAssertEqual(error.map { String(program.source[$0.range]) }, "surface")
        }
    }

    func testTopLevelEnumOptionAcceptsNamesAndRawValues() throws {
        let program = try parse("""
        define httpStatus enum {
            notFound 404
            error 500
        }
        option status httpStatus.error
        print status.name
        """)
        for input: Any in ["notFound", "404", 404] {
            let delegate = TestDelegate()
            _ = try evaluate(program, options: ["status": input], delegate: delegate, cache: nil)
            XCTAssertEqual(delegate.log, ["notFound"])
        }
    }

    func testDuplicateAndInvalidEnumDeclarationsHighlightTheCase() throws {
        XCTAssertThrowsError(try parse("""
        define finish enum {
            matte
            matte
        }
        """)) { error in
            XCTAssertEqual((error as? ParserError)?.message, "Duplicate enum case 'matte'")
        }
        let source = """
        define finish enum {
            matte "matte"
            satin 2
        }
        """
        XCTAssertThrowsError(try evaluate(parse(source), delegate: nil)) { error in
            let error = error as? RuntimeError
            XCTAssertEqual(error?.message, "Enum case values must all be of the same type")
            XCTAssertEqual(error.map { String(source[$0.range]) }, "2")
        }
    }
}
