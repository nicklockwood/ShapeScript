//
//  Enums.swift
//  ShapeScript Lib
//

import Euclid
import Foundation

struct EnumIdentity: Hashable, Sendable, Comparable {
    let name: String
    var file: String?
    var offset: Int?

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.name, lhs.file ?? "", lhs.offset ?? -1) < (rhs.name, rhs.file ?? "", rhs.offset ?? -1)
    }
}

private extension ValueType {
    var enumValueType: ValueType {
        switch self {
        case .number, .radians, .halfturns: .number
        default: self
        }
    }
}

struct Enum: Hashable, Sendable {
    let identity: EnumIdentity
    let valueType: ValueType
    let names: [String]
    private let members: [String: Value]?

    static func named(_ name: String, _ members: [String]) -> Self {
        .init(identity: .init(name: name), members: members.map {
            ($0, .string($0))
        })
    }

    init(identity: EnumIdentity, names: [String], valueType: ValueType) {
        self.identity = identity
        self.names = names
        self.valueType = valueType
        self.members = nil
    }

    fileprivate init(identity: EnumIdentity, members: [(String, Value)]) {
        self.identity = identity
        self.names = members.map(\.0)
        self.valueType = members.first?.1.type ?? .string
        self.members = Dictionary(uniqueKeysWithValues: members)
    }

    var caseType: ValueType { .enumCase(self) }
    var isResolved: Bool { members != nil }

    var cases: Value {
        get throws {
            guard members != nil else { throw RuntimeErrorType.forwardReference(identity.name) }
            return .list(names.compactMap { member($0)?.value })
        }
    }

    var indexedMemberType: ValueType {
        hasCasesMember ? .union([caseType, .list(caseType)]) : caseType
    }

    var missingCase: RuntimeErrorType {
        .custom(
            "Enum '\(identity.name)' requires a case name",
            hint: names.first.map { "Use a qualified case such as '\(identity.name).\($0)'." }
        )
    }

    func member(_ name: String) -> EnumCase? {
        members?[name].map { EnumCase(enumeration: self, member: .init(name: name, value: $0)) }
    }

    /// Resolves a case name or raw value. An empty tuple matches the name `none`.
    func cast(_ value: Value, in context: EvaluationContext?) throws -> Value? {
        guard let members else {
            if case let .enumeration(enumeration)? = context?.symbol(for: identity.name)?.getter,
               enumeration.identity == identity, enumeration.members != nil
            {
                return try enumeration.cast(value, in: nil)
            }
            return nil
        }
        let value = value.unpretransformed()
        let name: String? = switch value {
        case .void: "none"
        case let .string(name): name
        default: nil
        }
        let rawValue: Value? = if value.type == valueType {
            value
        } else if valueType == .string {
            nil
        } else if case let .enumCase(caseValue) = value {
            try caseValue.matching(valueType).map(Value.enumCase)
        } else {
            value.as(valueType)?.unpretransformed()
        }
        let matches = names.filter { $0 == name || (rawValue != nil && members[$0] == rawValue) }
        if matches.isEmpty, case let .string(name) = value {
            throw RuntimeErrorType.unknownValue(name, name: identity.name, options: stringSpellings(in: members))
        }
        if matches.count > 1 {
            let choices = matches.map { "'\(identity.name).\($0)'" }.joined(separator: ", ")
            let input = value == .void ? "()" : value.stringValue
            throw RuntimeErrorType.custom(
                "'\(input)' matches multiple cases in enum '\(identity.name)'",
                hint: "Use one of \(choices)."
            )
        }
        return matches.first.flatMap { member($0)?.value }
    }

    private func stringSpellings(in members: [String: Value]) -> [String] {
        guard valueType == .string else { return names }
        let spellings = members.flatMap { name, value in
            let rawValue = value.stringValue
            return name == rawValue ? [name] : [name, rawValue]
        }
        return Dictionary(grouping: spellings, by: { $0 }).compactMap { spelling, occurrences in
            occurrences.count == 1 ? spelling : nil
        }
    }

    func memberType(_ name: String) -> ValueType? {
        names.contains(name) ? caseType : nil
    }

    func matchingCaseNames(for pattern: Value) throws -> Set<String> {
        func caseName(_ value: Value) throws -> String? {
            do {
                guard case let .enumCase(value)? = try value.as(caseType, in: nil)?.unpretransformed() else {
                    return nil
                }
                return value.name
            } catch RuntimeErrorType.unknownValue {
                return nil
            }
        }

        let pattern = pattern.unwrapped(recursive: true).unpretransformed()
        var matches = Set<String>()
        if let name = try caseName(pattern) { matches.insert(name) }
        switch pattern {
        case let .tuple(values), let .list(values):
            try matches.formUnion(values.compactMap(caseName))
        default:
            break
        }
        return matches
    }

    func qualifiedMemberType(_ name: String) throws -> ValueType {
        if name == "cases", hasCasesMember { return .list(caseType) }
        _ = try qualifiedMemberName(name)
        return caseType
    }

