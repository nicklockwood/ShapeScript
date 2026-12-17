//
//  Interpreter.swift
//  ShapeScript
//
//  Created by Nick Lockwood on 26/09/2018.
//  Copyright © 2018 Nick Lockwood. All rights reserved.
//

import Euclid
import Foundation

// MARK: Public interface

public let version: SemanticVersion = "1.12.9"

public func evaluate(
    _ program: Program,
    preview: Bool = false,
    options: [String: Any] = [:],
    delegate: EvaluationDelegate?,
    cache: GeometryCache? = GeometryCache(),
    progress: EvaluationProgress? = nil
) throws -> Scene {
    let (scene, error) = _evaluate(
        program,
        preview: preview,
        options: options,
        delegate: delegate,
        cache: cache,
        progress: progress,
        isCancelled: { false }
    )
    if let error {
        throw error
    }
    return scene
}

public func evaluate(
    _ program: Program,
    preview: Bool = false,
    options: [String: Any] = [:],
    delegate: EvaluationDelegate?,
    cache: GeometryCache? = GeometryCache(),
    isCancelled: @escaping CancellationHandler
) throws -> Scene {
    let (scene, error) = _evaluate(
        program,
        preview: preview,
        options: options,
        delegate: delegate,
        cache: cache,
        progress: nil,
        isCancelled: isCancelled
    )
    if let error {
        throw error
    }
    return scene
}

@_disfavoredOverload
public func evaluate(
    _ program: Program,
    preview: Bool = false,
    options: [String: Any] = [:],
    delegate: EvaluationDelegate?,
    cache: GeometryCache?,
    progress: EvaluationProgress
) -> (Scene, Error?) {
    _evaluate(
        program,
        preview: preview,
        options: options,
        delegate: delegate,
        cache: cache,
        progress: progress,
        isCancelled: { false }
    )
}

@_disfavoredOverload
public func evaluate(
    _ program: Program,
    preview: Bool = false,
    options: [String: Any] = [:],
    delegate: EvaluationDelegate?,
    cache: GeometryCache?,
    isCancelled: @escaping CancellationHandler
) -> (Scene, Error?) {
    _evaluate(
        program,
        preview: preview,
        options: options,
        delegate: delegate,
        cache: cache,
        progress: nil,
        isCancelled: isCancelled
    )
}

public enum RuntimeErrorType: Error, Equatable {
    case unknownSymbol(String, options: [String])
    case unknownMember(String, of: String, options: [String])
    case invalidIndex(Double, range: Range<Int>)
    case unknownColor(String, options: [String])
    case unknownEnumValue(String, of: String, options: [String])
    case unknownFont(String, options: [String])
    case typeMismatch(for: String, index: Int = -1, expected: String, got: String)
    case forwardReference(String)
    case unexpectedArgument(for: String, max: Int)
    case missingArgument(for: String, index: Int = 0, type: String)
    case unusedValue(type: String)
    case assertionFailure(String)
    case custom(String, hint: String? = nil)
    case fileNotFound(for: String, at: URL?)
    case fileTimedOut(for: String, at: URL)
    case fileAccessRestricted(for: String, at: URL)
    case fileTypeMismatch(for: String, at: URL, expected: String?)
    case fileParsingError(for: String, at: URL, message: String)
    case circularImport(for: URL)
    indirect case importError(ProgramError, for: URL?, in: String)
}

public struct RuntimeError: Error, Equatable {
    public let type: RuntimeErrorType
    public let range: SourceRange

    public init(_ type: RuntimeErrorType, at range: SourceRange) {
        self.type = type
        self.range = range
    }
}

public extension RuntimeErrorType {
    var message: String {
        switch self {
        case let .unknownSymbol(name, _):
            if Keyword(rawValue: name) == nil, Symbols.all[name] == nil, name != "option" {
                return "Unknown symbol '\(name)'"
            }
            return "Unexpected symbol '\(name)'"
        case let .unknownMember(name, type, _):
            return "Member '\(name)' not found in \(type)"
        case let .invalidIndex(index, _):
            return "Index \(index.logDescription) out of bounds"
        case let .unknownColor(name, _):
            return name.isEmpty ? "Color name cannot be blank" : "Unknown color '\(name)'"
        case let .unknownEnumValue(value, name, _):
            return value.isEmpty ? "Enum value cannot be blank" : "Unknown value '\(value)' for enum '\(name)'"
        case let .unknownFont(name, _):
            return name.isEmpty ? "Font name cannot be blank" : "Unknown font '\(name)'"
        case .typeMismatch:
            return "Type mismatch"
        case .forwardReference:
            return "Forward reference"
        case .unexpectedArgument:
            return "Unexpected argument"
        case .missingArgument:
            return "Missing argument"
        case .unusedValue:
            return "Unused value"
        case .assertionFailure:
            return "Assertion failure"
        case let .custom(message, _):
            return message
        case let .fileNotFound(for: name, _):
            guard !name.isEmpty else {
                return "Empty file name"
            }
            return "File '\(name)' not found"
        case let .fileTimedOut(for: name, _):
            return "File '\(name)' timed out"
        case let .fileAccessRestricted(for: name, _):
            return "Unable to access file '\(name)'"
        case let .fileParsingError(for: name, _, _),
             let .fileTypeMismatch(for: name, _, _):
            return "Unable to open file '\(name)'"
        case .circularImport:
            return "Circular import"
        case let .importError(error, for: url, _):
            if case let .runtimeError(error) = error, case .importError = error.type {
                return error.message
            }
            let name = url.map { " '\($0.displayName)'" } ?? ""
            let error = error.range.map { _ in ": \(error.message)" } ?? ""
            return "Error in imported file\(name)\(error)"
        }
    }

    var suggestions: [String] {
        switch self {
        case let .unknownSymbol(name, options), let .unknownMember(name, _, options):
            if let alternative = Self.suggestedAlternative(for: name, where: {
                options.contains($0) || Keyword(rawValue: $0) != nil
            }) { return [alternative] }
            if Symbols.all[name] != nil { return [] }
            let ordinals = !name.isOrdinal && options.contains { $0.isOrdinal } ? String.ordinals : []
            return name.bestMatches(in: options + ordinals)
        case let .unknownEnumValue(name, _, options):
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if let alternative = Self.suggestedAlternative(for: name, where: options.contains) {
                return [alternative]
            }
            return name.bestMatches(in: options)
        case let .unknownColor(name, options), let .unknownFont(name, options):
            return name.trimmingCharacters(in: .whitespacesAndNewlines).bestMatches(in: options)
        case .typeMismatch,
             .forwardReference,
             .unexpectedArgument,
             .missingArgument,
             .invalidIndex,
             .unusedValue,
             .assertionFailure,
             .custom,
             .fileNotFound,
             .fileTimedOut,
             .fileAccessRestricted,
             .fileTypeMismatch,
             .fileParsingError,
             .circularImport,
             .importError:
            return []
        }
    }

    var hint: String? {
        func nthArgument(_ index: Int) -> String {
            switch index {
            case 0 ..< String.ordinals.count:
                "\(String.ordinals[index]) argument"
            default:
                "argument"
            }
        }
        func theSymbol(_ name: String) -> String {
            if name.components(separatedBy: " ").count == 2 {
                return "The \(name)"
            } else if name.isEmpty {
                return "Symbol"
            } else if let symbol = Symbols.all[name] {
                return "The '\(name)' \(symbol.getter.errorDescription)"
            }
            return "The '\(name)' symbol"
        }
        func formatMessage(_ message: String) -> String? {
            guard let last = message.last else {
                return nil
            }
            if ".?!".contains(last) {
                return message
            }
            return "\(message)."
        }
        switch self {
        case let .unknownSymbol(name, _):
            var hint = ""
            if let symbol = Symbols.all[name] {
                hint = "The '\(name)' \(symbol.getter.errorDescription) is not available in this context."
            } else if Keyword(rawValue: name) != nil || name == "option" {
                hint = "The '\(name)' command is not available in this context."
            }
            if let suggestionHint = suggestions.suggestionHint {
                hint += (hint.isEmpty ? "" : " ") + suggestionHint
            }
            return hint
        case let .unknownMember(name, of: _, options: options):
            if let index = name.ordinalIndex, index > 0 {
                for i in (0 ..< index).reversed() where options.contains(String.ordinals[i]) {
                    guard String.ordinals(upTo: i).allSatisfy(options.contains) else {
                        break
                    }
                    return "Valid range is 'first' to '\(String.ordinals[i])'."
                }
            }
            return suggestions.suggestionHint
        case let .invalidIndex(_, range: range):
            return range.upperBound == 0 ?
                "Tuple is empty." :
                "Valid range is \(range.lowerBound) to \(range.upperBound - 1)."
        case let .unknownEnumValue(_, _, options), let .unknownColor(_, options), let .unknownFont(_, options):
            let expected = (1 ... 3).contains(options.count) ? options.sorted().quotedAlternatives : nil
            return suggestions.suggestionHint ?? expected.map { "Expected \($0)." }
        case let .typeMismatch(for: name, index: i, expected: type, got: got):
            let description: String = if InfixOperator(rawValue: name) != nil, (0 ... 1).contains(i) {
                "\(i == 0 ? "left" : "right") operand for '\(name)'"
            } else if !["if condition", "loop bounds"].contains(name) {
                "\(nthArgument(i)) for '\(name)'"
            } else {
                name
            }
            let got = got.contains(",") ? got : aOrAn(got)
            return "The \(description) should be \(aOrAn(type)), not \(got)."
        case let .forwardReference(name):
            return "The symbol '\(name)' was used before it was defined."
        case let .unexpectedArgument(for: name, max: max):
            if max == 0 {
                return "\(theSymbol(name)) does not expect any arguments."
            } else if max == 1 {
                return "\(theSymbol(name)) expects only a single argument."
            } else {
                return "\(theSymbol(name)) expects a maximum of \(max) arguments."
            }
        case let .missingArgument(for: name, index: i, type: type):
            let type = (type == ValueType.any.errorDescription) ? "" : " of type \(type)"
            return "\(theSymbol(name)) expects \(aOrAn(nthArgument(i > 0 ? i : -1)))\(type)."
        case let .unusedValue(type: type):
            return "\(aOrAn(type, capitalized: true)) value was not expected in this context."
        case let .assertionFailure(message):
            return formatMessage(message)
        case let .custom(_, hint):
            return hint.flatMap(formatMessage)
        case let .fileNotFound(for: name, at: url):
            guard let url else {
                return nil
            }
            if name == url.path {
                return "Check that the file exists and is located here."
            }
            return "ShapeScript expected to find the file at '\(url.path)'."
                + " Check that it exists and is located here."
        case let .fileTimedOut(for: _, at: url):
            return "ShapeScript was unable to download the file at '\(url.path)'."
                + " Check your network settings."
        case let .fileAccessRestricted(for: _, at: url):
            return "ShapeScript cannot read the file due to \(Self.osName) security restrictions."
                + " Please open the directory at '\(url.path)' to grant access."
        case let .fileParsingError(for: _, at: _, message: message):
            return formatMessage(message)
        case let .fileTypeMismatch(for: _, at: url, expected: type):
            guard let type else {
                return "The type of file at '\(url.path)' is not supported."
            }
            return "The file at '\(url.path)' is not \(aOrAn(type)) file."
        case .circularImport:
            return "Files cannot import themselves."
        case let .importError(error, for: _, in: _):
            if error.range == nil {
                return error.message
            }
            return error.hint
        }
    }
}

public extension RuntimeError {
    var message: String { type.message }
    var suggestions: [String] { type.suggestions }
    var hint: String? { type.hint }

