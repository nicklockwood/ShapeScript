//
//  ProgramError.swift
//  ShapeScript Lib
//
//  Created by Nick Lockwood on 07/05/2023.
//  Copyright © 2023 Nick Lockwood. All rights reserved.
//

import Foundation

public enum ProgramError: Error, Equatable {
    case lexerError(LexerError)
    case parserError(ParserError)
    case runtimeError(RuntimeError)
    case unknownError(String?)
}

extension ProgramError: LocalizedError {
    public var errorDescription: String? { "\(title): \(message)" }
    public var recoverySuggestion: String? { hint }
}

public enum ErrorType: Equatable {
    case evaluation
    case fileAccess
}

public extension ProgramError {
    init(_ error: CSGImportError, in source: String) {
        self.init(message: error.message, line: error.line, column: error.column, in: source)
    }

    internal init(message: String, hint: String? = nil, line: Int, column: Int, in source: String) {
        let lineRange = source.range(ofLine: line)
        let start = source.index(
            lineRange.lowerBound,
            offsetBy: max(0, column - 1),
            limitedBy: lineRange.upperBound
        ) ?? lineRange.upperBound
        let end = start < lineRange.upperBound ? source.index(after: start) : start
        self = .runtimeError(RuntimeError(.custom(message, hint: hint), at: start ..< end))
    }

    init(_ error: Error) {
        switch error {
        case let error as ProgramError: self = error
        case let error as LexerError: self = .lexerError(error)
        case let error as ParserError: self = .parserError(error)
        case let error as RuntimeError: self = .runtimeError(error)
        default:
            let message = error.localizedDescription
            self = .unknownError(message.hasSuffix(".") ? "\(message.dropLast())" : message)
        }
    }

    var type: ErrorType {
        switch underlyingError {
        case let .runtimeError(runtimeError):
            switch runtimeError.type {
            case .fileAccessRestricted:
                .fileAccess
            case .unknownSymbol, .unknownMember, .invalidIndex, .unknownColor, .unknownEnumValue, .unknownFont,
                 .typeMismatch, .forwardReference, .unexpectedArgument, .missingArgument,
                 .unusedValue, .assertionFailure, .custom, .fileNotFound, .fileTimedOut,
                 .fileTypeMismatch, .fileParsingError, .circularImport, .importError:
                .evaluation
            }
        case .parserError, .lexerError, .unknownError:
            .evaluation
        }
    }

    var title: String {
        switch type {
        case .evaluation: "Error"
        case .fileAccess: "Permission Required"
        }
    }

    var message: String {
        switch self {
        case let .lexerError(error): error.message
        case let .parserError(error): error.message
        case let .runtimeError(error): error.message
        case let .unknownError(message): message ?? "Unknown error"
        }
    }

    var range: SourceRange? {
        switch self {
        case let .lexerError(error): error.range
        case let .parserError(error): error.range
        case let .runtimeError(error): error.range
        case .unknownError: nil
        }
    }

    var hint: String? {
        switch self {
        case let .lexerError(error): error.hint
        case let .parserError(error): error.hint
        case let .runtimeError(error): error.hint
        case .unknownError: nil
        }
    }

    /// If the error relates to file access permissions, returns the URL of that file.
    var accessErrorURL: URL? {
        switch underlyingError {
        case let .runtimeError(runtimeError):
            runtimeError.accessErrorURL
        case .parserError, .lexerError, .unknownError:
            nil
        }
    }

    /// Returns the URL of the source file in which the error occurred.
    func shapeFileURL(relativeTo baseURL: URL) -> URL {
        switch self {
        case let .runtimeError(runtimeError):
            switch runtimeError.type {
            case let .importError(error, url, _):
                guard let url, url.isEditableFile else {
                    return baseURL
                }
                return error.shapeFileURL(relativeTo: url)
            case .unknownSymbol, .unknownMember, .invalidIndex, .unknownColor, .unknownEnumValue, .unknownFont,
                 .typeMismatch, .forwardReference, .unexpectedArgument, .missingArgument,
                 .unusedValue, .assertionFailure, .custom, .fileNotFound, .fileTimedOut,
                 .fileAccessRestricted, .fileTypeMismatch, .fileParsingError, .circularImport:
                return baseURL
            }
        case .lexerError, .parserError, .unknownError:
            return baseURL
        }
    }