    func qualifiedMember(_ name: String) throws -> Value {
        if name == "cases", hasCasesMember { return try cases }
        guard let member = try member(qualifiedMemberName(name)) else {
            throw RuntimeErrorType.forwardReference(identity.name)
        }
        return member.value
    }

    private var hasCasesMember: Bool { !names.contains("cases") }

    private func qualifiedMemberName(_ name: String) throws -> String {
        if names.contains(name) { return name }
        if let alias = EvaluationContext.altNames[name], names.contains(alias) { return alias }
        throw unknownCase(name)
    }

    private func unknownCase(_ name: String) -> RuntimeErrorType {
        let options = hasCasesMember ? names + ["cases"] : names
        return .unknownMember(name, of: "enum '\(identity.name)'", options: options)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.identity == rhs.identity && lhs.valueType == rhs.valueType
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(identity)
        hasher.combine(valueType)
    }
}

/// A native type exposed as a built-in ShapeScript enum.
protocol ScriptEnum: Equatable, Sendable {
    static var mapping: NativeEnum<Self> { get }
}

extension ScriptEnum {
    static var scriptEnum: Enum { mapping.declaration }
    static var scriptType: ValueType { scriptEnum.caseType }

    var scriptCase: Value { Self.mapping.scriptCase(for: self) }
    var scriptName: String { scriptCase.stringValue }

    /// Converts a script case after the interpreter has applied enum coercion.
    init?(scriptCase: Value?) {
        guard let value = Self.mapping.nativeCase(for: scriptCase) else { return nil }
        self = value
    }
}

/// The declaration and case mapping for a native enum.
struct NativeEnum<Native: Equatable & Sendable>: Sendable {
    fileprivate let declaration: Enum
    private let cases: [(name: String, value: Native)]

    init(_ name: String, _ members: [(name: String, value: Native)]) {
        self.declaration = .named(name, members.map(\.name))
        self.cases = members
    }

    init(_ name: String) where Native: CaseIterable & RawRepresentable, Native.RawValue == String {
        self.init(name, Native.allCases.map { ($0.rawValue, $0) })
    }

    fileprivate func scriptCase(for native: Native) -> Value {
        guard let name = cases.first(where: { $0.value == native })?.name,
              let member = declaration.member(name)
        else {
            preconditionFailure("Missing native case in '\(declaration.identity.name)'")
        }
        return member.value
    }

    fileprivate func nativeCase(for value: Value?) -> Native? {
        guard case let .enumCase(value)? = value?.unpretransformed(),
              let member = value.candidates.first(where: { $0.identity == declaration.identity })
        else { return nil }
        return cases.first(where: { $0.name == member.name })?.value
    }
}

extension Mesh.WrapMode: ScriptEnum {
    static let mapping = NativeEnum<Self>("textureWrap")
}

extension Path.WindingRule: ScriptEnum {
    static let mapping = NativeEnum<Self>("windingRule")
}

extension Path.Alignment: ScriptEnum {
    static let mapping = NativeEnum<Self>("pathAlignment")
}

extension Camera.Projection: ScriptEnum {
    static let mapping = NativeEnum<Self>("cameraProjection")
}

extension TextAlignment.Horizontal: ScriptEnum {
    static let mapping = NativeEnum<Self>("horizontalAlignment")
}

extension TextAlignment.Vertical: ScriptEnum {
    static let mapping = NativeEnum<Self>("verticalAlignment")
}

extension TextDirection: ScriptEnum {
    static let mapping = NativeEnum<Self>("textDirection")
}

extension TextDecoration: ScriptEnum {
    static let mapping = NativeEnum<Self>("textDecoration")

    static func lines(for value: Value?) -> [Self]? {
        guard let value else { return nil }
        let cases = Set(value.values.compactMap { Self(scriptCase: $0) })
        return cases.isEmpty ? nil : allCases.filter(cases.contains)
    }
}

struct EnumCase: Hashable, Sendable {
    fileprivate let enumeration: Enum
    fileprivate let member: NameValue

    var identity: EnumIdentity { enumeration.identity }
    var name: String { member.name }
    var type: ValueType { enumeration.caseType }
    var value: Value { .enumCase(.init(candidates: [self])) }
    var qualifiedName: String { "\(identity.name).\(name)" }
    fileprivate var rawValue: Value { member.value }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.identity == rhs.identity && lhs.name == rhs.name
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(identity)
        hasher.combine(name)
    }
}

/// A bare case name can refer to more than one enum until a consumer supplies a type.
struct EnumCaseValue: Hashable, Sendable {
    let candidates: [EnumCase]

    var name: String { candidates[0].name }
    var type: ValueType { .union(Set(candidates.map(\.type))).simplified() }

    var ambiguity: RuntimeErrorType {
        let names = candidates.map { "'\($0.qualifiedName)'" }.joined(separator: ", ")
        return .custom("Enum case '\(name)' is ambiguous", hint: "Use one of \(names).")
    }