    @available(*, deprecated, message: "Use suggestions instead")
    var suggestion: String? { type.suggestions.first }

    var accessErrorURL: URL? {
        switch type {
        case let .fileAccessRestricted(for: _, at: url):
            url
        case let .importError(error, _, _):
            error.accessErrorURL
        case .typeMismatch,
             .forwardReference,
             .unexpectedArgument,
             .missingArgument,
             .unusedValue,
             .assertionFailure,
             .custom,
             .fileNotFound,
             .fileTimedOut,
             .fileTypeMismatch,
             .fileParsingError,
             .circularImport,
             .unknownSymbol,
             .unknownMember,
             .invalidIndex,
             .unknownColor,
             .unknownEnumValue,
             .unknownFont:
            nil
        }
    }

    static func wrap<T>(_ fn: @autoclosure () throws -> T, at range: SourceRange) throws -> T {
        do {
            return try fn()
        } catch let error as RuntimeErrorType {
            throw RuntimeError(error, at: range)
        }
    }
}

// MARK: Implementation

private func validateLightCount(in scene: Scene, source: String) throws {
    let maxLights = 8
    let nonAmbientLights = scene.lights.filter { $0.light?.isAmbient == false }
    if nonAmbientLights.count > maxLights {
        throw RuntimeError(
            .custom("""
            There is a maximum of \(maxLights) non-ambient lights per scene. \
            This scene has \(nonAmbientLights.count) lights
            """),
            at: nonAmbientLights[maxLights].sourceLocation?
                .range(in: source) ?? source.startIndex ..< source.startIndex
        )
    }
}

struct EvaluationCancelled: Error {}

private func _evaluate(
    _ program: Program,
    preview: Bool,
    options: [String: Any],
    delegate: EvaluationDelegate?,
    cache: GeometryCache?,
    progress: EvaluationProgress?,
    isCancelled: @escaping CancellationHandler
) -> (Scene, Error?) {
    progress?.beginTracking(program: program, isCancelled: isCancelled)
    defer { progress?.endTracking() }
    let scriptOptions: [String: Value]
    do {
        scriptOptions = try options.mapValues(Value.init(scriptOption:))
    } catch {
        if progress?.isCancelled == false {
            progress?.finish()
        }
        return (Scene(background: .color(.clear), children: [], cache: cache), error)
    }
    let isCancelled = progress.map { progress in
        { @Sendable in progress.isCancelled }
    } ?? isCancelled
    let context = EvaluationContext(
        source: program.source,
        fileURL: program.fileURL,
        preview: preview,
        delegate: delegate,
        evaluationProgress: progress,
        geometryCache: cache,
        isCancelled: isCancelled
    )
    let result = Result { try program.evaluate(in: context, options: scriptOptions) }
    progress?.completeUnit()
    if progress?.isCancelled == false {
        progress?.finish()
    }
    var scene = Scene(
        background: context.background ?? .color(.clear),
        children: context.state.children.compactMap { $0.value as? Geometry },
        cache: cache,
        warnings: context.warnings
    )
    switch result {
    case .success:
        do {
            try validateLightCount(in: scene, source: program.source)
            if preview, program.usesSymbol("preview") {
                let silentDelegate = delegate.map(SilentDelegate.init)
                let (exportScene, exportError) = _evaluate(
                    program,
                    preview: false,
                    options: options,
                    delegate: silentDelegate,
                    cache: cache,
                    progress: nil,
                    isCancelled: isCancelled
                )
                if let exportError {
                    return (scene, exportError)
                }
                let warnings = exportScene.warnings.filter { !scene.warnings.contains($0) }
                if !warnings.isEmpty {
                    scene = Scene(
                        background: scene.background, children: scene.children,
                        cache: cache, warnings: scene.warnings + warnings
                    )
                }
            }
            return (scene, nil)
        } catch {
            return (scene, error)
        }
    case let .failure(error):
        return (scene, error)
    }
}

final class UserFunction: @unchecked Sendable {
    let names: [Identifier]
    let block: Block
    let declarationContext: EvaluationContext
    private let source: String
    private let baseURL: URL?

    init(names: [Identifier], block: Block, declarationContext: EvaluationContext) {
        self.names = names
        self.block = block
        self.declarationContext = declarationContext
        self.source = declarationContext.source
        self.baseURL = declarationContext.state.baseURL
    }

    func evaluate(with argument: Value, in context: EvaluationContext) throws -> Value {
        do {
            let oldState = FunctionContextState(
                children: context.state.children,
                childTypes: context.state.childTypes,
                userSymbols: context.userSymbols,
                source: context.source,
                baseURL: context.state.baseURL
            )
            context.state.children = []
            context.state.childTypes = .any
            context.source = source
            context.state.baseURL = baseURL
            context.userSymbols = declarationContext.userSymbols
            defer {
                context.state.children = oldState.children
                context.state.childTypes = oldState.childTypes
                context.source = oldState.source
                context.state.baseURL = oldState.baseURL
                context.userSymbols = oldState.userSymbols
            }
            let values = [argument].flattened(recursive: false)
            assert(values.count == names.count)
            for (identifier, value) in zip(names, values) {
                context.define(identifier.name, as: .constant(value))
            }
            try block.evaluate(in: context)
            return .pretransformed(context.state.children)
        } catch let request as CallRequest {
            throw request
        } catch {
            if baseURL == context.state.baseURL {
                throw error
            }
            throw RuntimeErrorType.importError(
                ProgramError(error),
                for: baseURL,
                in: source
            )
        }
    }
}

final class UserBlock: @unchecked Sendable {
    let block: Block
    let source: String
    let sourceIndex: String.Index?
    let baseURL: URL?
    let symbols: Symbols
    let returnType: ValueType
    let deferredOptions: Set<String>
    let declarationContext: EvaluationContext

    init(
        block: Block,
        source: String,
        sourceIndex: String.Index?,
        baseURL: URL?,
        symbols: Symbols,
        returnType: ValueType,
        deferredOptions: Set<String>,
        declarationContext: EvaluationContext
    ) {
        self.block = block
        self.source = source
        self.sourceIndex = sourceIndex
        self.baseURL = baseURL
        self.symbols = symbols
        self.returnType = returnType
        self.deferredOptions = deferredOptions
        self.declarationContext = declarationContext
    }

    func evaluate(with state: BlockState, from callerURL: URL?) throws -> Value {
        do {
            let context = declarationContext.pushDefinition(symbols: symbols)
            context.apply(state)
            context.state.baseURL = baseURL
            context.source = source
            context.sourceIndex = sourceIndex
            block.statements.gatherDefinitions(in: context)
            for statement in block.statements {
                if case let .option(name, _) = statement.type {
                    try statement.evaluateOptionDefault(
                        in: context, validateOverride: deferredOptions.contains(name.name)
                    )
                } else {
                    try statement.evaluate(in: context)
                }
            }
            let children = context.state.name.isEmpty ?
                context.state.children.unwrapped(recursive: true) :
                context.state.children.flattened(recursive: true)
            let flattenedChildren = children.flattened(recursive: true)
            // Mesh outputs form a single CSG operand, including those returned in lists.
            // Keep collection semantics for paths and values that are not geometry.
            let shouldGroupGeometry = flattenedChildren.contains(where: {
                if case let .mesh(geometry) = $0.unpretransformed() {
                    return !geometry.isPath
                }
                return false
            }) && flattenedChildren.allSatisfy { $0.isConvertible(to: .mesh) }
            if children.count == 1, flattenedChildren.count <= 1 || !shouldGroupGeometry {
                func transform(_ child: Value) -> Value {
                    switch child.unpretransformed() {
                    case let .list(values):
                        return .list(values.map(transform))
                    case .point:
                        return child.transformed(by: context.state.transform)
                    case let .path(path):
                        guard context.state.name.isEmpty else {
                            return .mesh(Geometry(
                                type: .path(path),
                                name: context.state.name,
                                transform: context.state.transform,
                                material: .default,
                                smoothing: nil,
                                children: [],
                                sourceLocation: context.sourceLocation,
                                cache: context.geometryCache
                            ))
                        }
                        return .path(path.transformed(by: context.state.transform))
                    case let .mesh(geometry):
                        // TODO: why not just use `geometry.transformed(by: context.state.transform)`?
                        // TODO: why `context.sourceLocation` and not `geometry.sourceLocation`?
                        return .mesh(Geometry(
                            type: geometry.type,
                            name: context.state.name.isEmpty ? geometry.name : context.state.name,
                            transform: geometry.transform * context.state.transform,
                            material: geometry.material,
                            smoothing: geometry.smoothing,
                            children: geometry.children,
                            sourceLocation: context.sourceLocation,
                            debug: geometry.debug,
                            isFocused: geometry.isFocused,
                            isHidden: geometry.isHidden,
                            cache: context.geometryCache
                        ))
                    case let .polygon(polygon):
                        return .polygon(polygon.transformed(by: context.state.transform))
                    case .objectEntry:
                        return child.transformed(by: context.state.transform)
                    case let value:
                        return value
                    }
                }
                return transform(children[0])
            }
            if context.state.name.isEmpty, !shouldGroupGeometry {
                return .tuple(children.map {
                    switch $0.unwrapped(recursive: true).unpretransformed() {
                    case let .path(path):
                        .path(path.transformed(by: context.state.transform))
                    case let .mesh(geometry):
                        .mesh(geometry.transformed(by: context.state.transform))
                    case let .polygon(polygon):
                        .polygon(polygon.transformed(by: context.state.transform))
                    case let .list(values):
                        .list(values.map { $0.transformed(by: context.state.transform) })
                    case .objectEntry:
                        $0.transformed(by: context.state.transform)
                    case .color, .texture, .material, .boolean, .number, .radians,
                         .halfturns, .vector, .size, .rotation, .string, .font, .text,
                         .point, .tuple, .range, .bounds, .object, .pretransformed, .enumCase:
                        $0
                    }
                })
            }
            return try .mesh(Geometry(
                type: .group,
                name: context.state.name,
                transform: context.state.transform,
                material: .default,
                smoothing: context.state.smoothing,
                children: flattenedChildren.map {
                    switch $0.unpretransformed() {
                    case let .path(path):
                        Geometry(
                            type: .path(path),
                            name: nil,
                            transform: .identity,
                            material: .default,
                            smoothing: nil,
                            children: [],
                            sourceLocation: context.sourceLocation,
                            cache: context.geometryCache
                        )
                    case let .mesh(geometry):
                        geometry
                    case .color, .texture, .material, .boolean, .number, .radians,
                         .halfturns, .vector, .size, .rotation, .string, .font, .text,
                         .polygon, .point, .tuple, .range, .bounds, .object, .pretransformed, .list,
                         .objectEntry, .enumCase:
                        throw RuntimeErrorType.custom(
                            "Blocks that return \(aOrAn($0.errorDescription)) " +
                                "value cannot be assigned a name"
                        )
                    }
                },
                sourceLocation: context.sourceLocation,
                cache: context.geometryCache
            ))
        } catch let request as CallRequest {
            throw request
        } catch var error {
            if let e = error as? RuntimeError,
               case let .unknownSymbol(name, options: options) = e.type
            {
                // TODO: find a less hacky way to limit the scope of option keyword
                error = RuntimeError(
                    .unknownSymbol(name, options: options + ["option"]),
                    at: e.range
                )
            }
            if baseURL == callerURL {
                throw error
            }
            throw RuntimeErrorType.importError(ProgramError(error), for: baseURL, in: source)
        }
    }
}

enum Call {
    case function(UserFunction, Value)
    case block(UserBlock, BlockState)
}

