//
//  EvaluationContext.swift
//  ShapeScript
//
//  Created by Nick Lockwood on 18/12/2018.
//  Copyright © 2018 Nick Lockwood. All rights reserved.
//

import Euclid
import Foundation

#if canImport(CoreGraphics)
import CoreGraphics
#endif

#if canImport(CoreText)
import CoreText
#endif

#if canImport(SceneKit)
import SceneKit
import SceneKit.ModelIO
#endif

// MARK: Implementation

public struct SourceLocation: Hashable, Sendable {
    public let line: Int
    public let file: URL?
    private let column: Int?

    public init(at line: Int, in file: URL?) {
        self.init(at: line, column: nil, in: file)
    }

    fileprivate init(at line: Int, column: Int?, in file: URL?) {
        self.line = line
        self.file = file
        self.column = column
    }

    public static func == (lhs: SourceLocation, rhs: SourceLocation) -> Bool {
        lhs.line == rhs.line && lhs.file == rhs.file
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(line)
        hasher.combine(file)
    }

    public func range(in source: String) -> SourceRange {
        source.range(ofLine: line)
    }

    fileprivate func diagnosticRange(in source: String) -> SourceRange {
        let range = range(in: source)
        let line = source[range]
        let start = column.flatMap {
            source.index(range.lowerBound, offsetBy: $0 - 1, limitedBy: range.upperBound)
        } ?? line.drop(while: \.isWhitespace).startIndex
        let token = source[start ..< range.upperBound].prefix {
            $0.isLetter || $0.isNumber || $0 == "_"
        }
        return token.isEmpty ? start ..< range.upperBound : start ..< token.endIndex
    }
}

struct BlockState: Hashable {
    var children = [Value]()
    var optionValues = [String: Value]()
    var material: Material = .default
    var transform = Transform.identity
    var childTransform = Transform.identity
    var childTypes: ValueType = .mesh
    var name: String = ""
    var detail: Int = 16
    var smoothing: Angle?
    var miterLimit: MiterLimit?
    var font: String = ""
    var opacity: Double = 1
    var baseURL: URL?
}

extension BlockState {
    init(from context: EvaluationContext) {
        self = context.state
        self.optionValues = context.localOptionValues
    }
}

final class EvaluationContext {
    final class CallState {
        var depth = 0
        var results = [CallResult]()
        var range: SourceRange?
        var active = [Call]()
    }

    private final class ImportCache {
        enum Import {
            case program(Program)
            case geometry(Geometry)
            case svg(SVGDocument)
            case value(Value)
        }

        var fonts: [String] {
            store.values.compactMap {
                switch $0 {
                case let .value(.font(name)): name
                default: nil
                }
            }
        }

        var store = [URL: Import]()
        var warnings = [String]()
    }

    private weak var delegate: EvaluationDelegate?
    private let evaluationProgress: EvaluationProgress?
    private var symbols: Symbols = .root
    var userSymbols: Symbols = [:]
    var options: Options = [:]
    private(set) var localOptionValues: [String: Value] = [:]
    var isInlineText: Bool { state.childTypes == .text && options["size"] != nil }
    private let documentURL: URL?
    private let importCache: ImportCache
    private var importStack: [URL]
    var warnings: [String] { importCache.warnings }

    func warn(_ message: String, at location: SourceLocation? = nil) {
        let location = location ?? sourceLocation()
        let line = location.map { " on line \($0.line)" } ?? ""
        let file = location?.file.flatMap { $0 == documentURL ? nil : "\($0.lastPathComponent): " } ?? ""
        let message = "\(file)\(message)\(line)."
        if !importCache.warnings.contains(message) {
            importCache.warnings.append(message)
        }
    }

    let preview: Bool
    let geometryCache: GeometryCache?
    let isCancelled: CancellationHandler

    var source: String
    var sourceIndex: String.Index?
    var state = BlockState()
    private(set) var capturesPointDetail = false
    var background: MaterialProperty?
    var namedObjects: [String: Geometry] = [:]
    var random: RandomSequence

    let callState: CallState

    var sourceLocation: @Sendable () -> SourceLocation? {
        { [sourceIndex, source, baseURL = state.baseURL] in
            sourceIndex.map {
                let (line, column) = source.lineAndColumn(at: $0)
                return SourceLocation(at: line, column: column, in: baseURL)
            }
        }
    }

    func runtimeError(_ type: RuntimeErrorType, at location: SourceLocation?) -> Error {
        guard let location else { return type }
        if location.file == state.baseURL {
            return RuntimeError(type, at: location.diagnosticRange(in: source))
        }
        guard let url = location.file, case let .program(program)? = importCache.store[url] else {
            return type
        }
        let error = RuntimeError(type, at: location.diagnosticRange(in: program.source))
        return RuntimeErrorType.importError(ProgramError(error), for: url, in: program.source)
    }