    var memberValue: Value {
        get throws {
            let raw = candidates[0].rawValue
            guard candidates.dropFirst().allSatisfy({ $0.rawValue == raw }) else { throw ambiguity }
            return raw
        }
    }

    var displayValue: Value {
        get throws {
            let first = candidates[0].rawValue
            let rest = candidates.dropFirst()
            let display = try first.displayValue
            if rest.allSatisfy({ $0.rawValue == first }) { return display }
            let text = display.stringValue
            guard try rest.allSatisfy({ try $0.rawValue.displayValue.stringValue == text }) else { throw ambiguity }
            return .string(text)
        }
    }

    func matching(_ type: ValueType) throws -> Self? {
        let matches = candidates.filter { $0.type.isSubtype(of: type) }
        guard matches.count <= 1 else {
            throw Self(candidates: matches).ambiguity
        }
        return matches.isEmpty ? nil : Self(candidates: matches)
    }

    func equals(_ other: Self) throws -> Bool {
        let shared = candidates.filter { candidate in
            other.candidates.contains { $0.identity == candidate.identity }
        }
        if shared.count > 1 { throw Self(candidates: shared).ambiguity }
        return shared.first.map { other.candidates.contains($0) } ?? false
    }
}

extension EvaluationContext {
    func enumCase(named name: String) -> Value? {
        var cases = [EnumIdentity: EnumCase]()
        for symbol in allSymbols.values {
            if case let .enumeration(enumeration) = symbol.getter,
               let member = enumeration.member(name)
            {
                cases[member.identity] = member
            }
        }
        guard !cases.isEmpty else { return nil }
        return .enumCase(.init(candidates: cases.values.sorted { $0.identity < $1.identity }))
    }

    func enumCaseType(named name: String) -> ValueType? {
        let types = Set(allSymbols.values.compactMap { symbol -> ValueType? in
            guard case let .enumeration(enumeration) = symbol.getter else { return nil }
            return enumeration.memberType(name)
        })
        return types.isEmpty ? nil : .union(types).simplified()
    }
}

extension Expression {
    func enumDeclaration(in context: EvaluationContext) -> Enum? {
        switch type {
        case let .identifier(name):
            if case let .enumeration(enumeration) = context.symbol(for: name)?.getter { return enumeration }
            return nil
        case let .tuple(expressions) where expressions.count == 1:
            return expressions[0].enumDeclaration(in: context)
        default:
            return nil
        }
    }

    func evaluateIterable(in context: EvaluationContext) throws -> Value {
        if let enumeration = enumDeclaration(in: context) {
            return try RuntimeError.wrap(enumeration.cases, at: range)
        }
        return try evaluate(in: context)
    }

    func iterableType(in context: EvaluationContext) throws -> ValueType {
        if let enumeration = enumDeclaration(in: context) {
            return .list(enumeration.caseType)
        }
        return try staticType(in: context)
    }
}

extension Definition {
    func staticEnum(
        _ name: Identifier, _ block: Block, in context: EvaluationContext
    ) -> Enum {
        let declarations = block.enumMembers
        let expression = declarations.compactMap(\.1).first
        let valueType: ValueType = if let expression {
            (try? expression.staticType(in: context).enumValueType) ?? .any
        } else {
            .string
        }
        return .init(
            identity: enumIdentity(name, in: context),
            names: declarations.map(\.0.name),
            valueType: valueType
        )
    }

    func evaluateEnum(_ name: Identifier, _ block: Block, in context: EvaluationContext) throws -> Enum {
        let declarations = block.enumMembers
        let hasRawValues = declarations.contains { $0.1 != nil }
        var members = [(String, Value)]()
        var valueType: ValueType?
        for (member, expression) in declarations {
            guard let expression else {
                if hasRawValues {
                    throw RuntimeError(.custom("Enum case '\(member.name)' requires a value"), at: member.range)
                }
                members.append((member.name, .string(member.name)))
                continue
            }
            let value = try expression.evaluate(in: context).unwrapped(recursive: true).unpretransformed()
            let caseValueType = value.type.enumValueType
            if let valueType, valueType != caseValueType {
                throw RuntimeError(.custom("Enum case values must all be of the same type"), at: expression.range)
            }
            valueType = caseValueType
            members.append((member.name, caseValueType == .number ? .number(value.doubleValue) : value))
        }
        return .init(identity: enumIdentity(name, in: context), members: members)
    }

    private func enumIdentity(_ name: Identifier, in context: EvaluationContext) -> EnumIdentity {
        .init(
            name: name.name,
            file: context.state.baseURL?.absoluteString,
            offset: name.range.lowerBound.utf16Offset(in: context.source)
        )
    }
}

private extension Block {
    var enumMembers: [(Identifier, Expression?)] {
        statements.compactMap {
            if case let .command(name, value) = $0.type { return (name, value) }
            return nil
        }
    }
}