extension Call: Equatable {
    static func == (lhs: Call, rhs: Call) -> Bool {
        switch (lhs, rhs) {
        case let (.function(lhsFunction, lhsArgument), .function(rhsFunction, rhsArgument)):
            lhsFunction === rhsFunction && lhsArgument == rhsArgument
        case let (.block(lhsBlock, lhsArgument), .block(rhsBlock, rhsArgument)):
            lhsBlock === rhsBlock && lhsArgument == rhsArgument
        case (.function, .block), (.block, .function):
            false
        }
    }

    func isRecursive(in activeCalls: [Call]) -> Bool {
        activeCalls.contains {
            switch (self, $0) {
            case let (.function(lhs, _), .function(rhs, _)):
                lhs === rhs
            case let (.block(lhs, _), .block(rhs, _)):
                lhs === rhs
            case (.function, .block), (.block, .function):
                false
            }
        }
    }

    func evaluate(in context: EvaluationContext) throws -> Value {
        if context.callState.depth > 0 {
            if let i = context.callState.results.lastIndex(where: { $0.call == self }) {
                return context.callState.results.remove(at: i).value
            }
            if !isRecursive(in: context.callState.active) {
                context.callState.active.append(self)
                defer { context.callState.active.removeLast() }
                return switch self {
                case let .function(function, argument):
                    try function.evaluate(with: argument, in: context)
                case let .block(block, argument):
                    try block.evaluate(with: argument, from: context.state.baseURL)
                }
            }
            throw CallRequest(call: self, range: context.callState.range)
        }

        context.callState.depth += 1
        defer {
            context.callState.depth -= 1
            context.callState.results.removeAll()
            context.callState.active.removeAll()
        }

        var frames = [CallFrame(call: self, results: [])]
        while let last = frames.indices.last {
            context.callState.results = frames[last].results
            do {
                let call = frames[last].call
                let oldActive = context.callState.active
                context.callState.active = frames.map(\.call)
                defer { context.callState.active = oldActive }
                let value = switch call {
                case let .function(function, argument):
                    try function.evaluate(with: argument, in: context)
                case let .block(block, argument):
                    try block.evaluate(with: argument, from: context.state.baseURL)
                }
                frames.removeLast()
                if let parent = frames.indices.last {
                    frames[parent].results = context.callState.results
                    frames[parent].results.append(CallResult(call: call, value: value))
                } else {
                    return value
                }
            } catch let request as CallRequest {
                guard frames.count < maxCallDepth else {
                    throw RuntimeError(
                        .custom("Too much recursion"),
                        at: request.range ?? context.source.startIndex ..< context.source.startIndex
                    )
                }
                frames[last].results = context.callState.results
                frames.append(CallFrame(call: request.call, results: []))
            }
        }
        return .void
    }
}

struct CallResult {
    let call: Call
    let value: Value
}

private struct CallRequest: Error {
    let call: Call
    let range: SourceRange?
}

private struct CallFrame {
    let call: Call
    var results: [CallResult]
}

private struct FunctionContextState {
    let children: [Value]
    let childTypes: ValueType
    let userSymbols: Symbols
    let source: String
    let baseURL: URL?
}

private let maxCallDepth = 1024

private func aOrAn(_ string: String, capitalized: Bool = false) -> String {
    guard let first = string.first else {
        return capitalized ? "An" : "an"
    }
    let beginsWithVowel = "AEIOUaeiou".contains(first)
    let prefix = beginsWithVowel ? "an" : "a"
    return "\(capitalized ? prefix.capitalized : prefix) \(string)"
}

extension RuntimeErrorType {
    static let nonFiniteValue = RuntimeErrorType.custom("Values must be finite")
    static let zeroAxisVector = RuntimeErrorType.custom("Axis vector must be nonzero")

    static func unexpectedChild(ofType type: String, in name: String) -> RuntimeErrorType {
        .custom("Unexpected child of type \(type) in \(name)")
    }

    static func typeMismatch(
        for name: String,
        index: Int = -1,
        expected: ValueType,
        got: ValueType
    ) -> RuntimeErrorType {
        let typeDescription: String = switch expected {
        case let .list(type):
            type.errorDescription
        case let .tuple(types) where !types.isEmpty:
            types[0].errorDescription
        default:
            expected.errorDescription
        }
        return typeMismatch(
            for: name,
            index: index,
            expected: typeDescription,
            got: got.errorDescription
        )
    }

    static func missingArgument(
        for name: String,
        index: Int = 0,
        type: ValueType
    ) -> RuntimeErrorType {
        let typeDescription: String = switch type {
        case let .list(type):
            type.errorDescription
        case let .tuple(types) where !types.isEmpty:
            types[0].errorDescription
        default:
            type.errorDescription
        }
        return missingArgument(for: name, index: index, type: typeDescription)
    }

    static func unusedValue(type: ValueType) -> RuntimeErrorType {
        switch type {
        case let .list(type):
            unusedValue(type: type)
        default:
            unusedValue(type: type.errorDescription)
        }
    }

    static func unknownMember(_ name: String, of value: Value) -> RuntimeErrorType {
        let value = value.unwrapped(recursive: true)
        assert(
            !value.members.contains(name),
            "\(value.errorDescription) should have member '\(name)'"
        )
        return unknownMember(name, of: value.errorDescription, options: value.members)
    }

    static func fileError(_ error: Error, for path: String, at url: URL) -> RuntimeErrorType {
        if let error = error as? RuntimeErrorType { return error }
        var error = error
        while let nsError = error as NSError? {
            if nsError.domain == NSCocoaErrorDomain, nsError.code == CocoaError.fileReadCorruptFile.rawValue {
                return .fileParsingError(
                    for: path, at: url,
                    message: "The file format is unsupported, or the file contains invalid 3D model data."
                )
            }
            #if !os(Linux)
            let underlyingError = nsError.underlyingErrors.first
                ?? nsError.userInfo[NSUnderlyingErrorKey] as? Error
            #else
            let underlyingError = nsError.userInfo[NSUnderlyingErrorKey] as? Error
            #endif
            if let underlyingError {
                error = underlyingError
            } else {
                break
            }
        }
        return RuntimeErrorType.fileParsingError(
            for: path, at: url, message: error.localizedDescription
        )
    }
}

private extension RuntimeErrorType {
    static func suggestedAlternative(for name: String, where isAvailable: (String) -> Bool) -> String? {
        alternatives[name.lowercased()]?.first(where: isAvailable)
    }

    static let alternatives: [String: [String]] = [
        "box": ["cube"],
        "rect": ["square"],
        "rectangle": ["square"],
        "triangle": ["polygon"],
        "ellipse": ["circle"],
        "elipse": ["circle"],
        "disc": ["circle"],
        "disk": ["circle"],
        "squircle": ["roundrect"],
        "roundedrect": ["roundrect"],
        "roundedrectangle": ["roundrect"],
        "ngon": ["polygon"],
        "regularpolygon": ["polygon"],
        "ortho": ["orthographic"],
        "rotate": ["orientation"],
        "rotation": ["orientation"],
        "orientation": ["rotate"],
        "translate": ["position"],
        "translation": ["position"],
        "location": ["position"],
        "origin": ["position"],
        "position": ["translate", "center"],
        "center": ["position", "bounds"],
        "faces": ["polygons"],
        "vertices": ["points"],
        "vertex": ["point"],
        "scale": ["size"],
        "size": ["scale", "bounds"],
        "dimensions": ["size"],
        "width": ["size", "bounds"],
        "height": ["size", "bounds"],
        "depth": ["size", "bounds"],
        "length": ["count", "size"],
        "magnitude": ["length"],
        "norm": ["length"],
        "radius": ["size"],
        "sine": ["sin"],
        "cosine": ["cos"],
        "x": ["position", "center"],
        "y": ["position", "center"],
        "z": ["position", "center"],
        "option": ["define"],
        "subtract": ["difference"],
        "subtraction": ["difference"],
        "intersect": ["intersection"],
        "exclusiveor": ["xor"],
        "sweep": ["extrude"],
        "align": ["alignment"],
        "head": ["first"],
        "tail": ["last", "allButFirst"],
        "rest": ["allButFirst"],
        "bezier": ["curve"],
        "srand": ["seed"],
        "srnd": ["seed"],
        "rands": ["rnd", "seed"],
        "rand": ["rnd"],
        "random": ["rnd"],
        "noise": ["rnd"],
        "signum": ["sign"],
        "echo": ["print"],
        "resolution": ["detail"],
        "segments": ["detail"],
        "subdivisions": ["detail"],
        "wrap": ["wrapwidth"],
        "wrapwidth": ["wrapwidth"],
        "linespacing": ["linespacing"],
        "letterspacing": ["letterspacing"],
        "leading": ["linespacing"],
        "elif": ["else if"],
        "elsif": ["else if"],
        "elseif": ["else if"],
        "default": ["else"],
        "auto": ["default"],
        "metalness": ["metallicity"],
        "metallicness": ["metallicity"],
        "metallicity": ["material"],
        "smoothness": ["roughness"],
        "roughness": ["material"],
        "emission": ["glow"],
        "emissiveness": ["glow"],
        "glow": ["material"],
        "emissive": ["glow"],
        "emissivecolor": ["glow"],
        "albedo": ["color"],
        "diffuse": ["color"],
        "basecolor": ["color"],
        "basecolour": ["color"],
        "color": ["material"],
        "rgba": ["rgb"],
        "rbg": ["rgb"],
        "hsv": ["hsb"],
        "hsl": ["hsb"],
        "hsba": ["hsb"],
        "checkers": ["checkerboard"],
        "chessboard": ["checkerboard"],
        "alpha": ["opacity"],
        "opacity": ["alpha", "material"],
        "normals": ["material"],
        "normal": ["normals"],
        "normalmap": ["normals"],
        "bump": ["normals"],
        "bumpmap": ["normals"],
        "offset": ["inset"],
    ].merging(ParserErrorType.alternatives.mapValues { [$0] }) { $1 }

    static let osName: String = {
        #if os(macOS) || targetEnvironment(macCatalyst)
        "macOS"
        #elseif os(tvOS)
        "tvOS"
        #elseif os(iOS)
        "iOS"
        #else
        "system"
        #endif
    }()
}

extension Program {
    func evaluate(in context: EvaluationContext, options: [String: Value] = [:]) throws {
        let oldSource = context.source
        let oldSourceIndex = context.sourceIndex
        let oldBaseURL = context.state.baseURL
        context.source = source
        context.sourceIndex = nil
        context.state.baseURL = fileURL ?? oldBaseURL
        defer {
            context.source = oldSource
            context.sourceIndex = oldSourceIndex
            context.state.baseURL = oldBaseURL
        }
        statements.gatherDefinitions(in: context)
        do {
            var unusedOptions = Set(options.keys)
            var deferredOptions = Set<String>()
            func evaluateOption(_ statement: Statement) throws {
                try statement.applyOptionOverride(
                    from: options,
                    unusedOptions: &unusedOptions,
                    in: context
                )
                try statement.evaluateOptionDefault(in: context)
            }
            for statement in statements where statement.isOption {
                if case let .option(name, expression) = statement.type,
                   (try? expression.staticType(in: context))?.contains(where: {
                       if case .enumCase = $0 { return true }
                       return false
                   }) == true
                {
                    // A script enum's cases are available once its declaration has executed.
                    deferredOptions.insert(name.name)
                    unusedOptions.remove(name.name)
                } else {
                    try evaluateOption(statement)
                }
            }
            if let name = unusedOptions.sorted().first {
                throw ParserError(.custom(
                    "Unknown option '\(name)'",
                    hint: nil,
                    at: nil
                ))
            }
            for statement in statements {
                if case let .option(name, _) = statement.type {
                    if deferredOptions.contains(name.name) { try evaluateOption(statement) }
                } else {
                    try statement.evaluate(in: context)
                }
            }
        } catch is EvaluationCancelled {}
    }