    init(
        source: String,
        fileURL: URL? = nil,
        preview: Bool = false,
        delegate: EvaluationDelegate?,
        evaluationProgress: EvaluationProgress? = nil,
        geometryCache: GeometryCache? = nil,
        isCancelled: @escaping CancellationHandler = { false }
    ) {
        self.source = source
        self.documentURL = fileURL
        self.geometryCache = geometryCache
        self.preview = preview
        self.delegate = delegate
        self.evaluationProgress = evaluationProgress
        self.isCancelled = isCancelled
        self.importCache = ImportCache()
        self.importStack = []
        self.callState = CallState()
        self.random = RandomSequence(seed: 0)
    }

    private init(parent: EvaluationContext) {
        // preserve
        self.source = parent.source
        self.documentURL = parent.documentURL
        self.sourceIndex = parent.sourceIndex
        self.geometryCache = parent.geometryCache
        self.preview = parent.preview
        self.state = parent.state
        self.delegate = parent.delegate
        self.evaluationProgress = parent.evaluationProgress
        self.isCancelled = parent.isCancelled
        self.symbols = parent.symbols
        self.userSymbols = parent.userSymbols
        self.importCache = parent.importCache
        self.importStack = parent.importStack
        self.callState = parent.callState
        self.namedObjects = parent.namedObjects
        self.random = parent.random
        // root-only
        self.background = parent.background
        // opacity is cumulative
        state.opacity = parent.state.material.opacity?.color?.alpha ?? parent.state.opacity
        // reset
        state.name = ""
        state.transform = .identity
        state.childTransform = .identity
        state.children = []
    }

    func push(_ type: BlockType) -> EvaluationContext {
        let new = EvaluationContext(parent: self)
        new.state.childTypes = type.childTypes
        new.capturesPointDetail = type.capturesPointDetail
        new.symbols = type.symbols
        new.options = type.options
        for (name, symbol) in type.symbols where Symbols.global[name] == nil {
            if case .placeholder = symbol.getter {
                continue
            }
            if let userSymbol = new.userSymbols[name], symbol.isCommand {
                new.userSymbols[name] = SymbolPair(getter: userSymbol.getter, setter: symbol.setter)
            } else {
                new.userSymbols[name] = nil
            }
        }
        if type.childTypes == .text {
            new.symbols["text"] = Symbols.inlineText
            if state.childTypes == .text {
                for (name, value) in localOptionValues where type.options[name] != nil {
                    // The outer offset places the whole layout. Each inline offset places a run.
                    new.define(name, as: name == "offset" && !isInlineText ? nil : .option(value))
                }
            }
        }
        return new
    }

    func pushScope(_ block: (EvaluationContext) throws -> Void) rethrows {
        let oldSourceIndex = sourceIndex
        let oldSymbols = userSymbols
        let oldOptionValues = localOptionValues
        defer {
            sourceIndex = oldSourceIndex
            userSymbols = oldSymbols.merging(userSymbols.filter {
                if case .option = $0.value.getter, options[$0.key] != nil {
                    return true
                }
                return false
            }) { $1 }
            localOptionValues = oldOptionValues.merging(localOptionValues.filter {
                options[$0.key] != nil
            }) { $1 }
        }
        try block(self)
    }

    func pushDefinition(symbols: Symbols = .definition) -> EvaluationContext {
        let new = EvaluationContext(parent: self)
        new.state.name = state.name
        new.namedObjects = namedObjects
        new.state.transform = state.transform
        new.state.opacity = state.opacity
        new.state.childTypes = ValueType.any
        new.symbols = symbols
        return new
    }

    func apply(_ state: BlockState) {
        let localState = self.state
        self.state = state
        self.state.children = localState.children
        self.state.childTransform = localState.childTransform
        self.state.childTypes = localState.childTypes
        for (name, value) in state.optionValues {
            define(name, as: .option(value))
        }
        define("children", as: .constant(.list(state.children)))
    }
}

extension EvaluationContext {
    static let altNames = ["colour": "color", "centre": "center", "grey": "gray", "mitreLimit": "miterLimit"]

    func symbol(for name: String) -> SymbolPair? {
        if let symbol = userSymbols[name] ?? symbols[name] ?? Symbols.global[name] {
            return symbol
        }
        if let name = Self.altNames[name] {
            return symbol(for: name)
        }
        return nil
    }

    /// Returns a command setter unless the name is shadowed by a concrete value.
    func commandSetter(for name: String) -> Symbol? {
        guard let symbol = symbol(for: name) else {
            return nil
        }
        switch symbol.getter {
        case .constant, .option, .enumeration:
            return nil
        case .function, .property, .block, .placeholder:
            return symbol.setter
        }
    }

    func define(_ name: String, as symbol: SymbolPair?) {
        if case let .option(value)? = symbol?.getter {
            localOptionValues[name] = value
        } else {
            localOptionValues[name] = nil
        }
        if let symbol,
           !symbol.isCommand,
           let setter = symbols[name] ?? Symbols.global[name],
           setter.isCommand
        {
            userSymbols[name] = SymbolPair(getter: symbol.getter, setter: setter.setter)
        } else {
            userSymbols[name] = symbol
        }
    }