    /// Returns the underlying error if the error was triggered inside an imported file, etc.
    var underlyingError: ProgramError {
        switch self {
        case let .runtimeError(runtimeError):
            switch runtimeError.type {
            case let .importError(error, _, _):
                error.underlyingError
            case .unknownSymbol, .unknownMember, .invalidIndex, .unknownColor, .unknownEnumValue, .unknownFont,
                 .typeMismatch, .forwardReference, .unexpectedArgument, .missingArgument,
                 .unusedValue, .assertionFailure, .custom, .fileNotFound, .fileTimedOut,
                 .fileAccessRestricted, .fileTypeMismatch, .fileParsingError, .circularImport:
                self
            }
        case .lexerError, .parserError, .unknownError:
            self
        }
    }

    /// Returns the the range at which the error occurred within the specified source string.
    /// If the error occurred at a known location inside an imported file,
    /// the range and source for that file will be returned instead.
    func rangeAndSource(with source: String) -> (SourceRange, source: String)? {
        if case let .runtimeError(runtimeError) = self,
           case let .importError(error, for: _, in: source) = runtimeError.type,
           error.range != nil
        {
            return error.rangeAndSource(with: source)
        }
        return range.map { ($0, source) }
    }

    /// Returns the error message and line number on which it occured.
    func messageAndLocation(with source: String) -> String {
        guard let (range, source) = rangeAndSource(with: source) else {
            return message
        }
        let (line, _) = source.lineAndColumn(at: range.lowerBound)
        return "\(message) on line \(line)."
    }

    /// Returns the source line where the error occurred and range of the error within that line.
    func errorLineAndRange(
        with source: String,
        includingIndent: Bool = false
    ) -> (line: String, lineRange: SourceRange)? {
        guard let (range, source) = rangeAndSource(with: source) else {
            return nil
        }
        let clampedLowerBound = min(max(range.lowerBound, source.startIndex), source.endIndex)
        let clampedUpperBound = min(max(range.upperBound, clampedLowerBound), source.endIndex)
        var lineRange = source.lineRange(
            at: clampedLowerBound,
            includingIndent: includingIndent
        )
        if lineRange.isEmpty, clampedLowerBound == source.endIndex,
           let lastContent = source.lastIndex(where: { !$0.isWhitespace })
        {
            lineRange = source.lineRange(at: lastContent, includingIndent: includingIndent)
        }
        if lineRange.isEmpty {
            return nil
        }
        let sourceLine = String(source[lineRange])
        let lowerBound = min(max(clampedLowerBound, lineRange.lowerBound), lineRange.upperBound)
        let upperBound = min(max(clampedUpperBound, lowerBound), lineRange.upperBound)
        let offset = source.distance(from: lineRange.lowerBound, to: lowerBound)
        let length = source.distance(from: lowerBound, to: upperBound)
        let start = sourceLine.index(sourceLine.startIndex, offsetBy: offset)
        let end = sourceLine.index(start, offsetBy: length)
        return (sourceLine, start ..< end)
    }

    /// Returns the source line where the error occurred, with the error itself underlined.
    func annotatedErrorLine(with source: String, includingIndent: Bool = false) -> String? {
        guard let (line, range) = errorLineAndRange(
            with: source,
            includingIndent: includingIndent
        ) else {
            return nil
        }
        let indentString = line[..<range.lowerBound]
        let errorString = line[range]
        let underline = String(
            repeating: " ",
            count: indentString.count + emojiSpacing(for: indentString)
        ) + String(
            repeating: "^",
            count: max(1, errorString.count + emojiSpacing(for: errorString))
        )
        return "\(line)\n\(underline)"
    }
}

private func numberOfEmoji(in string: some StringProtocol) -> Int {
    string.reduce(0) { count, c in
        let scalars = c.unicodeScalars
        if scalars.count > 1 || (scalars.first?.value ?? 0) > 0x238C {
            return count + 1
        }
        return count
    }
}

private func emojiSpacing(for string: some StringProtocol) -> Int {
    Int(round(Double(numberOfEmoji(in: string)) * 1.222222222222))
}

extension [String] {
    var quotedAlternatives: String {
        map { "'\($0)'" }.joinedAsList(conjunction: "or")
    }

    var suggestionHint: String? {
        guard !isEmpty else { return nil }
        return "Did you mean \(quotedAlternatives)?"
    }

    func joinedAsList(conjunction: String) -> String {
        guard let last else { return "" }
        if count == 1 { return last }
        let separator = count == 2 ? " " : ", " // Oxford comma
        return dropLast().joined(separator: ", ") + separator + conjunction + " " + last
    }
}