    var importCount: Int {
        statements.reduce(0) { $0 + $1.importCount }
    }

    func usesSymbol(_ name: String) -> Bool {
        statements.contains { $0.usesSymbol(name) }
    }
}

private func evaluateParameters(
    _ parameters: [Expression],
    in context: EvaluationContext
) throws -> [(index: Int, value: Value)] {
    var values = [(Int, Value)]()
    loop: for (i, param) in parameters.enumerated() {
        let sourceIndex = context.sourceIndex
        context.sourceIndex = param.range.lowerBound
        defer { context.sourceIndex = sourceIndex }
        guard i < parameters.count - 1, case let .identifier(name) = param.type,
              let symbol = context.commandSetter(for: name)
        else {
            try values.append((i, param.evaluate(in: context)))
            continue
        }
        switch symbol {
        case let .function((parameterType, _), fn) where parameterType != .void:
            let identifier = Identifier(name: name, range: param.range)
            let range = parameters[i + 1].range.lowerBound ..< parameters.last!.range.upperBound
            let param = Expression(type: .tuple(Array(parameters[(i + 1)...])), range: range)
            let arg = try evaluateParameter(param, as: parameterType, for: identifier, in: context)
            try RuntimeError.wrap({
                do {
                    switch try context.callFunction(fn, with: arg, at: range) {
                    case let .tuple(tuple):
                        values += tuple.map { (i, $0) }
                    case let value:
                        values.append((i, value))
                    }
                } catch let RuntimeErrorType.unexpectedArgument(for: "", max: max) {
                    throw RuntimeErrorType.unexpectedArgument(for: name, max: max)
                } catch let RuntimeErrorType.missingArgument(for: "", index: index, type: type) {
                    throw RuntimeErrorType.missingArgument(for: name, index: index, type: type)
                }
            }(), at: range)
            break loop
        case let .block(type, fn) where type.childTypes != .void:
            let parameters = Array(parameters[(i + 1)...])
            let childContext = context.push(type)
            childContext.userSymbols.removeAll()
            let identifier = Identifier(name: name, range: param.range)
            try evaluateBlockParameters(
                parameters, for: identifier,
                type: type, in: context, childContext
            )
            try RuntimeError.wrap(
                values.append((i, context.callBlock(fn, with: childContext, at: param.range))),
                at: param.range
            )
            break loop
        case .function, .block, .property, .constant, .option, .placeholder, .enumeration:
            try values.append((i, param.evaluate(in: context)))
        }
    }
    return values
}

private func evaluateBlockParameters(
    _ parameters: [Expression],
    for identifier: Identifier,
    type: BlockType,
    in context: EvaluationContext,
    _ childContext: EvaluationContext
) throws {
    guard let first = parameters.first, let last = parameters.last else {
        return
    }
    let range = first.range.lowerBound ..< last.range.upperBound
    let children: [(Int, Value)]
    if type.childTypes.subtypes.contains(.text) {
        let param = Expression(type: .tuple(parameters), range: range)
        do {
            children = try [(0, param.evaluate(as: .text, for: identifier.name, in: context))]
        } catch {
            children = try evaluateParameters(parameters, in: context)
        }
    } else {
        // Parameters are evaluated as expressions, not as nested child blocks.
        // A pending child transform belongs to values added to this block, so
        // helper functions used as parameters must not inherit it before their
        // result is added below.
        let oldChildTransform = context.state.childTransform
        context.state.childTransform = .identity
        defer {
            context.state.childTransform = oldChildTransform
        }
        children = try evaluateParameters(parameters, in: context)
    }
    for (j, child) in children {
        let argumentRange = j < parameters.count ? parameters[j].range : range
        let sourceIndex = childContext.sourceIndex
        childContext.sourceIndex = argumentRange.lowerBound
        defer { childContext.sourceIndex = sourceIndex }
        do {
            try childContext.addValue(child)
        } catch let error as RuntimeErrorType where error == .nonFiniteValue {
            throw RuntimeError(error, at: argumentRange)
        } catch {
            throw RuntimeError(
                .typeMismatch(
                    for: identifier.name,
                    index: j > 0 ? j : -1,
                    expected: j == 0 ? type.childTypes.errorDescriptionOrBlock : type.childTypes.errorDescription,
                    got: child.typeForError.errorDescription
                ),
                at: argumentRange
            )
        }
    }
}

// TODO: find a better way to encapsulate this
private func evaluateParameter(
    _ parameter: Expression?,
    as type: ValueType,
    for identifier: Identifier,
    in context: EvaluationContext
) throws -> Value {
    let (name, range) = (identifier.name, identifier.range)
    guard let parameter else {
        if type.isOptional {
            return .void
        }
        throw RuntimeError(
            .missingArgument(for: name, type: type),
            at: range.upperBound ..< range.upperBound
        )
    }
    return try parameter.evaluate(as: type, for: identifier.name, in: context)
}

extension Definition {
    nonisolated func evaluate(in context: EvaluationContext) throws -> Symbol {
        switch type {
        case let .enumeration(name, block):
            return try .enumeration(evaluateEnum(name, block, in: context))
        case let .expression(expression):
            let context = context.pushDefinition()
            let value = try expression.evaluate(in: context).unwrapped(recursive: true)
            switch value.type {
            case .tuple, .list:
                return .constant(value)
            default:
                // Wrap all definitions as a single-value tuple
                // so that ordinal access and looping will work
                return .constant(.tuple([value]))
            }
        case let .function(names, block):
            let function = UserFunction(names: names, block: block, declarationContext: context)
            let returnType: ValueType
            var params = Dictionary(names.map { ($0.name, ValueType.any) }) { $1 }
            do {
                let context = context.push(.init(.all, [:], .any, .any))
                block.inferTypes(for: &params, in: context)
                for (name, type) in params {
                    context.define(name, as: .placeholder(type))
                }
                returnType = try block.staticType(in: context)
            }
            let paramTypes = names.map { params[$0.name] ?? .any }
            return .function(.tuple(paramTypes), returnType) { value, context in
                try Call.function(function, value).evaluate(in: context)
            }
        case let .block(block):
            var options: Options! = [:]
            var childTypes: ValueType = .void
            let returnType: ValueType
            do {
                let context = context.push(.init(.definition, [:], .void, .any))
                returnType = try block.staticType(
                    in: context,
                    options: &options,
                    childTypes: &childTypes
                )
            } catch var error as RuntimeError {
                if case let .unknownSymbol(name, options: options) = error.type {
                    // TODO: find a less hacky way to limit the scope of option keyword
                    error = RuntimeError(
                        .unknownSymbol(name, options: options + ["option"]),
                        at: error.range
                    )
                }
                throw error
            }
            let source = context.source
            let sourceIndex = context.sourceIndex
            let baseURL = context.state.baseURL
            var symbols = Symbols.font // TODO: should this be supported?
            if returnType.contains(where: {
                $0.isSubtype(of: .union([.mesh, .path, .polygon, .point, .list(.point)]))
            }) || childTypes == .any {
                symbols.merge(.shape) { $1 }
            }
            if ValueType.mesh.isSubtype(of: childTypes) ||
                ValueType.path.isSubtype(of: childTypes) ||
                ValueType.polygon.isSubtype(of: childTypes) ||
                ValueType.point.isSubtype(of: childTypes)
            {
                symbols.merge(.definition) { $1 }
            }
            // Options using an enum declared inside the block are resolved when the block runs.
            let deferredOptions = options.filter { _, type in
                type.contains {
                    if case let .enumCase(enumeration) = $0 { return !enumeration.isResolved }
                    return false
                }
            }.keys
            for name in deferredOptions {
                options[name] = .any
            }
            let userBlock = UserBlock(
                block: block,
                source: source,
                sourceIndex: sourceIndex,
                baseURL: baseURL,
                symbols: .definition + symbols,
                returnType: returnType,
                deferredOptions: Set(deferredOptions),
                declarationContext: context
            )
            return .block(.init(symbols, options, childTypes, returnType)) { context in
                try Call.block(userBlock, .init(from: context)).evaluate(in: context)
            }
        }
    }
}

private extension Definition {
    var importCount: Int {
        switch type {
        case let .block(block), let .function(_, block), let .enumeration(_, block):
            block.importCount
        case let .expression(expression):
            expression.importCount
        }
    }

    func usesSymbol(_ name: String) -> Bool {
        switch type {
        case let .block(block), let .function(_, block), let .enumeration(_, block):
            block.usesSymbol(name)
        case let .expression(expression):
            expression.usesSymbol(name)
        }
    }
}

extension EvaluationContext {
    func callFunction(_ fn: Function, with value: Value, at range: SourceRange) throws -> Value {
        let oldRange = callState.range
        callState.range = range
        defer { callState.range = oldRange }
        return try fn(value, self)
    }

    func callBlock(_ fn: Getter, with context: EvaluationContext, at range: SourceRange) throws -> Value {
        let oldRange = callState.range
        callState.range = range
        defer { callState.range = oldRange }
        return try fn(context)
    }

    func addValue(_ value: Value) throws {
        if case let .objectEntry(entry) = value, state.childTypes != .any {
            try addValue(entry.tuple)
            return
        }
        if state.childTypes == .text, value.unpretransformed() == .void {
            return
        }
        if case let .list(values) = value, state.childTypes != .any,
           !(ValueType.point.isSubtype(of: state.childTypes) && value.isConvertible(to: .point))
        {
            try values.forEach(addValue)
            return
        }
        if ValueType.path.isSubtype(of: state.childTypes),
           !ValueType.mesh.isSubtype(of: state.childTypes)
        {
            if case let .mesh(geometry) = value, geometry.isPath {
                let geometry = geometry.transformed(by: state.childTransform)
                geometry.gatherNamedObjects(&namedObjects)
                state.children.append(.mesh(geometry))
                return
            } else if case let .tuple(values) = value,
                      !(ValueType.point.isSubtype(of: state.childTypes) && value.isConvertible(to: .point))
            {
                try values.forEach(addValue)
                return
            } else if case let .pretransformed(value) = value {
                let transform = state.childTransform
                state.childTransform = .identity
                defer { state.childTransform = transform }
                try addValue(value)
                return
            }
        }
        guard let value = try value.as(state.childTypes, in: self) else {
            switch value {
            case let .tuple(values), let .list(values):
                try values.forEach(addValue)
            case let .pretransformed(.list(values)):
                try addValue(.list(values.map { .pretransformed($0) }))
            case let .pretransformed(.tuple(values)):
                try addValue(.tuple(values.map { .pretransformed($0) }))
            case let .pretransformed(.objectEntry(entry)):
                try addValue(.pretransformed(entry.tuple))
            default:
                throw RuntimeErrorType.unusedValue(type: value.type)
            }
            return
        }
        func valueForAdding(_ value: Value, _ childTransform: Transform) throws -> Value? {
            switch value {
            case let .list(values):
                return try .list(values.compactMap { try valueForAdding($0, childTransform) })
            case let .tuple(values):
                let values = try values.compactMap { try valueForAdding($0, childTransform) }
                return values.isEmpty ? nil : .tuple(values)
            case let .objectEntry(entry):
                guard let value = try valueForAdding(entry.value, childTransform) else {
                    return .tuple([.string(entry.name)])
                }
                return .objectEntry(.init(name: entry.name, value: value))
            case let .mesh(m):
                return .mesh(m.transformed(by: childTransform))
            case let .vector(v):
                return .vector(v.transformed(by: childTransform))
            case let .point(point, detail):
                let detail = detail ?? (capturesPointDetail && point.isCurved ? state.detail : nil)
                let point = point.transformed(by: childTransform)
                guard point.position.isFinite else { throw RuntimeErrorType.nonFiniteValue }
                return .point(point, detail: detail)
            case let .polygon(p):
                return .polygon(p.transformed(by: childTransform).vertexColorsToMaterial(material: state.material))
            case let .path(path):
                return .path(path.transformed(by: childTransform))
            case let .pretransformed(value):
                return try valueForAdding(value, .identity)
            case .text where !value.isFinite:
                throw RuntimeErrorType.nonFiniteValue
            case let .text(text) where text.continuesLine != nil:
                return value
            case _ where state.childTypes.subtypes.contains(.text):
                let size = isInlineText ? self.value(for: "size")?.vectorValue : nil
                if let size, size.x <= 0 || size.y <= 0 {
                    throw RuntimeErrorType.custom("Inline text size must use positive width and height")
                }
                return .text(TextValue(
                    string: value.stringValue,
                    font: currentFont,
                    color: state.material.color,
                    linespacing: self.value(for: "linespacing")?.doubleValue,
                    letterspacing: self.value(for: "letterspacing")?.doubleValue,
                    size: size,
                    offset: isInlineText ? self.value(for: "offset")?.vectorValue : nil
                ))
            default:
                return value
            }
        }
        try valueForAdding(value, state.childTransform).map {
            if case let .mesh(geometry) = $0 {
                geometry.gatherNamedObjects(&namedObjects)
            }
            state.children.append($0)
        }
    }
}