    var allSymbols: Symbols {
        Symbols.global.merging(symbols) { $1 }.merging(userSymbols) { $1 }
    }

    private func symbolNames(where matches: (SymbolPair) -> Bool) -> [String] {
        let symbols = allSymbols
        let aliases = Self.altNames.keys.sorted().filter { name in
            symbols[name] == nil && symbol(for: name).map(matches) == true
        }
        return symbols.filter { matches($1) }.keys + aliases
    }

    /// Symbols that can be used in an expression (i.e. that return a value)
    var expressionSymbols: [String] {
        symbolNames(where: \.isExpression) + ["else"]
    }

    /// Symbols that can be used as a command (i.e. that accept an argument)
    var commandSymbols: [String] {
        symbolNames(where: \.isCommand) + Keyword.allCases.map(\.rawValue)
    }

    /// Return a symbol's script value, including an explicit `none`.
    func value(for name: String) -> Value? {
        if options[name] != nil {
            return localOptionValues[name]
        }
        return switch symbol(for: name)?.getter {
        case let .constant(value), let .option(value):
            value
        case .function, .property, .block, .placeholder, .enumeration, nil:
            nil
        }
    }
}

// MARK: Debugging

extension EvaluationContext {
    func debugLog(_ values: [AnyHashable]) {
        delegate?.debugLog(values)
    }
}

// MARK: External file access

enum FileSizeLimit {
    static let shape = 8 * 1024 * 1024
    static let text = 16 * 1024 * 1024
    static let json = 16 * 1024 * 1024
    static let image = 64 * 1024 * 1024
    static let mesh = 128 * 1024 * 1024
}

enum FileError: Error, LocalizedError {
    case sizeUnavailable(URL)
    case tooLarge(URL, maximumSize: Int)

    var errorDescription: String? {
        switch self {
        case let .sizeUnavailable(url):
            return "Unable to determine size of '\(url.displayName)'"
        case let .tooLarge(url, maximumSize):
            let limit = ByteCountFormatter.string(fromByteCount: Int64(maximumSize), countStyle: .file)
            return "File '\(url.displayName)' exceeds the \(limit) size limit"
        }
    }
}

extension URL {
    var isUndownloadedUbiquitousFile: Bool {
        #if os(macOS) || os(iOS)
        (try? resourceValues(forKeys: [
            .ubiquitousItemDownloadingStatusKey,
        ]).ubiquitousItemDownloadingStatus) == .notDownloaded
        #else
        false
        #endif
    }

    /// Read a resolved texture file or the byte range supplied by SceneKit for a USDZ image.
    func readTextureData(referencedBy resource: URL) throws -> Data {
        let query = URLComponents(url: resource, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if resource.pathExtension.lowercased() == "usdz", !query.isEmpty {
            guard let offset = query.first(where: { $0.name == "offset" })?.value.flatMap(UInt64.init),
                  let size = query.first(where: { $0.name == "size" })?.value.flatMap(Int.init), size >= 0
            else { throw CocoaError(.fileReadCorruptFile) }
            guard size <= FileSizeLimit.image else {
                throw FileError.tooLarge(self, maximumSize: FileSizeLimit.image)
            }
            let file = try FileHandle(forReadingFrom: self)
            defer { try? file.close() }
            try file.seek(toOffset: offset)
            guard let data = try file.read(upToCount: size), data.count == size else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return data
        }
        try validateFileSize(limit: FileSizeLimit.image)
        return try Data(contentsOf: self)
    }

    func validateFileSize(limit: Int) throws {
        let values = try resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize else {
            throw FileError.sizeUnavailable(self)
        }
        guard size <= limit else {
            throw FileError.tooLarge(self, maximumSize: limit)
        }
    }
}

private extension String {
    var filePathVariants: [String] {
        let expandedPath = NSString(string: self).expandingTildeInPath
        guard contains("/") || contains(":") else {
            return [expandedPath]
        }

        let swappedPath = String(map {
            switch $0 {
            case "/": ":"
            case ":": "/"
            default: $0
            }
        })
        let expandedSwappedPath = NSString(string: swappedPath).expandingTildeInPath
        return expandedSwappedPath == expandedPath ? [expandedPath] : [expandedPath, expandedSwappedPath]
    }
}

private extension URL {
    init?(fileURLWithPath path: String, relativeTo resolvedPath: String, resolvedBy resolvedURL: URL) {
        guard !NSString(string: path).isAbsolutePath else {
            self.init(fileURLWithPath: path)
            return
        }

        var baseURL = resolvedURL
        let componentCount = resolvedPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .count
        for _ in 0 ..< componentCount {
            baseURL.deleteLastPathComponent()
        }
        self.init(fileURLWithPath: path, relativeTo: baseURL)
    }
}

extension EvaluationContext {
    func resolveURL(for path: String) throws -> URL {
        let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            // TODO: should this be a different error type, like "empty path not allowed"?
            throw RuntimeErrorType.fileNotFound(for: path, at: nil)
        }
        let fileManager = FileManager.default
        let paths = path.filePathVariants.map { expandedPath in
            state.baseURL.map {
                URL(fileURLWithPath: expandedPath, relativeTo: $0).path
            } ?? expandedPath
        }
        func resolve(_ path: String) -> URL {
            delegate?.resolveURL(for: path) ?? URL(fileURLWithPath: path)
        }
        guard let firstPath = paths.first else {
            throw RuntimeErrorType.fileNotFound(for: path, at: nil)
        }
        let firstURL = resolve(firstPath)
        let url: URL = if firstURL.isUndownloadedUbiquitousFile || fileManager.fileExists(atPath: firstURL.path) {
            firstURL
        } else {
            paths.dropFirst().first { path in
                guard let url = URL(fileURLWithPath: path, relativeTo: firstPath, resolvedBy: firstURL) else {
                    return false
                }
                return url.isUndownloadedUbiquitousFile || fileManager.fileExists(atPath: url.path)
            }.map(resolve) ?? firstURL
        }
//        try? fileManager.evictUbiquitousItem(at: url) // Handy for testing
        // TODO: move this logic out of EvaluationContext into delegate
        // so we can more easily mock the filesystem for testing purposes
        let isRemote = url.isUndownloadedUbiquitousFile
        #if targetEnvironment(simulator) || !os(iOS)
        // macOS/Linux/Windows can check for existence of files even without access permission
        guard isRemote || fileManager.fileExists(atPath: url.path) else {
            throw RuntimeErrorType.fileNotFound(for: path, at: url)
        }
        #endif
        let directory = url.deletingLastPathComponent()
        guard isRemote || fileManager.isReadableFile(atPath: url.path) else {
            throw RuntimeErrorType.fileAccessRestricted(for: path, at: directory)
        }
        guard isRemote || fileManager.fileExists(atPath: url.path) else {
            throw RuntimeErrorType.fileNotFound(for: path, at: url)
        }
        #if os(macOS) || os(iOS)
        // TODO: Make this interface asynchronous instead of blocking
        if isRemote {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
            var url = url
            let start = CFAbsoluteTimeGetCurrent()
            let timeout: TimeInterval = 30
            while url.isUndownloadedUbiquitousFile, !isCancelled() {
                if CFAbsoluteTimeGetCurrent() - start > timeout {
                    throw RuntimeErrorType.fileTimedOut(for: path, at: url)
                }
                Thread.sleep(forTimeInterval: 0.1)
                url.removeAllCachedResourceValues()
            }
        }
        #endif
        return url
    }