extension Block {
    func evaluate(in context: EvaluationContext) throws {
        statements.gatherDefinitions(in: context)
        try statements.forEach { try $0.evaluate(in: context) }
    }

    /// Memberwise constructor
    func evaluate(as type: ValueType, in context: EvaluationContext) throws -> Value? {
        let blockType = BlockType([:], type.memberTypes, .void, type)
        let newContext = context.push(blockType)
        try newContext.pushScope { newContext in
            statements.gatherDefinitions(in: newContext)
            for statement in statements {
                try statement.evaluate(in: newContext)
            }
        }
        let values = Dictionary(uniqueKeysWithValues: newContext.options.keys.compactMap { key in
            newContext.value(for: key).map { (key, $0) }
        })
        return try RuntimeError.wrap(type.instance(with: values), at: range)
    }
}

private extension Block {
    func evaluateImportOptions(in context: EvaluationContext) throws -> [String: Value] {
        var options = [String: Value]()
        try context.pushScope { context in
            statements.gatherDefinitions(in: context)
            for statement in statements {
                let sourceIndex = context.sourceIndex
                context.sourceIndex = statement.range.lowerBound
                do {
                    defer {
                        context.sourceIndex = sourceIndex
                    }
                    guard case let .command(identifier, expression) = statement.type,
                          let expression
                    else {
                        throw RuntimeError(
                            .custom("Import options must be specified as name/value pairs"),
                            at: statement.range
                        )
                    }
                    options[identifier.name] = try expression.evaluate(in: context)
                }
            }
        }
        return options
    }

    var importCount: Int {
        statements.reduce(0) { $0 + $1.importCount }
    }

    func usesSymbol(_ name: String) -> Bool {
        statements.contains { $0.usesSymbol(name) }
    }
}

extension Statement {
    var isOption: Bool {
        if case .option = type {
            return true
        }
        return false
    }

    func evaluate(in context: EvaluationContext) throws {
        let sourceIndex = context.sourceIndex
        context.sourceIndex = range.lowerBound
        defer {
            context.sourceIndex = sourceIndex
        }
        switch type {
        case let .command(identifier, parameter):
            var name = identifier.name
            if let type = context.options[name] ?? {
                if let altName = EvaluationContext.altNames[name],
                   let type = context.options[altName]
                {
                    name = altName
                    return type
                }
                if let type = context.options["*"] {
                    context.options[name] = .any
                    return type
                }
                return nil
            }() {
                return try context.define(name, as: .option(
                    evaluateParameter(parameter, as: type, for: identifier, in: context)
                ))
            }
            let symbol = context.symbol(for: name).map { parameter == nil ? $0.getter : $0.setter }
            guard let symbol else {
                if parameter == nil, let value = context.enumCase(named: name) {
                    return try RuntimeError.wrap(context.addValue(value), at: range)
                }
                throw RuntimeError(
                    .unknownSymbol(name, options: context.commandSymbols),
                    at: identifier.range
                )
            }
            switch symbol {
            case let .function((parameterType, _), fn):
                let argument = try evaluateParameter(
                    parameter,
                    as: parameterType,
                    for: identifier,
                    in: context
                )
                try RuntimeError.wrap(context.addValue(context.callFunction(fn, with: argument, at: range)), at: range)
            case let .property(type, setter, getter):
                if parameter == nil {
                    let value = try RuntimeError.wrap(getter(context), at: range)
                    do {
                        return try RuntimeError.wrap(context.addValue(value), at: range)
                    } catch let error as RuntimeError {
                        guard case .unusedValue = error.type else {
                            throw error
                        }
                    }
                }
                let argument = try evaluateParameter(
                    parameter,
                    as: type,
                    for: identifier,
                    in: context
                )
                try RuntimeError.wrap(setter(argument, context), at: range)
            case let .block(type, fn):
                if let parameter {
                    let parameters: [Expression] = if case let .tuple(expressions) = parameter.type {
                        expressions
                    } else {
                        [parameter]
                    }
                    let childContext = context.push(type)
                    childContext.userSymbols.removeAll()
                    try evaluateBlockParameters(
                        parameters, for: identifier, type: type,
                        in: context, childContext
                    )
                    try RuntimeError.wrap(
                        context.addValue(context.callBlock(fn, with: childContext, at: range)),
                        at: range
                    )
                } else if !type.childTypes.isOptional {
                    throw RuntimeError(.missingArgument(
                        for: name,
                        type: type.childTypes.errorDescriptionOrBlock
                    ), at: range.upperBound ..< range.upperBound)
                } else {
                    let childContext = context.push(type)
                    childContext.userSymbols.removeAll()
                    try RuntimeError.wrap(
                        context.addValue(context.callBlock(fn, with: childContext, at: range)),
                        at: range
                    )
                }
            case let .constant(value), let .option(value):
                var value = value
                if let parameter {
                    value = try .tuple([value, parameter.evaluate(in: context)])
                }
                try RuntimeError.wrap(context.addValue(value), at: range)
            case let .enumeration(enumeration):
                throw RuntimeError(enumeration.missingCase, at: identifier.range)
            case .placeholder:
                throw RuntimeError(.forwardReference(name), at: identifier.range)
            }
        case let .expression(type):
            let expression = Expression(type: type, range: range)
            var value = try expression.evaluate(in: context, coerceBlockReturn: false)
            switch value {
            case let .mesh(geometry):
                switch geometry.type {
                case .circle, .square, .text:
                    break
                case .cone, .cylinder, .icosphere, .sphere, .cube,
                     .extrude, .lathe, .loft, .fill, .hull, .minkowski,
                     .union, .difference, .intersection, .xor, .stencil,
                     .group, .mesh, .camera, .light:
                    value = try value.as(expression.staticType(in: context), in: context) ?? value
                case .path where geometry.name != nil:
                    break
                case .path:
                    value = try value.as(expression.staticType(in: context), in: context) ?? value
                }
            case .color, .texture, .material, .boolean, .number,
                 .radians, .halfturns, .vector, .size, .rotation,
                 .string, .font, .text, .path, .polygon, .point,
                 .tuple, .range, .bounds, .object, .pretransformed, .list, .objectEntry, .enumCase:
                break
            }
            try RuntimeError.wrap(context.addValue(value), at: range)
        case let .define(identifier, definition):
            switch definition.type {
            case let .function(names, _):
                // In case of recursion
                let parameterType: ValueType = names.count == 1 ?
                    .any : .tuple(names.map { _ in .any })
                context.define(identifier.name, as: .function(parameterType, .any) { _, _ in .void })
            case .block:
                // In case of recursion
                context.define(identifier.name, as: .block(.init([:], [:], .void, .any)) { _ in .void })
            case .expression, .enumeration:
                break
            }
            try context.define(identifier.name, as: SymbolPair(getter: definition.evaluate(in: context)))
        case .option:
            throw RuntimeError(.unknownSymbol("option", options: []), at: range)
        }
    }
}

private extension Statement {
    func evaluateOptionDefault(in context: EvaluationContext, validateOverride: Bool = false) throws {
        guard case let .option(identifier, expression) = type else {
            preconditionFailure()
        }
        let sourceIndex = context.sourceIndex
        context.sourceIndex = range.lowerBound
        defer {
            context.sourceIndex = sourceIndex
        }
        if let override = context.localOptionValues[identifier.name] {
            guard validateOverride else { return }
            let type = try expression.staticType(in: context)
            guard let value = try RuntimeError.wrap(override.as(type, in: context), at: expression.range) else {
                throw RuntimeError(.typeMismatch(
                    for: identifier.name, index: 0, expected: type, got: override.typeForError
                ), at: expression.range)
            }
            context.define(identifier.name, as: .option(value))
        } else {
            try context.define(identifier.name, as: .constant(expression.evaluate(in: context)))
        }
    }

    func applyOptionOverride(
        from options: [String: Value],
        unusedOptions: inout Set<String>,
        in context: EvaluationContext
    ) throws {
        guard case let .option(identifier, expression) = type else {
            preconditionFailure()
        }
        guard let optionValue = options[identifier.name] else {
            return
        }
        let sourceIndex = context.sourceIndex
        context.sourceIndex = range.lowerBound
        defer {
            context.sourceIndex = sourceIndex
        }
        let type = try expression.staticType(in: context)
        unusedOptions.remove(identifier.name)
        let value = try coerceOptionValue(
            optionValue,
            as: type,
            for: identifier,
            in: context
        )
        context.define(identifier.name, as: .option(value))
    }

    var importCount: Int {
        switch type {
        case let .command(_, expression):
            expression?.importCount ?? 0
        case let .define(_, definition):
            definition.importCount
        case let .option(_, expression):
            expression.importCount
        case let .expression(expression):
            expression.importCount
        }
    }

    func usesSymbol(_ name: String) -> Bool {
        switch type {
        case let .command(identifier, expression):
            identifier.name == name || expression?.usesSymbol(name) == true
        case let .define(_, definition):
            definition.usesSymbol(name)
        case let .option(_, expression):
            expression.usesSymbol(name)
        case let .expression(expression):
            expression.usesSymbol(name)
        }
    }
}

private func coerceOptionValue(
    _ value: Value,
    as type: ValueType,
    for identifier: Identifier,
    in context: EvaluationContext
) throws -> Value {
    var enumMismatch: RuntimeError?
    do {
        if let coercedValue = try RuntimeError.wrap(value.as(type, in: context), at: identifier.range) {
            return coercedValue
        }
    } catch let error as RuntimeError {
        guard case .unknownEnumValue = error.type else { throw error }
        enumMismatch = error
    }
    if case let .string(source) = value {
        do {
            let program = try parse("define optionValue \(source)")
            guard program.statements.count == 1,
                  case let .define(_, definition) = program.statements[0].type,
                  case let .expression(expression) = definition.type
            else {
                throw ParserError(.custom(
                    "Invalid option value",
                    hint: nil,
                    at: nil
                ))
            }
            return try expression.evaluate(as: type, for: identifier.name, in: context)
        } catch {
            if error is ParserError, enumMismatch == nil {
                throw error
            }
        }
    }
    if let enumMismatch { throw enumMismatch }
    throw RuntimeError(.typeMismatch(
        for: identifier.name,
        index: 0,
        expected: type.errorDescription,
        got: value.typeForError.errorDescription
    ), at: identifier.range)
}