    var fontNames: [String] {
        var options = [String]()
        #if canImport(CoreGraphics) && canImport(CoreText)
        options += CTFontManagerCopyAvailablePostScriptNames() as? [String] ?? []
        options += CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
        options = options.map { CGFont($0 as CFString)?.fullName as String? ?? $0 } + importCache.fonts
        #endif
        return Array(Set(options)).sorted()
    }

    var currentFont: String {
        value(for: "font")?.stringValue ?? state.font
    }

    func resolveFont(_ name: String, at location: SourceLocation? = nil) throws -> String {
        try resolveFont(name, at: location, fallback: nil)
    }

    func resolveStyledFont(_ name: String, at location: SourceLocation? = nil) throws -> String {
        try resolveFont(name, at: location) { try self.fontWithStyleModifiers($0, at: location) }
    }

    private func resolveFont(
        _ name: String,
        at location: SourceLocation?,
        fallback: ((String) throws -> String?)?
    ) throws -> String {
        let name = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
        if let font = try matchingFont(name, at: location) {
            return font
        }
        #if canImport(CoreGraphics) && canImport(CoreText)
        guard !name.isEmpty else {
            throw RuntimeErrorType.unknownValue(name, name: "font", options: fontNames)
        }
        for family in CTFont.familyNames(in: name) {
            if family != name, let font = try matchingFont(family, at: location) {
                return font
            }
            if let font = try fallback?(family) {
                return font
            }
        }
        warn("Unknown font '\(name)'", at: location)
        return ""
        #else
        return name
        #endif
    }

    private func matchingFont(_ name: String, at location: SourceLocation?) throws -> String? {
        if URL(fileURLWithPath: name).isFontFile {
            guard case let .font(fullName) = try importFile(at: name, warningLocation: location) else {
                preconditionFailure()
            }
            return fullName
        }
        #if canImport(CoreGraphics) && canImport(CoreText)
        let name = CTFont.unquotedFamilyName(name)
        guard !name.isEmpty else { return nil }
        if let imported = importCache.fonts.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            return imported
        }
        return CTFont.matching(name, size: 1).map { CTFontCopyFullName($0) as String }
        #else
        return nil
        #endif
    }

    private func fontWithStyleModifiers(_ name: String, at location: SourceLocation?) throws -> String? {
        #if canImport(CoreText)
        let modifiers: [String: CTFontSymbolicTraits] = [
            "normal": [], "regular": [],
            "bold": .traitBold, "italic": .traitItalic, "oblique": .traitItalic,
        ]
        var words = name.split(whereSeparator: \.isWhitespace)
        var styles = [CTFontSymbolicTraits]()
        while let word = words.last, let trait = modifiers[word.lowercased()] {
            styles.append(trait)
            words.removeLast()
        }
        let baseName = words.last.map { String(name[..<$0.endIndex]) } ?? ""
        let base: String
        if baseName.lowercased() == "default" {
            base = ""
            if styles.isEmpty { return base }
        } else if styles.isEmpty {
            return nil
        } else if baseName.isEmpty {
            base = currentFont
        } else {
            guard let font = try matchingFont(baseName, at: location) else { return nil }
            if font.isEmpty { return font }
            base = font
        }

        let font = CTFontCreateWithName(base as CFString, 1, nil)
        let styleMask: CTFontSymbolicTraits = [.traitBold, .traitItalic]
        var style = CTFontGetSymbolicTraits(font).intersection(styleMask)
        for trait in styles.reversed() {
            style = trait.isEmpty ? [] : style.union(trait)
        }
        if let styled = font.withTraits(style, mask: styleMask) {
            return CTFontCopyFullName(styled) as String
        }
        let requested = name.dropFirst(baseName.count).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        warn("Font '\(CTFontCopyFullName(font))' does not support style '\(requested)'", at: location)
        return base
        #else
        return nil
        #endif
    }

    func discoveredImports(count: Int) {
        evaluationProgress?.discoveredImports(count: count)
    }

    func importGeometry(at url: URL) throws -> Geometry? {
        if isCancelled() { throw CancellationError() }
        if let geometry = try delegate?.importGeometry(for: url) {
            // Allow delegate to implement alternative loading mechanism, e.g. hard-coded geometry for testing
            return geometry
        }
        var url = url
        var isDirectory: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        if isDirectory.boolValue {
            let newURL = url.appendingPathComponent(url.lastPathComponent)
            if FileManager.default.fileExists(atPath: newURL.path) {
                url = newURL
            }
        }
        switch ImportType(url) {
        case .csg:
            guard !importStack.contains(url) else {
                throw RuntimeErrorType.circularImport(for: url)
            }
            importStack.append(url)
            defer { importStack.removeLast() }
            try url.validateFileSize(limit: FileSizeLimit.text)
            let context = push(.group)
            context.state.smoothing = nil
            return try Geometry(csgString: String(contentsOf: url), at: url, context: context)
        case .wavefront:
            try url.validateFileSize(limit: FileSizeLimit.mesh)
            let source = try String(contentsOf: url)
            func loadMaterials() throws -> [String: Material] {
                var materials = [String: Material]()
                var materialLibraries = [String]()
                #if canImport(SceneKit)
                let scene: SCNScene?
                do {
                    guard let source = SCNSceneSource(url: url, options: [.flattenScene: false]) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    scene = try source.scene(options: [.flattenScene: false], isCancelled: isCancelled)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    scene = nil
                }
                if let scene {
                    try resolveTextures(in: scene.rootNode, relativeTo: url)
                    scene.rootNode.enumerateChildNodes { node, stop in
                        if isCancelled() { return stop.pointee = true }
                        for material in node.geometry?.materials ?? [] {
                            if let name = material.name { materials[name] = Material(material) }
                        }
                    }
                    if isCancelled() { throw CancellationError() }
                }
                #endif
                for line in source.components(separatedBy: .newlines) {
                    if isCancelled() { throw CancellationError() }
                    let parts = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                        .split(whereSeparator: \.isWhitespace)
                    guard parts.first == "mtllib" else { continue }
                    let directory = url.deletingLastPathComponent()
                    let joined = parts.dropFirst().joined(separator: " ")
                    let names = FileManager.default.fileExists(atPath: directory.appendingPathComponent(joined).path) ?
                        [joined] : parts.dropFirst().map(String.init)
                    for name in names {
                        let resource = directory.appendingPathComponent(name)
                        do {
                            let resolved = try resolveURL(for: resource.path)
                            try resolved.validateFileSize(limit: FileSizeLimit.text)
                            try materialLibraries.append(String(contentsOf: resolved))
                        } catch RuntimeErrorType.fileNotFound {
                            continue
                        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                            continue
                        } catch let error as CocoaError where error.code == .fileReadNoPermission {
                            throw RuntimeErrorType.fileAccessRestricted(for: resource.path, at: directory)
                        }
                    }
                }
                #if canImport(SceneKit)
                // Load through Euclid after resolving external resources so its OBJ
                // opacity corrections also apply to named objects and fragments.
                let mesh: Mesh?
                do {
                    mesh = try Mesh(url: url, isCancelled: isCancelled)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    mesh = nil
                }
                if let mesh {
                    let node = try SCNNode(geometry: SCNGeometry(triangles: mesh, isCancelled: isCancelled))
                    try resolveTextures(in: node, relativeTo: url)
                    for material in node.geometry?.materials ?? [] {
                        if isCancelled() { throw CancellationError() }
                        if let name = material.name { materials[name] = Material(material) }
                    }
                }
                #endif
                try materials.restoreOBJColors(from: materialLibraries.joined(separator: "\n"))
                return materials
            }
            if let geometry = try Geometry.namedOBJ(source, materials: loadMaterials(), isCancelled: isCancelled) {
                return geometry
            }
            fallthrough
        case .stereolithography, .object, .polygon:
            let mesh = try loadMesh(at: url) {
                switch $0 {
                case let color as Color:
                    Material(color: color)
                #if canImport(SceneKit)
                case let scnMaterial as SCNMaterial:
                    Material(scnMaterial)
                case let mdlMaterial as MDLMaterial:
                    Material(mdlMaterial)
                #endif
                default:
                    nil
                }
            }
            return Geometry(
                type: .mesh(mesh),
                name: nil,
                transform: .identity,
                material: .default,
                smoothing: nil,
                children: [],
                sourceLocation: nil
            )
        case .svg, .shape, .text, .json, .image, .font, .model, .unknown:
            break
        }
        #if canImport(SceneKit)
        let options: [SCNSceneSource.LoadingOption: Any] = [
            .flattenScene: false,
            .createNormalsIfAbsent: true,
            .convertToYUp: true,
            .preserveOriginalTopology: true,
            .assetDirectoryURLs: [url.deletingLastPathComponent()],
        ]
        let nativeSceneData: Data?
        if url.pathExtension.lowercased() == "dae" {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let archive = data.starts(with: Data("bplist00".utf8))
                ? (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
                : nil
            nativeSceneData = archive?["$archiver"] as? String == "SCNKeyedArchiver" ? data : nil
        } else {
            nativeSceneData = nil
        }
        let source: SCNSceneSource? = if let nativeSceneData {
            // Let SceneKit identify the archive by its contents rather than the misleading extension.
            SCNSceneSource(data: nativeSceneData, options: options)
        } else {
            SCNSceneSource(url: url, options: options)
        }
        guard let source else { throw CocoaError(.fileReadCorruptFile) }
        let scene = try source.scene(options: options, isCancelled: isCancelled)
        try resolveTextures(in: scene.rootNode, relativeTo: url)
        // Native SCN archives store linear vertex RGB. Legacy iOS DAE exports instead use
        // SceneKit's compiled scene format with the same sRGB vertex values as COLLADA exports.
        if nativeSceneData == nil {
            scene.rootNode.prepareImportedVertexColors(fileExtension: url.pathExtension)
        }
        scene.rootNode.prepareImportedUSDColors(fileExtension: url.pathExtension)
        return try Geometry(scene.rootNode, isCancelled: isCancelled)
        #else
        return nil
        #endif
    }

    #if canImport(SceneKit)

    /// Resolve model assets through the document delegate, just like explicit texture imports.
    /// This restores security-scoped access and registers the files for change monitoring.
    func resolveTextures(in node: SCNNode, relativeTo modelURL: URL) throws {
        if isCancelled() { throw CancellationError() }
        for material in node.geometry?.materials ?? [] {
            for property in [
                material.diffuse,
                material.transparent,
                material.normal,
                material.emission,
                material.metalness,
                material.roughness,
            ] {
                let resource: URL
                switch property.contents {
                case let url as URL:
                    guard url.isFileURL else { continue }
                    resource = url
                case let path as String:
                    if let url = URL(string: path), url.isFileURL {
                        resource = url
                    } else {
                        resource = URL(fileURLWithPath: path, relativeTo: modelURL.deletingLastPathComponent())
                    }
                default:
                    continue
                }
                let resolved = try resolveURL(for: resource.path)
                do {
                    // Load while access is active, preserving embedded USDZ texture ranges.
                    property.contents = try resolved.readTextureData(referencedBy: resource)
                } catch let error as CocoaError where error.code == .fileReadNoPermission {
                    throw RuntimeErrorType.fileAccessRestricted(
                        for: resource.path,
                        at: resolved.deletingLastPathComponent()
                    )
                }
            }
        }
        for child in node.childNodes {
            try resolveTextures(in: child, relativeTo: modelURL)
        }
    }

    #endif

    private func loadMesh(
        at url: URL,
        materialLookup: @escaping @Sendable (AnyHashable?) -> Material?
    ) throws -> Mesh {
        try url.validateFileSize(limit: FileSizeLimit.mesh)
        if url.pathExtension.lowercased() == "obj",
           url.deletingLastPathComponent().pathExtension.lowercased() == "obj",
           let mesh = try Mesh(objString: String(contentsOf: url), isCancelled: isCancelled)
        {
            return mesh
        }
        do {
            return try Mesh(url: url, isCancelled: isCancelled, materialLookup: materialLookup)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error where url.pathExtension.lowercased() == "obj" {
            let string = try String(contentsOf: url)
            guard let mesh = try Mesh(objString: string, isCancelled: isCancelled) else {
                throw error
            }
            return mesh
        }
    }

    func importSVG(at url: URL, options: SVGImportOptions, trackProgress: Bool = true) throws -> Geometry {
        if trackProgress { evaluationProgress?.beginImport() }
        defer { if trackProgress { evaluationProgress?.completeUnit() } }
        do {
            let document: SVGDocument
            if case let .svg(cached) = importCache.store[url] {
                document = cached
            } else {
                try url.validateFileSize(limit: FileSizeLimit.text)
                document = try SVGDocument(data: Data(contentsOf: url), isCancelled: isCancelled)
                importCache.store[url] = .svg(document)
            }
            let geometry = try document.geometry(
                options: options,
                material: state.material,
                fileURL: url,
                isCancelled: isCancelled
            ) {
                self.warn($0, at: SourceLocation(at: $1, in: url))
            }
            return options.csg ? geometry : geometry.with(
                transform: .identity, material: state.material, smoothing: state.smoothing,
                sourceLocation: sourceLocation
            )
        } catch let error as SVGImportError {
            if case let .missingElement(id, options) = error {
                let hint = id.bestMatches(in: options).map { "#\($0)" }.suggestionHint
                throw RuntimeErrorType.custom("\(error.message) in file '\(url.lastPathComponent)'", hint: hint)
            }
            if case let .invalidDocument(message, hint, line, column) = error,
               let source = try? String(contentsOf: url)
            {
                let error = ProgramError(message: message, hint: hint, line: line, column: column, in: source)
                throw RuntimeErrorType.importError(error, for: url, in: source)
            }
            throw RuntimeErrorType.fileParsingError(
                for: url.lastPathComponent,
                at: url,
                message: error.localizedDescription
            )
        } catch {
            if isCancelled() { throw CancellationError() }
            throw RuntimeErrorType.fileError(error, for: url.lastPathComponent, at: url)
        }
    }

    func importOpenSCADSurface(
        _ file: String,
        relativeTo source: URL?,
        centered: Bool,
        inverted: Bool,
        warningLocation: SourceLocation
    ) throws -> Mesh {
        evaluationProgress?.beginImport()
        defer { evaluationProgress?.completeUnit() }
        do {
            let path = file.isEmpty ? file : URL(fileURLWithPath: file, relativeTo: source).path
            let url = try resolveURL(for: path)
            try url.validateFileSize(limit: FileSizeLimit.image)
            return try .openSCADSurface(
                data: Data(contentsOf: url), centered: centered, inverted: inverted, isCancelled: isCancelled
            )
        } catch {
            if error is CancellationError || isCancelled() { throw CancellationError() }
            let message = (error as? RuntimeErrorType).map {
                RuntimeError($0, at: file.startIndex ..< file.startIndex).message
            } ?? error.localizedDescription
            warn("Cannot load surface '\(file)': \(message)", at: warningLocation)
            return .empty
        }
    }

    private func selectGeometry(named name: String, in roots: [Geometry], fileURL: URL) throws -> Geometry {
        let (matches, names) = try Geometry.findNamedElements(name, in: roots, isCancelled: isCancelled)
        guard let selected = matches.first else {
            let hint = name.bestMatches(in: names.sorted()).map { "#\($0)" }.suggestionHint
            throw RuntimeErrorType.custom(
                "Geometry '#\(name)' not found in file '\(fileURL.lastPathComponent)'", hint: hint
            )
        }
        guard matches.count == 1 else {
            throw RuntimeErrorType.custom(
                "Geometry '#\(name)' is ambiguous in file '\(fileURL.lastPathComponent)'",
                hint: "More than one geometry has this name. Give each geometry a unique name."
            )
        }
        return selected
    }

    func importFile(
        at path: String,
        options: [String: Value] = [:],
        warningLocation: SourceLocation? = nil
    ) throws -> Value {
        let reference = ImportFileReference(path)
        let url: URL
        do {
            url = try resolveURL(for: reference.path)
        } catch let error as RuntimeErrorType {
            guard case .fileNotFound = error else { throw error }
            evaluationProgress?.beginImport()
            defer { evaluationProgress?.completeUnit() }
            switch ImportType(URL(fileURLWithPath: path)) {
            case .image:
                warn("Texture '\(path)' not found", at: warningLocation)
                return .texture(nil)
            case .font:
                warn("Font file '\(path)' not found", at: warningLocation)
                return .font("")
            default:
                throw error
            }
        }
        if ImportType(url) == .svg {
            return try .mesh(importSVG(at: url, options: .init(id: reference.id, detail: state.detail)))
        }
        return try importFile(at: url, named: reference.path, options: options, fragment: reference.id)
    }

    func importFile(
        at url: URL,
        named path: String,
        options: [String: Value] = [:],
        fragment: String? = nil
    ) throws -> Value {
        if let fragment {
            let roots: [Geometry]
            if ImportType(url) == .shape {
                let context = push(.group)
                _ = try context.importFile(at: url, named: path, options: options)
                roots = context.state.children.compactMap { $0.value as? Geometry }
            } else if case let .mesh(geometry) = try importFile(at: url, named: path, options: options) {
                roots = [geometry]
            } else {
                throw RuntimeErrorType.custom("File '\(url.lastPathComponent)' does not contain named geometry")
            }
            return try .mesh(selectGeometry(named: fragment, in: roots, fileURL: url))
        }
        evaluationProgress?.beginImport()
        defer { evaluationProgress?.completeUnit() }
        if case let .value(value) = importCache.store[url] {
            return value
        }
        switch ImportType(url) {
        case .svg:
            return try .mesh(importSVG(
                at: url,
                options: .init(detail: state.detail),
                trackProgress: false
            ))
        case .shape:
            if importStack.contains(url) {
                throw RuntimeErrorType.circularImport(for: url)
            }
            let program: Program
            if case let .program(entry) = importCache.store[url] {
                program = entry
            } else {
                let source: String
                do {
                    try url.validateFileSize(limit: FileSizeLimit.shape)
                    source = try String(contentsOf: url)
                } catch {
                    throw RuntimeErrorType.fileParsingError(
                        for: path,
                        at: url,
                        message: error.localizedDescription
                    )
                }
                do {
                    // TODO: async source loading?
                    program = try parse(source, at: url)
                    importCache.store[url] = .program(program)
                } catch {
                    throw RuntimeErrorType.importError(
                        ProgramError(error),
                        for: url,
                        in: source
                    )
                }
            }
            evaluationProgress?.discoveredImports(in: program)
            importStack.append(url)
            defer {
                importStack.removeLast()
            }
            do {
                try program.evaluate(in: self, options: options)
                return .void
            } catch {
                throw RuntimeErrorType.importError(
                    ProgramError(error),
                    for: url,
                    in: program.source
                )
            }
        case .text:
            do {
                try url.validateFileSize(limit: FileSizeLimit.text)
                let value = try Value.string(String(contentsOf: url))
                importCache.store[url] = .value(value)
                return value
            } catch {
                throw RuntimeErrorType.fileParsingError(
                    for: path,
                    at: url,
                    message: error.localizedDescription
                )
            }
        case .json:
            do {
                try url.validateFileSize(limit: FileSizeLimit.json)
                let value = try Value(jsonData: Data(contentsOf: url))
                importCache.store[url] = .value(value)
                return value
            } catch let error as ParserError {
                let source = try String(contentsOf: url)
                throw RuntimeErrorType.importError(
                    .parserError(error),
                    for: url,
                    in: source
                )
            } catch {
                throw RuntimeErrorType.fileParsingError(
                    for: path,
                    at: url,
                    message: error.localizedDescription
                )
            }
        case .image:
            do {
                let value = try Value.texture(.file(name: path, url: url))
                importCache.store[url] = .value(value)
                return value
            } catch {
                throw RuntimeErrorType.fileParsingError(
                    for: path,
                    at: url,
                    message: error.localizedDescription
                )
            }
        case .font:
            do {
                #if canImport(CoreGraphics) && canImport(CoreText)
                guard let dataProvider = CGDataProvider(url: url as CFURL) else {
                    throw RuntimeErrorType.fileNotFound(for: path, at: url)
                }
                guard let cgFont = CGFont(dataProvider), let fullName = cgFont.fullName as? String,
                      CGFont(fullName as CFString) != nil || CTFontManagerRegisterGraphicsFont(cgFont, nil)
                else {
                    throw RuntimeErrorType.fileParsingError(
                        for: path,
                        at: url,
                        message: ""
                    )
                }
                #else
                let fullName = url.displayName
                #endif
                let value = Value.font(fullName)
                importCache.store[url] = .value(value)
                return value
            } catch {
                throw RuntimeErrorType.fileParsingError(
                    for: path,
                    at: url,
                    message: error.localizedDescription
                )
            }
        case .csg, .wavefront, .stereolithography, .object, .polygon, .model, .unknown:
            do {
                let geometry: Geometry
                if case let .geometry(entry) = importCache.store[url] {
                    geometry = entry
                } else if let entry = try importGeometry(at: url) {
                    geometry = entry
                    importCache.store[url] = .geometry(geometry)
                } else {
                    throw RuntimeErrorType.fileTypeMismatch(
                        for: path,
                        at: url,
                        expected: nil
                    )
                }
                geometry.cache = geometryCache
                return .mesh(geometry.with(
                    transform: .identity,
                    material: state.material,
                    smoothing: state.smoothing,
                    sourceLocation: sourceLocation
                ))
            } catch let error as CSGImportError {
                guard let source = try? String(contentsOf: url) else {
                    throw RuntimeErrorType.fileParsingError(
                        for: path, at: url, message: error.localizedDescription
                    )
                }
                let error = ProgramError(error, in: source)
                throw RuntimeErrorType.importError(error, for: url, in: source)
            } catch let error as ProgramError {
                guard let source = try? String(contentsOf: url) else {
                    throw RuntimeErrorType.fileParsingError(
                        for: path, at: url, message: error.message
                    )
                }
                throw RuntimeErrorType.importError(error, for: url, in: source)
            } catch {
                if isCancelled() { throw CancellationError() }
                throw RuntimeErrorType.fileError(error, for: path, at: url)
            }
        }
    }
}