extension Expression {
    func evaluate(
        in context: EvaluationContext,
        coerceBlockReturn: Bool = true
    ) throws -> Value {
        switch type {
        case let .number(number):
            return .number(number)
        case let .string(string):
            return .string(string)
        case let .color(color):
            return .color(color)
        case let .identifier(name):
            guard let symbol = context.symbol(for: name)?.getter else {
                if let value = context.enumCase(named: name) { return value }
                throw RuntimeError(
                    .unknownSymbol(name, options: context.expressionSymbols),
                    at: range
                )
            }
            switch symbol {
            case let .function((parameterType, _), fn):
                if parameterType.isOptional {
                    return try RuntimeError.wrap(context.callFunction(fn, with: .void, at: range), at: range)
                }
                // Functions with parameters can't be called without arguments
                throw RuntimeError(.missingArgument(
                    for: name,
                    type: parameterType
                ), at: range.upperBound ..< range.upperBound)
            case let .property(_, _, getter):
                return try RuntimeError.wrap(getter(context), at: range)
            case let .block(type, fn):
                guard type.childTypes.isOptional else {
                    // Blocks that require children can't be called without arguments
                    throw RuntimeError(.missingArgument(
                        for: name,
                        type: type.childTypes.errorDescriptionOrBlock
                    ), at: range.upperBound ..< range.upperBound)
                }
                let value = try RuntimeError.wrap(context.callBlock(fn, with: context.push(type), at: range), at: range)
                guard coerceBlockReturn else {
                    return value
                }
                if case let .mesh(geometry) = value, geometry.isPath {
                    return value
                }
                return try value.as(type.returnType.preservingAngleUnits, in: context) ?? value
            case let .constant(value), let .option(value):
                return value
            case let .enumeration(enumeration):
                throw RuntimeError(enumeration.missingCase, at: range)
            case .placeholder:
                throw RuntimeError(.forwardReference(name), at: range)
            }
        case let .block(identifier, block):
            let (name, range) = (identifier.name, identifier.range)
            guard let symbol = context.symbol(for: name)?.getter else {
                if context.options["*"] != nil,
                   let object = try block.evaluate(as: .anyObject, in: context)
                {
                    context.options[name] = .any
                    context.define(name, as: .option(object))
                    return .void
                }
                throw RuntimeError(
                    .unknownSymbol(name, options: context.expressionSymbols),
                    at: range
                )
            }
            switch symbol {
            case let .block(type, fn):
                if context.isCancelled() {
                    throw EvaluationCancelled()
                }
                let newContext = context.push(type)
                defer {
                    // TODO: find better solution for this
                    context.background = newContext.background
                }
                try newContext.pushScope { newContext in
                    block.statements.gatherDefinitions(in: newContext)
                    for statement in block.statements {
                        try statement.evaluate(in: newContext)
                    }
                }
                let value = try RuntimeError.wrap(context.callBlock(fn, with: newContext, at: range), at: range)
                guard coerceBlockReturn else {
                    return value
                }
                if case let .mesh(geometry) = value, geometry.isPath {
                    return value
                }
                if case let .tuple(values) = value,
                   type.returnType == .union([.path, .list(.polygon)]),
                   values.allSatisfy({
                       if case .polygon = $0 { true } else { false }
                   })
                {
                    return value
                }
                return try value.as(type.returnType.preservingAngleUnits, in: context) ?? value
            case let .constant(value), let .option(value):
                guard let value = value.as(.list(.path)) ?? value.as(.list(.mesh))
                else {
                    throw RuntimeError(.unexpectedArgument(for: name, max: 0), at: block.range)
                }
                let values = value.values
                let sourceIndex = context.sourceIndex
                let newContext = context.push(.init(.transform, [:], .mesh, value.type))
                block.statements.gatherDefinitions(in: newContext)
                for statement in block.statements {
                    try statement.evaluate(in: newContext)
                }
                newContext.sourceIndex = sourceIndex
                if values.first?.type == .path {
                    return .tuple(values.map {
                        .path(($0.value as! Path).transformed(by: newContext.state.transform))
                    })
                }
                return .tuple(values.map {
                    .mesh(($0.value as! Geometry).transformed(by: newContext.state.transform))
                })
            case let .property(type, setter, _):
                guard let instance = try block.evaluate(as: type, in: context) else {
                    throw RuntimeError(.typeMismatch(
                        for: name,
                        expected: type.errorDescription,
                        got: "block"
                    ), at: block.range)
                }
                try RuntimeError.wrap(setter(instance, context), at: range)
                return type.isSubtype(of: context.state.childTypes) ? instance : .void
            case .function((.void, _), _), .enumeration:
                throw RuntimeError(.unexpectedArgument(for: name, max: 0), at: block.range)
            case let .function((type, _), fn):
                guard let instance = try block.evaluate(as: type, in: context) else {
                    throw RuntimeError(.typeMismatch(
                        for: name,
                        expected: type.errorDescription,
                        got: "block"
                    ), at: block.range)
                }
                return try RuntimeError.wrap(context.callFunction(fn, with: instance, at: range), at: range)
            case let .placeholder(type) where context.options[EvaluationContext.altNames[name] ?? name] != nil:
                guard let instance = try block.evaluate(as: type, in: context) else {
                    throw RuntimeError(.typeMismatch(
                        for: name,
                        expected: type.errorDescription,
                        got: "block"
                    ), at: block.range)
                }
                context.define(EvaluationContext.altNames[name] ?? name, as: .option(instance))
                return .void
            case .placeholder:
                throw RuntimeError(.forwardReference(name), at: identifier.range)
            }
        case let .tuple(expressions):
            guard let identifier = expressions.first,
                  case let .identifier(name) = identifier.type,
                  expressions.count > 1
            else {
                return try .tuple(evaluateParameters(expressions, in: context).map(\.value))
            }
            let optionName = EvaluationContext.altNames[name] ?? name
            let type: ValueType
            if let optionType = context.options[optionName] {
                type = optionType
            } else if let optionType = context.options["*"] {
                type = optionType
                context.options[optionName] = optionType
            } else {
                return try .tuple(evaluateParameters(expressions, in: context).map(\.value))
            }
            let params = Array(expressions.dropFirst())
            let param = Expression(
                type: .tuple(params),
                range: params[0].range.lowerBound ..< params.last!.range.upperBound
            )
            let value = try param.evaluate(as: type, for: optionName, in: context)
            context.define(optionName, as: .option(value))
            return .void
        case let .prefix(op, expression):
            let evaluated = try expression.evaluate(as: .numberOrVector, for: op.rawValue, in: context)
            let value: Value = if case let .list(values) = evaluated { .tuple(values) } else { evaluated }
            switch op {
            case .minus:
                switch value {
                case let .tuple(values):
                    return .tuple(values.map { $0.mapNumber(-) })
                default:
                    return value.mapNumber(-)
                }
            case .plus:
                return value
            }
        case let .infix(lhs, .to, rhs):
            let start = try lhs.evaluate(as: .finite(.number), for: "to", index: 0, in: context)
            let end = try rhs.evaluate(as: .finite(.number), for: "to", index: 1, in: context)
            return .range(RangeValue(from: start.doubleValue, to: end.doubleValue))
        case let .infix(lhs, .step, rhs):
            let source = try lhs.evaluateIterable(in: context).unwrapped(recursive: true)
            let stepType = ValueType.constrained(.finite(.number), .nonZero(subject: "Step value"))
            let step = try rhs.evaluate(as: stepType, for: "step", index: 1, in: context).doubleValue
            if case let .range(range) = source {
                return .range(RangeValue(from: range.start, to: range.end, step: step)!)
            }
            let value: Value = switch source.unpretransformed() {
            case .path, .mesh: source.materializedPathValue.unwrapped(recursive: true)
            default: source
            }
            if case let .path(path) = value.unpretransformed() {
                let result = Value.path(path.interpolated(step: step, isCancelled: context.isCancelled))
                if context.isCancelled() { throw EvaluationCancelled() }
                if case .pretransformed = value { return .pretransformed(result) }
                return result
            }
            guard !source.type.isSubtype(of: .anyObject), let elements = source.sequenceValue else {
                throw RuntimeError(.typeMismatch(
                    for: "step", index: 0, expected: .union([.range, .partialRange, .path, .list(.any)]),
                    got: source.type
                ), at: lhs.range)
            }
            guard step.rounded(.towardZero) == step else {
                throw RuntimeError(.custom("Step value must be an integer"), at: rhs.range)
            }
            var values = [Value]()
            for value in elements {
                if context.isCancelled() { throw EvaluationCancelled() }
                values.append(value)
            }
            if step < 0 { values.reverse() }
            return .list(values.enumerated().compactMap {
                Double($0.offset).truncatingRemainder(dividingBy: abs(step)) == 0 ? $0.element : nil
            })
        case let .infix(lhs, .in, rhs):
            let lhs = try lhs.evaluate(in: context)
            let collectionType = ValueType.union([.range, .partialRange, .list(.any), .anyObject])
            let collection = try rhs.evaluate(as: collectionType, for: "in", index: 1, in: context)
            let rhs = collection.isObjectEntry ? .list(collection.values) : collection
            switch rhs {
            case let .range(range) where lhs.isConvertible(to: .number):
                return .boolean(range.contains(lhs.doubleValue))
            case let .tuple(values) where values.contains(where: { $0.value == lhs.value }),
                 let .list(values) where values.contains(where: { $0.value == lhs.value }):
                return .boolean(true)
            default:
                return .boolean(rhs[lhs.stringValue, context.isCancelled] != nil)
            }
        case let .infix(lhs, op, rhs) where op == .equal || op == .unequal:
            let left = try lhs.evaluate(in: context).unwrapped(recursive: true).unpretransformed()
            let right = try rhs.evaluate(in: context).unwrapped(recursive: true).unpretransformed()
            let equal: Bool = if case let .enumCase(left) = left, case let .enumCase(right) = right {
                try RuntimeError.wrap(left.equals(right), at: range)
            } else {
                left.value == right.value
            }
            return .boolean(op == .equal ? equal : !equal)
        case let .infix(lhs, .and, rhs):
            return try .boolean(lhs.evaluate(
                as: .boolean,
                for: InfixOperator.and.rawValue,
                index: 0,
                in: context
            ).boolValue && rhs.evaluate(
                as: .boolean,
                for: InfixOperator.and.rawValue,
                index: 1,
                in: context
            ).boolValue)
        case let .infix(lhs, .or, rhs):
            return try .boolean(lhs.evaluate(
                as: .boolean,
                for: InfixOperator.or.rawValue,
                index: 0,
                in: context
            ).boolValue || rhs.evaluate(
                as: .boolean,
                for: InfixOperator.or.rawValue,
                index: 1,
                in: context
            ).boolValue)
        case let .infix(lhs, op, rhs):
            func evaluate(_ exp: Expression, as type: ValueType, at index: Int = 0) throws -> Value {
                try exp.evaluate(as: type, for: op.rawValue, index: index, in: context)
            }
            func doubleValue(for exp: Expression, at index: Int = 0) throws -> Double {
                try evaluate(exp, as: .number, at: index).doubleValue
            }
            func numberOrVectorValue(for exp: Expression, at index: Int = 0) throws -> Value {
                try evaluate(exp, as: .numberOrVector, at: index)
            }
            func apply(_ lhs: Value, _ rhs: Value, _ fn: (Double, Double) -> Double) -> Value {
                switch (lhs, rhs, op) {
                case let (.list(values), _, _):
                    return apply(.tuple(values), rhs, fn)
                case let (_, .list(values), _):
                    return apply(lhs, .tuple(values), fn)
                case let (.number(lhs), .radians(rhs), .plus), let (.number(lhs), .radians(rhs), .minus),
                     let (.radians(lhs), .number(rhs), .plus), let (.radians(lhs), .number(rhs), .minus),
                     let (.radians(lhs), .radians(rhs), .times), // TODO: should this be an error?
                     let (.radians(lhs), .radians(rhs), .divide), // TODO: should this be halfTurns?
                     let (.number(lhs), .number(rhs), _):
                    return .number(fn(lhs, rhs)) // TODO: should this be an error?
                case let (.number(lhs), .radians(rhs), .divide):
                    return .number(fn(lhs, rhs)) // Represent reciprocal radians as a plain number
                case let (.radians(lhs), .radians(rhs), _), let (.number(lhs), .radians(rhs), _),
                     let (.radians(lhs), .number(rhs), _):
                    return .radians(fn(lhs, rhs))
                // Treat half-turns as the scalar in radian arithmetic so that multiplying by pi converts units.
                case let (.halfturns(lhs), .radians, _):
                    return apply(.number(lhs), rhs, fn)
                case let (.radians, .halfturns(rhs), _):
                    return apply(lhs, .number(rhs), fn)
                case let (.halfturns(lhs), .halfturns(rhs), .times),
                     let (.halfturns(lhs), .halfturns(rhs), .divide),
                     let (.number(lhs), .halfturns(rhs), .divide):
                    return .number(fn(lhs, rhs))
                case let (.halfturns(lhs), .halfturns(rhs), _),
                     let (.halfturns(lhs), .number(rhs), _),
                     let (.number(lhs), .halfturns(rhs), _):
                    return .halfturns(fn(lhs, rhs))
                case let (.tuple(lhs), _, _) where lhs.count == 1:
                    return apply(lhs[0], rhs, fn)
                case let (_, .tuple(rhs), _) where rhs.count == 1:
                    return apply(lhs, rhs[0], fn)
                case let (.tuple(lhs), .tuple(rhs), _):
                    return .tuple(zip(lhs, rhs).map { apply($0, $1, fn) })
                case let (.tuple(lhs), rhs, _) where rhs.type.isSubtype(of: .numberOrAngle):
                    return .tuple(lhs.map { apply($0, rhs, fn) })
                case let (lhs, .tuple(rhs), _) where lhs.type.isSubtype(of: .numberOrAngle):
                    return .tuple(rhs.map { apply(lhs, $0, fn) })
                case let (.pretransformed(lhs), rhs, _), let (lhs, .pretransformed(rhs), _):
                    return apply(lhs, rhs, fn)
                default:
                    assertionFailure()
                    return .number(0)
                }
            }
            func tupleApply(
                _ fn: (Double, Double) -> Double,
                as type: ValueType = .numberOrVector,
                widen: Bool
            ) throws -> Value {
                func tupleOperand(_ value: Value, pairedWith other: Value, otherIndex: Int) throws -> Value {
                    if case let .list(values) = value {
                        return .tuple(values)
                    }
                    guard case let .point(point, _) = value.unpretransformed() else {
                        return value
                    }
                    guard other.type == .point || (2 ... 3).contains(other.values.count) else {
                        throw RuntimeError(.typeMismatch(
                            for: op.rawValue,
                            index: otherIndex,
                            expected: ValueType.vector.union(.point),
                            got: other.typeForError
                        ), at: otherIndex == 0 ? lhs.range : rhs.range)
                    }
                    return .tuple(point.position.components.map(Value.number))
                }
                let left = try evaluate(lhs, as: type)
                let right = try evaluate(rhs, as: type, at: 1)
                let lhs = try tupleOperand(left, pairedWith: right, otherIndex: 1)
                let rhs = try tupleOperand(right, pairedWith: left, otherIndex: 0)
                switch (apply(lhs, rhs, fn), lhs) {
                case let (.tuple(values), .tuple(lhs)) where widen:
                    return .tuple(values + lhs[values.count...])
                case let (value, _):
                    return value
                }
            }
            func scalarArithmeticApply(_ fn: (Double, Double) -> Double) throws -> Value {
                var lhsType = ValueType.numberOrVector.union(.texture)
                if try lhs.staticType(in: context).isSubtype(of: .rotation) {
                    lhsType.formUnion(.rotation)
                }
                let lhs = try evaluate(lhs, as: lhsType)
                switch lhs {
                case let .rotation(rotation):
                    let rhs = try doubleValue(for: rhs, at: 1)
                    let factor = fn(1, rhs)
                    guard factor.isFinite else { throw RuntimeError(.nonFiniteValue, at: range) }
                    return .rotation(rotation * factor)
                case let .texture(texture):
                    guard let texture else {
                        return .texture(nil)
                    }
                    let rhs = try doubleValue(for: rhs)
                    let result = Value.texture(texture.withIntensity(fn(texture.intensity, rhs)))
                    return try RuntimeError.wrap(result.validatingIntrinsicFiniteness(), at: range)
                default:
                    let rhs = try numberOrVectorValue(for: rhs, at: 1)
                    return apply(lhs, rhs, fn)
                }
            }

            switch op {
            case .minus:
                return try tupleApply(-, as: .additiveOperand, widen: true)
            case .plus:
                return try tupleApply(+, as: .additiveOperand, widen: true)
            case .times:
                if try lhs.staticType(in: context).isSubtype(of: .rotation) {
                    let lhs = try evaluate(lhs, as: .rotation)
                    let rhsType = try rhs.staticType(in: context)
                    if rhsType.isSubtype(of: .rotation) || rhsType.isSubtype(of: .list(.any)) {
                        let rhs = try evaluate(rhs, as: .rotation, at: 1)
                        return .rotation(lhs.rotationValue * rhs.rotationValue)
                    }
                }
                return try scalarArithmeticApply(*)
            case .divide:
                return try scalarArithmeticApply(/)
            case .modulo:
                return try tupleApply(fmod, widen: false)
            case .lt:
                return try .boolean(doubleValue(for: lhs) < doubleValue(for: rhs, at: 1))
            case .gt:
                return try .boolean(doubleValue(for: lhs) > doubleValue(for: rhs, at: 1))
            case .lte:
                return try .boolean(doubleValue(for: lhs) <= doubleValue(for: rhs, at: 1))
            case .gte:
                return try .boolean(doubleValue(for: lhs) >= doubleValue(for: rhs, at: 1))
            case .in, .to, .step, .equal, .unequal, .and, .or:
                let message = "\(op.rawValue) should be handled by earlier case"
                assertionFailure(message)
                throw RuntimeErrorType.custom(message)
            }
        case let .member(expression, member):
            if let enumeration = expression.enumDeclaration(in: context) {
                return try RuntimeError.wrap(enumeration.qualifiedMember(member.name), at: member.range)
            }
            let value = try expression.evaluate(in: context)
            if let memberValue = try RuntimeError.wrap(
                value.member(member.name, isCancelled: context.isCancelled), at: member.range
            ) {
                return memberValue
            }
            // TODO: if hasMember() == true, should we return void instead of an error?
            throw RuntimeError(.unknownMember(member.name, of: value), at: member.range)
        case let .subscript(lhs, rhs):
            if let enumeration = lhs.enumDeclaration(in: context) {
                let name = try rhs.evaluate(as: .string, for: "index", in: context).stringValue
                return try RuntimeError.wrap(enumeration.qualifiedMember(name), at: rhs.range)
            }
            let originalValue = try lhs.evaluate(in: context)
            let value = originalValue.materializedPathValue
            let indexType = ValueType.finite(.union([.number, .range, .partialRange, .string]))
            let index = try rhs.evaluate(as: indexType, for: "index", in: context)
            if case let .path(path) = value.unwrapped(recursive: true).unpretransformed() {
                switch index {
                case let .number(distance):
                    guard let point = path.interpolatedPoint(at: distance) else {
                        throw RuntimeError(.invalidIndex(distance, range: 0 ..< 0), at: rhs.range)
                    }
                    if case .pretransformed = value.unwrapped(recursive: true) {
                        return .pretransformed(.point(point))
                    }
                    return .point(point)
                case let .range(range):
                    let result = Value.path(path.interpolated(
                        from: range.start, to: range.end, step: range.step, isCancelled: context.isCancelled
                    ))
                    if context.isCancelled() { throw EvaluationCancelled() }
                    if case .pretransformed = value.unwrapped(recursive: true) {
                        return .pretransformed(result)
                    }
                    return result
                default:
                    break
                }
            }
            switch index {
            case let .number(number):
                let index = Int(truncating: number as NSNumber)
                guard let member = value[index] else {
                    throw RuntimeError(.invalidIndex(number, range: value.indices), at: rhs.range)
                }
                return member
            case let .range(range):
                let indices = value.indices
                if !indices.contains(Int(truncating: range.start as NSNumber)) {
                    throw RuntimeError(.invalidIndex(range.start, range: indices), at: rhs.range)
                }
                let stride = range.stride ?? stride(
                    from: range.start,
                    through: range.stepIsPositive ? Double(indices.last ?? 0) : 0,
                    by: range.step ?? 1
                )
                return try .list(stride.map {
                    let index = Int(truncating: $0 as NSNumber)
                    guard let member = value[index] else {
                        throw RuntimeError(.invalidIndex($0, range: indices), at: rhs.range)
                    }
                    return member
                })
            default:
                if let member = try RuntimeError.wrap(
                    originalValue.member(index.stringValue, isCancelled: context.isCancelled), at: rhs.range
                ) {
                    return member
                }
                throw RuntimeError(.unknownMember(index.logDescription, of: value), at: rhs.range)
            }
        case let .import(expression, optionsBlock):
            let pathValue = try expression.evaluate(
                as: .string,
                for: Keyword.import.rawValue,
                in: context
            )
            let path = pathValue.stringValue
            context.sourceIndex = expression.range.lowerBound
            let options = try optionsBlock?.evaluateImportOptions(in: context) ?? [:]
            return try RuntimeError.wrap(context.importFile(at: path, options: options), at: expression.range)
        case let .ifelse(condition, body, else: elseBody):
            let oldChildren = context.state.children
            defer { context.state.children = oldChildren }
            try context.pushScope { context in
                let value = try condition.evaluate(
                    as: .boolean,
                    for: "if condition",
                    in: context
                )
                if value.boolValue {
                    try body.evaluate(in: context)
                } else if let elseBody {
                    try elseBody.evaluate(in: context)
                }
            }
            return .pretransformed(Array(context.state.children[oldChildren.count...]))
        case let .forloop(identifier, in: expression, block):
            let value = try expression.evaluateIterable(in: context)
            guard let sequence = value.sequenceValue else {
                throw RuntimeError(
                    .typeMismatch(
                        for: "loop bounds",
                        expected: .iterable,
                        got: value.type
                    ),
                    at: expression.range
                )
            }
            let oldChildren = context.state.children
            defer { context.state.children = oldChildren }
            for value in sequence {
                if context.isCancelled() {
                    throw EvaluationCancelled()
                }
                try context.pushScope { context in
                    if let name = identifier?.name {
                        context.define(name, as: .constant(value))
                    }
                    try block.evaluate(in: context)
                }
            }
            let values = Array(context.state.children[oldChildren.count...])
            return .list(values.map { .pretransformed($0) })
        case let .switchcase(condition, cases, else: elseBody):
            let oldChildren = context.state.children
            defer { context.state.children = oldChildren }
            try context.pushScope { context in
                var value = try condition.evaluate(
                    as: .any,
                    for: "switch condition",
                    in: context
                )
                if case let .enumCase(enumCase) = value.unwrapped(recursive: true).unpretransformed() {
                    if enumCase.candidates.count > 1 {
                        throw RuntimeError(enumCase.ambiguity, at: condition.range)
                    }
                    value = .enumCase(enumCase)
                }
                if let lastCaseBody = cases.last?.body {
                    for statement in lastCaseBody.statements {
                        if case let .command(identifier, nil) = statement.type,
                           identifier.name == "default"
                        {
                            throw RuntimeError(
                                .unknownSymbol("default", options: []),
                                at: identifier.range
                            )
                        }
                    }
                }
                let type = value.type
                let enumToCheck: (enumeration: Enum, name: String)? = if elseBody == nil,
                                                                         case let .enumCase(enumeration) = type,
                                                                         case let .enumCase(subject) = value
                {
                    (enumeration, subject.name)
                } else { nil }
                var handled = Set<String>()
                var selectedBody: Block?
                for caseStatement in cases {
                    let pattern = try caseStatement.pattern.evaluate(
                        as: .any,
                        for: "case pattern",
                        in: context
                    )
                    if let (enumeration, name) = enumToCheck {
                        let matches = try RuntimeError.wrap(
                            enumeration.matchingCaseNames(for: pattern), at: caseStatement.pattern.range
                        )
                        handled.formUnion(matches)
                        if selectedBody == nil, matches.contains(name) {
                            selectedBody = caseStatement.body
                        }
                        if handled.count == enumeration.names.count { break }
                        continue
                    }
                    if pattern.as(type)?.matches(value) != true {
                        switch pattern {
                        case let .range(range) where type.isSubtype(of: .numberOrAngle):
                            if !range.contains(value.doubleValue) {
                                continue
                            }
                        case let .tuple(values), let .list(values):
                            if !values.contains(where: {
                                $0.as(type)?.matches(value) == true
                            }) {
                                continue
                            }
                        default:
                            continue
                        }
                    }
                    try caseStatement.body.evaluate(in: context)
                    return
                }
                if let (enumeration, _) = enumToCheck, handled.count < enumeration.names.count {
                    let missing = enumeration.names.filter { !handled.contains($0) }
                        .map { "'\(enumeration.identity.name).\($0)'" }
                    let instruction = missing.count == 1 ? "Add a case" : "Add cases"
                    let names = missing.joinedAsList(conjunction: "and")
                    throw RuntimeError(.custom(
                        "Switch over enum '\(enumeration.identity.name)' is not exhaustive",
                        hint: "\(instruction) for \(names), or add an 'else' clause."
                    ), at: condition.range)
                }
                try (selectedBody ?? elseBody)?.evaluate(in: context)
            }
            return .pretransformed(Array(context.state.children[oldChildren.count...]))
        }
    }

    func evaluate(
        as type: ValueType,
        for name: String,
        index: Int = -1,
        in context: EvaluationContext
    ) throws -> Value {
        if case let .constrained(type, constraint) = type {
            let value = try evaluate(as: type, for: name, index: index, in: context)
            return try RuntimeError.wrap(constraint.validate(value), at: range)
        }
        let oldChildTypes = context.state.childTypes
        defer { context.state.childTypes = oldChildTypes }
        switch self.type {
        case .ifelse, .forloop, .switchcase:
            // Control-flow bodies are blocks, so evaluate their values in the
            // context supplied by the expression's consumer
            context.state.childTypes = type
        default:
            break
        }
        let value: Value, values: [(index: Int, value: Value)]
        do {
            if case let .tuple(expressions) = self.type {
                values = try evaluateParameters(expressions, in: context)
                if case let .tuple(types) = type, types.count == values.count {
                    return try .tuple(zip(values, types).map {
                        do {
                            if let value = try $0.value.as($1, in: context) {
                                return value
                            }
                            throw RuntimeErrorType.typeMismatch(
                                for: name,
                                index: $0.index,
                                expected: $1,
                                got: $0.value.typeForError
                            )
                        } catch let error as RuntimeErrorType {
                            throw RuntimeError(error, at: expressions[$0.index].range)
                        }
                    })
                }
                // A single collection can be an argument in its own right when the rest are optional.
                if values.count == 1, case let .tuple(types) = type, types.count > 1,
                   types.dropFirst().allSatisfy(\.isOptional),
                   let argument = try RuntimeError.wrap(values[0].value.as(types[0], in: context), at: range)
                {
                    return .tuple([argument])
                }
                value = .tuple(values.map(\.value))
            } else {
                value = try evaluate(in: context)
                values = []
            }
        } catch var error as RuntimeError {
            if case .unknownSymbol(let name, var options) = error.type {
                for case let .enumCase(enumeration) in type.subtypes {
                    options += enumeration.names
                }
                options += InfixOperator.allCases.map(\.rawValue)
                error = RuntimeError(.unknownSymbol(name, options: options), at: error.range)
            }
            throw error
        }
        if let value = try RuntimeError.wrap(value.as(type, in: context), at: range) {
            return value
        }
        switch (self.type, type) {
        case let (.tuple(expressions), .tuple(types)):
            if values.count > types.count {
                throw RuntimeError(.unexpectedArgument(
                    for: name,
                    max: types.count
                ), at: expressions[values[types.count].index].range)
            }
            let upperBound = expressions.last?.range.upperBound ?? range.upperBound
            throw RuntimeError(.missingArgument(
                for: name,
                index: values.count,
                type: types[values.count]
            ), at: upperBound ..< upperBound)
        case let (.tuple(expressions), .list(type)):
            return try .tuple(expressions.enumerated().map {
                try $1.evaluate(as: type, for: name, index: $0, in: context)
            })
        case let (.tuple(expressions), _) where expressions.count == 1:
            return try expressions[0].evaluate(as: type, for: name, in: context)
        case let (.tuple(expressions), type) where
            ValueType.color.isSubtype(of: type) && expressions.count > 4:
            throw RuntimeError(
                .unexpectedArgument(for: name, max: 4),
                at: expressions[4].range
            )
        case let (.tuple(expressions), type) where
            (ValueType.vector.isSubtype(of: type) ||
                ValueType.size.isSubtype(of: type) ||
                ValueType.point.isSubtype(of: type)) && expressions.count > 3:
            throw RuntimeError(
                .unexpectedArgument(for: name, max: 3),
                at: expressions[3].range
            )
        case let (.tuple(expressions), type) where
            ValueType.rotation.isSubtype(of: type) && expressions.count > 4:
            throw RuntimeError(
                .unexpectedArgument(for: name, max: 4),
                at: expressions[4].range
            )
        case let (.tuple(expressions), type) where
            ValueType.rotation.isSubtype(of: type) && expressions.count == 4 && values.count == 4:
            if !values[0].value.isConvertible(to: .halfturns) {
                throw RuntimeError(.typeMismatch(
                    for: name,
                    index: 0,
                    expected: .halfturns,
                    got: values[0].value.typeForError
                ), at: expressions[0].range)
            }
            let coordinates = values.dropFirst().map(\.value.axisCoordinate)
            if let coordinate = coordinates.firstIndex(of: nil) {
                let index = coordinate + 1
                throw RuntimeError(.typeMismatch(
                    for: name,
                    index: index,
                    expected: .number,
                    got: values[index].value.typeForError
                ), at: expressions[index].range)
            }
            let axis = Vector(coordinates.compactMap { $0 })
            guard !axis.isZero else {
                throw RuntimeError(
                    .zeroAxisVector,
                    at: expressions[1].range.lowerBound ..< expressions[3].range.upperBound
                )
            }
            throw RuntimeError(.typeMismatch(
                for: name,
                index: index,
                expected: type,
                got: value.typeForError
            ), at: range)
        case let (.tuple(expressions), type) where ValueType.rotation.isSubtype(of: type):
            if let index = values.firstIndex(where: {
                !$0.value.isConvertible(to: .halfturns)
            }) {
                throw RuntimeError(.typeMismatch(
                    for: name,
                    index: index,
                    expected: .halfturns,
                    got: values[index].value.typeForError
                ), at: expressions[index].range)
            }
            throw RuntimeError(.typeMismatch(
                for: name,
                index: index,
                expected: type,
                got: value.typeForError
            ), at: range)
        case let (.tuple(expressions), type) where expressions.count > 1:
            var value = value
            if InfixOperator(rawValue: name) == nil,
               PrefixOperator(rawValue: name) == nil
            {
                value = try expressions[0].evaluate(in: context)
                if value.isConvertible(to: type) {
                    var i = 0
                    var values = [value]
                    while value.isConvertible(to: type), i < expressions.count - 1 {
                        i += 1
                        try values.append(expressions[i].evaluate(in: context))
                        value = .tuple(values)
                    }
                    throw RuntimeError(
                        .unexpectedArgument(for: name, max: i),
                        at: expressions[i].range
                    )
                }
            }
            throw RuntimeError(.typeMismatch(
                for: name,
                index: index,
                expected: type,
                got: value.typeForError
            ), at: range)
        case let (_, .tuple(types)) where types.count > 1 && !types[1].isOptional:
            throw RuntimeError(
                .missingArgument(for: name, index: 1, type: types[1]),
                at: range.upperBound ..< range.upperBound
            )
        case (_, .void):
            throw RuntimeError(.unexpectedArgument(for: name, max: 0), at: range)
        default:
            throw RuntimeError(.typeMismatch(
                for: name,
                index: index,
                expected: type,
                got: value.typeForError
            ), at: range)
        }
    }
}

private extension Expression {
    var importCount: Int { type.importCount }

    func usesSymbol(_ name: String) -> Bool {
        type.usesSymbol(name)
    }
}

private extension ExpressionType {
    var importCount: Int {
        switch self {
        case .number, .string, .color, .identifier:
            0
        case let .block(_, block):
            block.importCount
        case let .tuple(expressions):
            expressions.reduce(0) { $0 + $1.importCount }
        case let .prefix(_, expression), let .member(expression, _):
            expression.importCount
        case let .infix(lhs, _, rhs), let .subscript(lhs, rhs):
            lhs.importCount + rhs.importCount
        case let .import(expression, options):
            1 + expression.importCount + (options?.importCount ?? 0)
        case let .ifelse(condition, body, else: elseBody):
            condition.importCount + body.importCount + (elseBody?.importCount ?? 0)
        case let .forloop(_, in: expression, block):
            expression.importCount + block.importCount
        case let .switchcase(expression, cases, else: elseBody):
            expression.importCount + cases.reduce(0) {
                $0 + $1.pattern.importCount + $1.body.importCount
            } + (elseBody?.importCount ?? 0)
        }
    }

    func usesSymbol(_ name: String) -> Bool {
        switch self {
        case .number, .string, .color:
            false
        case let .identifier(identifier):
            identifier == name
        case let .block(identifier, block):
            identifier.name == name || block.usesSymbol(name)
        case let .tuple(expressions):
            expressions.contains { $0.usesSymbol(name) }
        case let .prefix(_, expression):
            expression.usesSymbol(name)
        case let .infix(lhs, _, rhs), let .subscript(lhs, rhs):
            lhs.usesSymbol(name) || rhs.usesSymbol(name)
        case let .member(expression, _):
            expression.usesSymbol(name)
        case .import:
            true
        case let .ifelse(condition, body, else: elseBody):
            condition.usesSymbol(name) || body.usesSymbol(name) ||
                elseBody?.usesSymbol(name) == true
        case let .forloop(_, in: expression, block):
            expression.usesSymbol(name) || block.usesSymbol(name)
        case let .switchcase(expression, cases, else: elseBody):
            expression.usesSymbol(name) || cases.contains {
                $0.pattern.usesSymbol(name) || $0.body.usesSymbol(name)
            } || elseBody?.usesSymbol(name) == true
        }
    }
}
