//
//  Types.swift
//  ShapeScript Lib
//
//  Created by Nick Lockwood on 18/05/2022.
//  Copyright © 2022 Nick Lockwood. All rights reserved.
//

import Euclid
import Foundation

// MARK: Types

enum ValueType: Hashable, Sendable {
    case any
    case color
    case texture
    case material
    case boolean
    case font
    case number
    case radians
    case halfturns
    case vector
    case size
    case rotation
    case string
    case text
    case path
    case mesh
    case polygon
    case point
    case range
    case partialRange
    case bounds
    indirect case enumCase(Enum)
    indirect case union(Set<ValueType>)
    indirect case tuple([ValueType])
    indirect case list(ValueType)
    indirect case object([String: ValueType])
    indirect case constrained(ValueType, ValueConstraint)
}

enum ValueConstraint: Hashable, Sendable, Comparable {
    case finite
    case nonZero(subject: String = "Value")
    case nonNegative(subject: String = "Value")

    func validate(_ value: Value) throws -> Value {
        switch self {
        case .finite:
            return try value.finiteValue
        case let .nonZero(subject):
            guard let number = value.value as? Double, number < 0 || number > 0 else {
                throw RuntimeErrorType.custom("\(subject) must be nonzero")
            }
        case let .nonNegative(subject):
            guard let number = value.value as? Double, number >= 0 else {
                throw RuntimeErrorType.custom("\(subject) must be non-negative")
            }
        }
        return value
    }
}

extension ValueType: Comparable {
    private var sortIndex: Int {
        switch self {
        case .any: 0
        case .color: 1
        case .boolean: 2
        case .number: 3
        case .radians: 4
        case .halfturns: 5
        case .vector: 6
        case .size: 7
        case .rotation: 8
        case .string: 9
        case .text: 10
        case .path: 11
        case .mesh: 12
        case .polygon: 13
        case .point: 14
        case .range: 15
        case .texture: 16
        case .font: 17
        case .bounds: 18
        case .union: 19
        case .tuple: 20
        case .list: 21
        case .object: 22
        case .material: 23
        case .partialRange: 24
        case .constrained: 25
        case .enumCase: 26
        }
    }

    static func < (lhs: ValueType, rhs: ValueType) -> Bool {
        switch (lhs, rhs) {
        case let (.union(lhs), .union(rhs)):
            for (lhs, rhs) in zip(lhs.sorted(), rhs.sorted()) where lhs != rhs {
                return lhs < rhs
            }
            return lhs.count < rhs.count
        case let (.tuple(lhs), .tuple(rhs)):
            for (lhs, rhs) in zip(lhs, rhs) where lhs != rhs {
                return lhs < rhs
            }
            return lhs.count < rhs.count
        case let (.list(lhs), .list(rhs)):
            return lhs < rhs
        case let (.constrained(lhs, leftConstraint), .constrained(rhs, rightConstraint)):
            return lhs == rhs ? leftConstraint < rightConstraint : lhs < rhs
        case let (.enumCase(lhs), .enumCase(rhs)):
            return lhs.identity == rhs.identity ? lhs.valueType < rhs.valueType : lhs.identity < rhs.identity
        case let (lhs, rhs):
            switch lhs {
            case .any, .color, .texture, .material, .boolean, .font, .number,
                 .radians, .halfturns, .vector, .size, .rotation, .string, .text,
                 .path, .mesh, .polygon, .point, .range, .partialRange, .bounds,
                 .union, .tuple, .list, .object, .constrained, .enumCase:
                return lhs.sortIndex < rhs.sortIndex
            }
        }
    }
}

extension ValueType {
    static let void: ValueType = .tuple([])
    static let iterable: ValueType = .union([.range, .list(.any), .path, .anyObject])
    static let anyObject: ValueType = .object(["*": .any])
    static let numberPair: ValueType = .tuple([.number, .number])
    static let colorOrTexture: ValueType = .union([.color, .texture])
    static let numberOrTexture: ValueType = .union([.finite(.number), .texture])
    static let numberOrAngle: ValueType = .union([.number, .radians, .halfturns])
    static let numberOrVector: ValueType = numberOrAngle.union(.list(numberOrAngle))
    static let additiveOperand: ValueType = numberOrVector.union(.point)

    static func optional(_ type: ValueType) -> ValueType {
        .union([type, .void])
    }

    static func finite(_ type: ValueType) -> ValueType {
        .constrained(type, .finite)
    }

    var isOptional: Bool {
        if case let .constrained(type, _) = self { return type.isOptional }
        return subtypes.contains(.void)
    }

    var nonOptional: ValueType {
        if case let .constrained(type, constraint) = self { return .constrained(type.nonOptional, constraint) }
        guard case let .union(types) = self, types.contains(.void) else {
            return self
        }
        return Self.union(types.subtracting([.void])).simplified()
    }

    var unconstrained: ValueType {
        switch self {
        case let .constrained(type, _): type.unconstrained
        case let .list(type): .list(type.unconstrained)
        case let .tuple(types): .tuple(types.map(\.unconstrained))
        case let .union(types): .union(Set(types.map(\.unconstrained))).simplified()
        case let .object(types): .object(types.mapValues(\.unconstrained))
        default: self
        }
    }

    var subtypes: Set<ValueType> {
        switch self {
        case let .union(types):
            types
        default:
            [self]
        }
    }

    // Numeric block return types are inferred without tracking every operation's units.
    var preservingAngleUnits: ValueType {
        switch self {
        case .number:
            .numberOrAngle
        case let .list(type):
            .list(type.preservingAngleUnits)
        case let .union(types):
            Self.union(Set(types.map(\.preservingAngleUnits))).simplified()
        case let .constrained(type, constraint):
            .constrained(type.preservingAngleUnits, constraint)
        default:
            self
        }
    }

    func simplified() -> ValueType {
        switch self {
        case let .union(types):
            let types = types.simplified()
            return types.count > 1 ? .union(types) : types.first ?? .void
        case let .list(type):
            return .list(type.simplified())
        case let .constrained(type, constraint):
            return .constrained(type.simplified(), constraint)
        case let .tuple(types):
            return .tuple(types.map { $0.simplified() })
        case let .object(fields):
            return .object(fields.mapValues { $0.simplified() })
        case .any, .color, .texture, .material, .boolean, .font, .number, .radians,
             .halfturns, .vector, .size, .rotation, .string, .text, .path, .mesh,
             .polygon, .point, .range, .partialRange, .bounds, .enumCase:
            return self
        }
    }

    mutating func simplify() {
        self = simplified()
    }

    func union(_ type: ValueType) -> ValueType {
        switch (self, type) {
        case let (.union(lhs), .union(rhs)):
            Self.union(lhs.union(rhs)).simplified()
        case let (.union(lhs), rhs):
            Self.union(lhs.union([rhs])).simplified()
        case let (lhs, rhs):
            Self.union([lhs, rhs]).simplified()
        }
    }

    mutating func formUnion(_ type: ValueType) {
        self = union(type)
    }

    mutating func narrow(with type: ValueType) {
        if self == .any {
            self = type
        } else if !isSubtype(of: type) {
            self = union(type)
        }
    }

    func contains(where matches: (ValueType) -> Bool) -> Bool {
        if matches(self) { return true }
        switch self {
        case let .union(types):
            return types.contains(where: {
                $0.contains(where: matches)
            })
        case let .tuple(types):
            return types.contains(where: {
                $0.contains(where: matches)
            })
        case let .list(type), let .constrained(type, _):
            return type.contains(where: matches)
        case .any, .color, .texture, .material, .boolean, .font, .number,
             .radians, .halfturns, .vector, .size, .rotation, .string,
             .text, .path, .mesh, .polygon, .point, .range, .partialRange,
             .bounds, .object, .enumCase:
            // TODO: should we check object members?
            return false
        }
    }

    func isSubtype(of type: ValueType) -> Bool {
        if self != .void, isOptional, !type.isOptional {
            let nonOptional = nonOptional
            if nonOptional != self { return nonOptional.isSubtype(of: type) }
        }
        return switch (self, type) {
        case (_, .any):
            true
        case let (.union(lhs), rhs):
            lhs.allSatisfy { $0.isSubtype(of: rhs) }
        case let (.constrained(.union(types), constraint), rhs):
            types.allSatisfy { Self.constrained($0, constraint).isSubtype(of: rhs) }
        case let (_, .union(types)):
            types.contains(where: isSubtype(of:))
        case let (.constrained(lhs, constraint), .constrained(rhs, required)):
            (constraint == required && lhs.isSubtype(of: rhs)) || lhs.isSubtype(of: type)
        case let (.constrained(lhs, _), rhs):
            lhs.isSubtype(of: rhs)
        case let (.list(lhs), .list(rhs)):
            lhs.isSubtype(of: rhs)
        case let (.tuple(lhs), .tuple(rhs)):
            lhs.count == rhs.count &&
                zip(lhs, rhs).allSatisfy { $0.isSubtype(of: $1) }
        case let (.tuple(lhs), .list(rhs)):
            lhs.allSatisfy { $0.isSubtype(of: rhs) }
        case let (.enumCase(lhs), .enumCase(rhs)):
            lhs.identity == rhs.identity
        default:
            self == type
        }
    }

    var errorDescription: String {
        description(pluralized: false)
    }

    var errorDescriptionOrBlock: String {
        let description = errorDescription
        if description.isEmpty || description == "any" {
            return "block"
        } else if description.contains(", or ") {
            return "\(description.replacingOccurrences(of: ", or ", with: ", ")), or block"
        } else if description.contains(" or ") {
            return "\(description.replacingOccurrences(of: " or ", with: ", ")), or block"
        }
        return "\(description) or block"
    }

    fileprivate func description(pluralized: Bool) -> String {
        switch self {
        case .color: "color\(pluralized ? "s" : "")"
        case .texture: "texture\(pluralized ? "s" : "")"
        case .material: "material\(pluralized ? "s" : "")"
        case .font: "font\(pluralized ? "s" : "")"
        case .boolean: "boolean\(pluralized ? "s" : "")"
        case .number: "number\(pluralized ? "s" : "")"
        case .radians: "angle\(pluralized ? "s" : "") in radians"
        case .halfturns: "angle\(pluralized ? "s" : "") in half-turns"
        case .vector: "vector\(pluralized ? "s" : "")"
        case .size: "size\(pluralized ? "s" : "")"
        case .rotation: "rotation\(pluralized ? "s" : "")"
        case .string: "string\(pluralized ? "s" : "")"
        case .text, .list(.text): "text"
        case .path: "path\(pluralized ? "s" : "")"
        case .mesh: "mesh\(pluralized ? "es" : "")"
        case .polygon: "polygon\(pluralized ? "s" : "")"
        case .point: "point\(pluralized ? "s" : "")"
        case .range: "range\(pluralized ? "s" : "")"
        case .partialRange: "partial range\(pluralized ? "s" : "")"
        case .bounds: "bounds"
        case .any: "any"
        case let .tuple(types) where types.count == 1:
            types[0].description(pluralized: pluralized)
        case .tuple([]): "empty tuple\(pluralized ? "s" : "")"
        case let .tuple(types) where Set(types) == [.number] && (2 ... 3).contains(types.count):
            "vector"
        case let .tuple(types) where Set(types).count == 1:
            "list\(pluralized ? "s" : "") of \(types[0].description(pluralized: true))"
        case .tuple:
            // TODO: list the types?
            "tuple\(pluralized ? "s" : "")"
        case .list(.any): "list"
        case .list(.number), .list(.numberOrAngle): "vector"
        case let .list(type):
            "list\(pluralized ? "s" : "") of \(type.description(pluralized: true))"
        case let .union(types):
            types.description(pluralized: pluralized)
        case let .constrained(type, _):
            type.description(pluralized: pluralized)
        case .object: "object\(pluralized ? "s" : "")"
        case let .enumCase(enumeration): enumeration.identity.name
        }
    }
}

private extension Set<ValueType> {
    func description(pluralized: Bool) -> String {
        simplifiedForDescription()
            .map { $0.description(pluralized: pluralized) }
            .sorted().joinedAsList(conjunction: "or")
    }

    func simplified() -> Self {
        let types = flatMap { type -> Set<ValueType> in
            switch type.simplified() {
            case let .union(types):
                types
            default:
                [type]
            }
        }.sorted()
        guard var result = types.first.map({ [$0] }) else {
            return self
        }
        for type in types.dropFirst() {
            result.removeAll(where: { $0.isSubtype(of: type) })
            if result.contains(where: { type.isSubtype(of: $0) }) {
                continue
            }
            result.append(type)
        }
        return Set(result)
    }

    private func simplifiedForDescription() -> Self {
        var types = simplified()
        if types.count > 1 {
            types.remove(.void)
        }
        if contains(.number) {
            types.remove(.radians)
            types.remove(.halfturns)
        }
        if contains(.list(.number)) {
            types.remove(.list(.radians))
        }
        return types
    }
}

// MARK: Function types

typealias Getter = @Sendable (EvaluationContext) throws -> Value
typealias Setter = @Sendable (Value, EvaluationContext) throws -> Void
typealias Function = @Sendable (Value, EvaluationContext) throws -> Value
typealias FunctionType = (parameterType: ValueType, returnType: ValueType)
typealias Parameters = [String: ValueType]

// MARK: Block Types

typealias Options = [String: ValueType]

struct BlockType {
    let symbols: Symbols
    let options: Options
    let childTypes: ValueType
    let returnType: ValueType
    let capturesPointDetail: Bool

    init(
        _ symbols: Symbols,
        _ options: Options,
        _ childTypes: ValueType,
        _ returnType: ValueType,
        capturesPointDetail: Bool = false
    ) {
        self.symbols = options.mapValues { .placeholder($0) }.merging(symbols) { $1 }
        self.options = options
        self.childTypes = childTypes
        self.returnType = returnType
        self.capturesPointDetail = capturesPointDetail
    }
}

extension BlockType {
    static let builder: Self = .init(.builder, [:], .path, .mesh)
    static let shape: Self = .init(.shape, [:], .void, .mesh)
    static let group: Self = .init(.group, [:], .mesh, .mesh)
    static let path: Self = .init(
        .path, [
            "length": .finite(.number),
            "size": .finite(.size),
            "fillrule": Path.WindingRule.scriptType,
        ],
        .union([.point, .path]), .path, capturesPointDetail: true
    )
    static let pathShape: Self = .init(.pathShape, [:], .void, .path)
    static let mesh: Self = .init(.mesh, [:], .union([.polygon, .mesh]), .mesh)
    static let hull: Self = .init(.hull, [:], .union([.point, .path, .mesh]), .mesh)
    static let minkowski: Self = .init(.group, [:], .mesh, .mesh)
}

// MARK: Inference

extension Symbol {
    func valueType(at range: SourceRange) throws -> ValueType {
        switch self {
        case let .function(type, _):
            type.returnType
        case let .block(type, _):
            type.returnType
        case let .property(type, _, _), let .placeholder(type):
            type.unconstrained
        case let .constant(value), let .option(value):
            value.type
        case let .enumeration(enumeration):
            throw RuntimeError(enumeration.missingCase, at: range)
        }
    }
}

extension Value {
    var type: ValueType {
        switch self {
        case .color: .color
        case .texture: .texture
        case .material: .material
        case .boolean: .boolean
        case .number: .number
        case .radians: .radians
        case .halfturns: .halfturns
        case .vector: .vector
        case .size: .size
        case .rotation: .rotation
        case .string: .string
        case .font: .font
        case .text: .text
        case .path: .path
        case .mesh: .mesh
        case .polygon: .polygon
        case .point: .point
        case .bounds: .bounds
        case let .enumCase(value): value.type
        case let .range(range):
            range.end == nil ? .partialRange : .range
        case let .tuple(values):
            .tuple(values.map(\.type))
        case let .objectEntry(entry):
            .tuple([.string, entry.value.type])
        case let .list(values):
            .list(.union(Set(values.map(\.type))).simplified())
        case let .object(values):
            .object(values.mapValues { $0.type })
        case let .pretransformed(value):
            value.type
        }
    }

    func isConvertible(to type: ValueType) -> Bool {
        self.as(type) != nil
    }

    var axisCoordinate: Double? {
        let value = unwrapped(recursive: true)
        return value.type.isSubtype(of: .numberOrAngle) ? value.doubleValue : nil
    }

    func `as`(_ type: ValueType) -> Value? {
        try? self.as(type, in: nil)
    }

    /// Convert value to specified type. Returns nil if conversion is not possible.
    /// The context is used to resolve assets. Constructors may also reject invalid inputs.
    func `as`(_ type: ValueType, in context: EvaluationContext?) throws -> Value? {
        if case let .constrained(type, constraint) = type {
            return try self.as(type, in: context).map(constraint.validate)
        }
        guard let value = try converted(to: type, in: context)?.validatingIntrinsicFiniteness() else {
            return nil
        }
        if case let .list(elementType) = type {
            if elementType == .any, value.isObjectEntry { return value }
            return .list(value.values)
        }
        return value
    }

    private func converted(to type: ValueType, in context: EvaluationContext?) throws -> Value? {
        func numerify(
            _ values: [Value],
            as numericType: ValueType = .number,
            range: ClosedRange<Int>
        ) -> [Double]? {
            guard range.contains(values.count) else {
                return nil
            }
            let numbers = values.compactMap { $0.as(numericType)?.doubleValue }
            guard numbers.count == values.count else {
                return nil
            }
            return numbers
        }
        func rotation(fromAxisAngle values: [Value]) throws -> Rotation? {
            func rotation(axis: Vector, angle: Value) throws -> Rotation? {
                guard axis.isFinite else { throw RuntimeErrorType.nonFiniteValue }
                return try Rotation(axis: axis, angle: angle.angleValue)
            }
            let angleValue: Value
            let axisValue: Value
            func isVectorLike(_ value: Value) -> Bool {
                switch value.type {
                case .vector, .size:
                    true
                case .tuple, .list:
                    value.tupleValue.count > 1
                default:
                    false
                }
            }
            switch values.count {
            case 2:
                switch (isVectorLike(values[0]), isVectorLike(values[1])) {
                case (false, true):
                    angleValue = values[0]
                    axisValue = values[1]
                case (true, false):
                    angleValue = values[1]
                    axisValue = values[0]
                default:
                    return nil
                }
            case 4:
                guard let angle = try values[0].as(.halfturns, in: context),
                      let x = values[1].axisCoordinate,
                      let y = values[2].axisCoordinate,
                      let z = values[3].axisCoordinate
                else {
                    return nil
                }
                return try rotation(axis: Vector(x, y, z), angle: angle)
            default:
                return nil
            }
            guard let angle = try angleValue.as(.halfturns, in: context),
                  let axis = try axisValue.as(.vector, in: context)?.vectorValue
            else {
                return nil
            }
            return try rotation(axis: axis, angle: angle)
        }
        if case let .enumCase(value) = self,
           type.subtypes.contains(where: {
               if case .enumCase = $0 { return true }
               return false
           }),
           let matching = try value.matching(type)
        {
            return .enumCase(matching)
        }
        switch (self, type) {
        case let (.pretransformed(value), type):
            return try value.as(type, in: context).map { Value.pretransformed($0) }
        case let (.tuple(values), type) where values.count == 1:
            return try values[0].as(type, in: context)
        case let (.objectEntry(entry), .tuple(types)) where types.count == 2:
            return try entry.tuple.as(type, in: context)
        case _ where self.type.isSubtype(of: type):
            return self
        case let (_, .union(types)):
            let candidates = types.sorted {
                let lhs = $0.unconstrained, rhs = $1.unconstrained
                return lhs == rhs ? $0 < $1 : lhs < rhs
            }
            // Validate alternatives matching the value's type before considering coercion.
            let valueType = self.type
            let matching = candidates.filter { valueType.isSubtype(of: $0.unconstrained) }
            var errors = [Error]()
            for type in matching.isEmpty ? candidates : matching {
                do {
                    if let value = try self.as(type, in: context) {
                        return value
                    }
                } catch {
                    errors.append(error)
                }
            }
            if let error = errors.first {
                throw error
            }
            return nil
        case let (_, .enumCase(enumeration)):
            if let value = try enumeration.cast(self, in: context) { return value }
            if case let .list(values) = self {
                return try Value.tuple(values).as(type, in: context)
            }
            return nil
        case let (.list(values), type) where type != .any:
            // A requested type provides the context needed to interpret a list as
            // tuple arguments. Generic values and iteration retain the list boundary.
            return try Value.tuple(values).as(type, in: context)
        case let (_, .list(type)) where self.type.isSubtype(of: type):
            return [self]
        case let (_, .tuple(types)) where
            types.count == 1 || types.count > 1 && types[1].isOptional:
            return try self.as(types[0], in: context).map { .tuple([$0]) }
        case (_, .text):
            return try self.as(.string, in: context).flatMap {
                .text(TextValue(string: $0.stringValue))
            }
        case let (.objectEntry(entry), .string):
            guard try entry.value.as(.string, in: context) != nil else { return nil }
            return .string(entry.logDescription)
        case let (.objectEntry(entry), type):
            return try entry.tuple.as(type, in: context)
        case (.void, .texture):
            return .texture(nil)
        case let (.tuple(values), .texture) where values.contains { $0.type == .string }:
            fallthrough
        case (.string, .texture):
            return try self.as(.string, in: context).flatMap {
                let path = $0.stringValue
                if path.isEmpty {
                    return .texture(nil)
                }
                guard URL(fileURLWithPath: path).isImageFile else {
                    return nil
                }
                do {
                    if case let .texture(texture) = try context?.importFile(at: path) {
                        return .texture(texture)
                    }
                    return try .texture(.file(name: path, url: nil))
                } catch {
                    throw error
                }
            }
        case let (.tuple(values), .font) where values.contains { $0.type == .string }:
            fallthrough
        case (.string, .font):
            return try self.as(.string, in: context).flatMap {
                let name = $0.stringValue
                return try .font(context?.resolveStyledFont(name) ?? name)
            }
        case (.string, .number):
            return Double(stringValue).map { .number($0) }
        case (.string, .boolean):
            switch stringValue.lowercased() {
            case "true": return .boolean(true)
            case "false": return .boolean(false)
            default: return nil
            }
        case let (.string(string), .color):
            let name = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if let color = Color(svgColor: name) { return .color(color) }
            if name.hasPrefix("#") || (!name.isEmpty && name.allSatisfy(\.isHexDigit)) {
                let errorType = LexerErrorType.invalidColor(name)
                throw RuntimeErrorType.custom(errorType.message, hint: errorType.hint)
            }
            // Only suggest names for name-like strings so texture paths can fall through to texture coercion.
            guard name.allSatisfy({ $0.isLetter || $0.isWhitespace }) else { return nil }
            throw RuntimeErrorType.unknownValue(name, name: "color", options: Color.svgColorNames)
        case let (.texture(texture), .string) where texture?.name != nil:
            fallthrough
        case (.boolean, .string), (.number, .string), (.radians, .string),
             (.halfturns, .string), (.font, .string):
            return .string(stringValue)
        case let (.enumCase(value), .string):
            return try .string(value.displayValue.stringValue)
        case let (.tuple(values), .string):
            let stringifiable = try values.allSatisfy { try $0.as(.string, in: context) != nil }
            return stringifiable ? try .string(displayValue.stringValue) : nil
        case (.radians, .number), (.halfturns, .number):
            return .number(doubleValue)
        case (.radians, .color), (.halfturns, .color),
             (.radians, .vector), (.halfturns, .vector),
             (.radians, .size), (.halfturns, .size),
             (.radians, .point), (.halfturns, .point):
            return try Value.number(doubleValue).converted(to: type, in: context)
        case let (.number(value), .radians):
            return .radians(value)
        case let (.number(value), .halfturns):
            return .halfturns(value)
        case let (.number(value), .color):
            return .color(Color(white: value, alpha: 1))
        case let (.number(value), .vector):
            return .vector(Vector(value, 0))
        case let (.number(value), .size):
            return .size(Vector(size: value))
        case let (.number(value), .point):
            return .point(.point(Vector(value, 0)))
        case (.number, .rotation), (.halfturns, .rotation):
            return try .rotation(.roll(angleValue))
        case let (.tuple(values), .tuple(types)):
            guard values.count == types.count else {
                return nil
            }
            let values = try zip(values, types).compactMap {
                try $0.as($1, in: context)
            }
            guard values.count == types.count else {
                return nil
            }
            return .tuple(values)
        case let (.tuple(values), .color) where values.count == 2:
            guard case let .color(color)? = try values[0].as(.color, in: context),
                  case let .number(alpha)? = values[1].as(.number)
            else {
                return nil
            }
            return .color(color.withAlphaComponent(alpha))
        case let (.tuple(values), .list(type)) where
            values.count == 2 && values[0].type == .color &&
            (type.unconstrained == .number || type.unconstrained == .numberOrAngle):
            if case let .color(color) = values[0], values[1].type.isSubtype(of: .numberOrAngle) {
                let color = color.withAlphaComponent(values[1].doubleValue)
                return try Value.tuple(color.components.map(Value.number)).as(.list(type), in: context)
            }
            return nil
        case let (.tuple(values), .list(type)):
            let result = try values.compactMap { try $0.as(type, in: context) }
            guard result.count == values.count else {
                return nil
            }
            return .tuple(result)
        case let (.tuple(values), .color):
            return numerify(values, range: 1 ... 4).map { .color(Color(unchecked: $0)) }
        case let (.tuple(values), .vector):
            return numerify(values, range: 1 ... 3).map { .vector(Vector($0)) }
        case let (.tuple(values), .size):
            return numerify(values, range: 1 ... 3).map { .size(Vector(size: $0)) }
        case let (.tuple(values), .point):
            return numerify(values, range: 1 ... 3).map { .point(.point(Vector($0))) }
        case let (.tuple(values), .rotation):
            if let rotation = try rotation(fromAxisAngle: values) {
                return .rotation(rotation)
            }
            guard let turns = numerify(values, as: .halfturns, range: 1 ... 3) else { return nil }
            guard turns.allSatisfy({ ($0 * .pi).isFinite }) else {
                throw RuntimeErrorType.nonFiniteValue
            }
            return .rotation(Rotation(rollYawPitchInHalfTurns: turns))
        case let (.color(value), .list(type)) where ValueType.number.isSubtype(of: type.unconstrained):
            return try Value.tuple(value.components.map(Value.number)).as(.list(type), in: context)
        case let (.vector(value), .list(type)) where ValueType.number.isSubtype(of: type.unconstrained):
            return try Value.tuple(value.components.map(Value.number)).as(.list(type), in: context)
        case let (.vector(value), .size):
            return .size(value)
        case let (.size(value), .list(type)) where ValueType.number.isSubtype(of: type.unconstrained):
            return try Value.tuple(value.components.map(Value.number)).as(.list(type), in: context)
        case let (.size(value), .vector):
            return .vector(value)
        case let (.point(point, _), .vector):
            return .vector(point.position)
        case let (.rotation(value), .list(type)) where
            type.unconstrained != .numberOrAngle && ValueType.halfturns.isSubtype(of: type.unconstrained):
            return try Value.tuple(value.rollYawPitchInHalfTurns.map(Value.halfturns)).as(.list(type), in: context)
        case let (.object(values), .list(type)):
            if !type.isSubtype(of: .list(.any)), let value = try self.as(type, in: context) {
                return [value]
            }
            let result = try values.sorted(by: { $0.0 < $1.0 }).compactMap {
                try Value(.string($0), $1).as(type, in: context)
            }
            guard result.count == values.count else {
                return nil
            }
            return .tuple(result)
        case let (.object(values), .tuple(types)):
            let result = try zip(values.sorted(by: { $0.0 < $1.0 }), types).compactMap {
                try Value(.string($0.key), $0.value).as($1, in: context)
            }
            guard result.count == types.count else {
                return nil
            }
            return .tuple(result)
        case let (.object(values), type):
            // Note: fails if any member value is not found for the type
            // Does not necessarily fail if type fields are missing (they may be optional)
            var values = values
            for (key, value) in values {
                guard let type = type.memberType(key) ?? type.memberType("*"),
                      let value = try value.as(type, in: context)
                else {
                    return nil
                }
                values[key] = value
            }
            return try type.instance(with: values)
        case let (.mesh(geometry), .list(.path)) where geometry.isPath:
            return .tuple(geometry.paths(pretransformed: true).map(Value.path))
        case let (_, .list(type)):
            return try self.as(type, in: context).map { [$0] }
        case let (.path(path), .mesh):
            return .mesh(Geometry(
                type: .path(path),
                name: context?.state.name,
                transform: context?.state.transform ?? .identity,
                material: .default, // not used for paths
                smoothing: nil,
                children: [],
                sourceLocation: context?.sourceLocation,
                cache: context?.geometryCache
            ))
        case let (.mesh(geometry), .path):
            return geometry.path(pretransformed: true).map { .path($0) }
        case let (.polygon(polygon), .path):
            return .path(Path(polygon))
        case let (.polygon(polygon), .mesh):
            return try Value.path(Path(polygon)).as(.mesh, in: context)
        default:
            return nil
        }
    }
}

extension Definition {
    func inferTypes(for params: inout Parameters, in context: EvaluationContext) {
        switch type {
        case let .expression(expression):
            expression.inferTypes(for: &params, in: context, with: .any)
        case let .function(_, block), let .block(block):
            block.inferTypes(for: &params, in: context)
        case let .enumeration(_, block):
            for statement in block.statements {
                if case let .command(_, expression) = statement.type {
                    expression?.inferTypes(for: &params, in: context, with: .any)
                }
            }
        }
    }

    func staticSymbol(in context: EvaluationContext) throws -> Symbol {
        switch type {
        case let .expression(expression):
            try .placeholder(expression.staticType(in: context))
        case let .enumeration(name, block):
            .enumeration(staticEnum(name, block, in: context))
        case .function, .block:
            try evaluate(in: context)
        }
    }
}

extension Expression {
    private func arithmeticType(
        _ lhs: ValueType,
        _ rhs: ValueType,
        using op: InfixOperator
    ) throws -> ValueType {
        func variants(of type: ValueType) -> Set<ValueType> {
            let expandedTypes: Set<ValueType> = switch op {
            case .step: [.path, .mesh, .polygon]
            case .plus: [.color, .texture, .rotation, .point]
            default: [.color, .texture, .rotation]
            }
            guard !type.nonOptional.subtypes.isDisjoint(with: expandedTypes) else {
                return [type]
            }
            let type = type.nonOptional
            switch type {
            case let .union(types):
                return types
            default:
                return [type]
            }
        }

        func concreteArithmeticType(_ lhs: ValueType, _ rhs: ValueType) -> ValueType {
            switch op {
            case .plus, .minus, .times, .divide, .modulo:
                if [.times, .divide].contains(op), lhs.isSubtype(of: .rotation) {
                    return .rotation
                }
                if [.times, .divide].contains(op), lhs.isSubtype(of: .texture) {
                    return .texture
                }
                if [.times, .divide].contains(op), lhs.isSubtype(of: .color) {
                    return .list(.number)
                }
                if op == .plus, lhs.isSubtype(of: .point) || rhs.isSubtype(of: .point) {
                    return .list(.number)
                }
                if lhs.isSubtype(of: .list(.any)) || rhs.isSubtype(of: .list(.any)) {
                    return .list(.number)
                }
                return .number
            case .step:
                if case let .tuple(types) = lhs, types.count == 1 {
                    return concreteArithmeticType(types[0], rhs)
                }
                if lhs.isSubtype(of: .union([.path, .mesh, .polygon])) { return .path }
                if case let .list(type) = lhs { return .list(type) }
                if case let .tuple(types) = lhs { return .list(.union(Set(types)).simplified()) }
                return lhs
            case .to:
                return .range
            case .equal, .unequal, .lt, .gt, .lte, .gte, .and, .or, .in:
                return .boolean
            }
        }

        let types = variants(of: lhs).flatMap { lhs in
            variants(of: rhs).map { rhs in
                concreteArithmeticType(lhs, rhs)
            }
        }
        return ValueType.union(Set(types)).simplified()
    }

    func inferTypes(
        for childTypes: inout ValueType,
        in context: EvaluationContext,
        with type: ValueType?
    ) {
        var params: [String: ValueType] = [:]
        inferTypes(for: &params, in: context, with: type ?? .any)
        if let type = params["children"] {
            childTypes.formUnion(type)
        }
    }

    func inferTypes(
        for params: inout Parameters,
        in context: EvaluationContext,
        with type: ValueType
    ) {
        let type = type.unconstrained
        switch self.type {
        case let .identifier(name):
            if context.symbol(for: name)?.getter == nil,
               params[name] != nil || context.enumCaseType(named: name) == nil
            {
                params[name, default: type].narrow(with: type)
            }
        case let .block(identifier, block):
            if case let .block(blockType, _) = context.symbol(for: identifier.name)?.getter {
                let context = context.push(blockType)
                block.inferTypes(for: &params, in: context)
            } else {
                block.inferTypes(for: &params, in: context)
            }
        case let .tuple(expressions):
            switch expressions.count {
            case 0:
                return
            case 1:
                expressions[0].inferTypes(for: &params, in: context, with: type)
            default:
                switch type {
                case let .tuple(types):
                    for (type, expression) in zip(types, expressions) {
                        expression.inferTypes(for: &params, in: context, with: type)
                    }
                case let .list(type):
                    for expression in expressions {
                        expression.inferTypes(for: &params, in: context, with: type)
                    }
                case .vector, .size, .color:
                    for expression in expressions {
                        expression.inferTypes(for: &params, in: context, with: .number)
                    }
                default:
                    // TODO: figure out types for other cases
                    for expression in expressions {
                        expression.inferTypes(for: &params, in: context, with: .any)
                    }
                }
            }
        case let .subscript(lhs, rhs):
            // TODO: can we use rhs type to infer something about the lhs?
            lhs.inferTypes(for: &params, in: context, with: .any)
            rhs.inferTypes(for: &params, in: context, with: .union([.number, .string]))
        case let .member(expression, _):
            // TODO: can we use member name to infer something about the type?
            expression.inferTypes(for: &params, in: context, with: .any)
        case let .import(expression, _):
            expression.inferTypes(for: &params, in: context, with: .string)
        case let .ifelse(expression, body, else: elseBody):
            expression.inferTypes(for: &params, in: context, with: .boolean)
            body.inferTypes(for: &params, in: context)
            elseBody?.inferTypes(for: &params, in: context)
        case let .forloop(_, in: expression, body):
            expression.inferTypes(for: &params, in: context, with: .any)
            body.inferTypes(for: &params, in: context)
        case let .switchcase(condition, cases, else: elseBody):
            condition.inferTypes(for: &params, in: context, with: .any)
            let type = (try? condition.staticType(in: context)) ?? .any
            for caseStatement in cases {
                caseStatement.inferTypes(for: &params, in: context, with: type)
            }
            elseBody?.inferTypes(for: &params, in: context)
        case let .infix(lhs, .step, rhs):
            lhs.inferTypes(for: &params, in: context, with: .union([.range, .partialRange, .path, .list(.any)]))
            rhs.inferTypes(for: &params, in: context, with: .number)
        case let .prefix(.minus, rhs), let .prefix(.plus, rhs):
            rhs.inferTypes(for: &params, in: context, with: .numberOrVector)
        case let .infix(lhs, .minus, rhs), let .infix(lhs, .plus, rhs):
            let lhsIsScalar = (try? lhs.staticType(in: context).isSubtype(of: .numberOrAngle)) == true
            let rhsIsScalar = (try? rhs.staticType(in: context).isSubtype(of: .numberOrAngle)) == true
            lhs.inferTypes(for: &params, in: context, with: rhsIsScalar ? .numberOrVector : .additiveOperand)
            rhs.inferTypes(for: &params, in: context, with: lhsIsScalar ? .numberOrVector : .additiveOperand)
        case let .infix(lhs, .times, rhs), let .infix(lhs, .divide, rhs), let .infix(lhs, .modulo, rhs):
            lhs.inferTypes(for: &params, in: context, with: .numberOrVector)
            rhs.inferTypes(for: &params, in: context, with: .numberOrVector)
        case let .infix(lhs, .in, rhs):
            lhs.inferTypes(for: &params, in: context, with: .any)
            rhs.inferTypes(for: &params, in: context, with: .any)
        case let .infix(lhs, .to, rhs),
             let .infix(lhs, .lt, rhs),
             let .infix(lhs, .gt, rhs),
             let .infix(lhs, .lte, rhs),
             let .infix(lhs, .gte, rhs):
            lhs.inferTypes(for: &params, in: context, with: .number)
            rhs.inferTypes(for: &params, in: context, with: .number)
        case let .infix(lhs, .and, rhs), let .infix(lhs, .or, rhs):
            lhs.inferTypes(for: &params, in: context, with: .boolean)
            rhs.inferTypes(for: &params, in: context, with: .boolean)
        case let .infix(lhs, .equal, rhs), let .infix(lhs, .unequal, rhs):
            // TODO: if lhs/rhs type is known, can we infer the rhs/lhs matches?
            lhs.inferTypes(for: &params, in: context, with: .any)
            rhs.inferTypes(for: &params, in: context, with: .any)
        case .number, .string, .color:
            break
        }
    }

    func staticType(in context: EvaluationContext) throws -> ValueType {
        switch type {
        case .number:
            return .number
        case .string:
            return .string
        case .color:
            return .color
        case let .identifier(name):
            guard let symbol = context.symbol(for: name)?.getter else {
                if let type = context.enumCaseType(named: name) { return type }
                throw RuntimeError(
                    .unknownSymbol(name, options: context.expressionSymbols),
                    at: range
                )
            }
            return try symbol.valueType(at: range)
        case let .block(identifier, block):
            let (name, range) = (identifier.name, identifier.range)
            guard let symbol = context.symbol(for: name)?.getter else {
                throw RuntimeError(
                    .unknownSymbol(name, options: context.expressionSymbols),
                    at: range
                )
            }
            switch symbol {
            case let .function((parameterType, _), _) where parameterType != .void:
                throw RuntimeError(.typeMismatch(
                    for: name,
                    index: 0,
                    expected: parameterType.errorDescription,
                    got: "block"
                ), at: block.range)
            case .block, .function, .property, .constant, .option, .placeholder, .enumeration:
                return try symbol.valueType(at: range)
            }
        case let .tuple(expressions):
            switch expressions.count {
            case 0:
                return .void
            case 1:
                return try expressions[0].staticType(in: context)
            default:
                if case let .identifier(name) = expressions[0].type {
                    switch context.symbol(for: name)?.getter {
                    case let .function(type, _) where type.parameterType != .void:
                        return type.returnType
                    case let .block(type, _) where type.childTypes != .void:
                        return type.returnType
                    case .property, .constant, .option, .placeholder, .function, .block, .enumeration, nil:
                        break
                    }
                }
                var type: ValueType?
                for expression in expressions {
                    let staticType = try expression.staticType(in: context)
                    if type == nil {
                        type = staticType
                    } else if type != staticType {
                        type = nil
                        break
                    }
                }
                return .list(type ?? .any)
            }
        case let .prefix(.minus, rhs),
             let .prefix(.plus, rhs):
            if try rhs.staticType(in: context).isSubtype(of: .list(.any)) {
                return .list(.number)
            }
            return .number
        case let .infix(lhs, .minus, rhs),
             let .infix(lhs, .plus, rhs):
            return try arithmeticType(
                lhs.staticType(in: context),
                rhs.staticType(in: context),
                using: .plus
            )
        case let .infix(lhs, .times, rhs):
            return try arithmeticType(
                lhs.staticType(in: context),
                rhs.staticType(in: context),
                using: .times
            )
        case let .infix(lhs, .divide, rhs):
            return try arithmeticType(
                lhs.staticType(in: context),
                rhs.staticType(in: context),
                using: .divide
            )
        case let .infix(lhs, .modulo, rhs):
            return try arithmeticType(
                lhs.staticType(in: context),
                rhs.staticType(in: context),
                using: .modulo
            )
        case let .infix(lhs, .step, rhs):
            return try arithmeticType(lhs.iterableType(in: context), rhs.staticType(in: context), using: .step)
        case .infix(_, .to, _):
            return .range
        case .infix(_, .equal, _),
             .infix(_, .unequal, _),
             .infix(_, .lt, _),
             .infix(_, .gt, _),
             .infix(_, .lte, _),
             .infix(_, .gte, _),
             .infix(_, .and, _),
             .infix(_, .or, _),
             .infix(_, .in, _):
            return .boolean
        case let .member(expression, member):
            if let enumeration = expression.enumDeclaration(in: context) {
                return try RuntimeError.wrap(enumeration.qualifiedMemberType(member.name), at: member.range)
            }
            let type = try expression.staticType(in: context)
            return type.memberType(member.name) ?? .any
        case let .subscript(lhs, rhs):
            if let enumeration = lhs.enumDeclaration(in: context) {
                if case let .string(name) = rhs.type {
                    return try RuntimeError.wrap(enumeration.qualifiedMemberType(name), at: rhs.range)
                }
                return enumeration.indexedMemberType
            }
            let lhsType = try lhs.staticType(in: context)
            let indexType = try rhs.staticType(in: context)
            if indexType.isSubtype(of: .union([.range, .partialRange])) {
                if lhsType.isSubtype(of: .union([.path, .mesh])) { return .path }
                let elementType: ValueType = switch lhsType {
                case let .list(type): type
                case let .tuple(types): .union(Set(types)).simplified()
                case .range, .partialRange, .vector, .size, .color: .number
                default: .any
                }
                return .list(elementType)
            }
            switch lhsType {
            case let .list(type):
                return type
            case let .tuple(types):
                return .union(Set(types))
            default:
                // TODO: other cases
                return .any
            }
        case let .import(expression, _):
            var file: String?
            switch expression.type {
            case let .string(string):
                file = string
            case let .tuple(expressions):
                if case let .string(string)? = expressions.last?.type {
                    file = string
                }
            default:
                break
            }
            guard let file else { return .any }
            return switch ImportType(URL(fileURLWithPath: file)) {
            case .text: .string
            case .shape, .json, .unknown: .any
            case .image: .texture
            case .font: .font
            case .csg, .svg, .wavefront, .stereolithography, .object, .polygon, .model: .mesh
            }
        case let .ifelse(_, body, else: elseBody):
            var type: ValueType = .void
            try context.pushScope { context in
                type = try body.staticType(in: context)
            }
            if let elseBody {
                try context.pushScope { context in
                    try type.formUnion(elseBody.staticType(in: context))
                }
            } else {
                type.formUnion(.void)
            }
            return type
        case let .forloop(identifier, in: expression, block):
            var type: ValueType = .void
            try context.pushScope { context in
                if let identifier {
                    let elementType: ValueType = switch try expression.iterableType(in: context) {
                    case let .tuple(types):
                        types.count == 1 && types[0].isSubtype(of: .union([.path, .mesh])) ? .point : .union(Set(types))
                    case let .list(type):
                        type
                    case .range:
                        .number
                    case .path, .mesh:
                        .point
                    default:
                        // TODO: can we do better here?
                        .any
                    }
                    context.define(identifier.name, as: .placeholder(elementType))
                }
                type = try block.staticType(in: context)
            }
            return .list(type)
        case let .switchcase(_, cases, else: elseBody):
            var type: ValueType = .void
            for caseStatement in cases {
                try context.pushScope { context in
                    try type.formUnion(caseStatement.body.staticType(in: context))
                }
            }
            if let elseBody {
                try context.pushScope { context in
                    try type.formUnion(elseBody.staticType(in: context))
                }
            }
            return type
        }
    }
}

extension Block {
    func inferTypes(for params: inout Parameters, in context: EvaluationContext) {
        context.pushScope { context in
            statements.gatherDefinitions(in: context)
            statements.forEach { $0.inferTypes(for: &params, in: context) }
        }
    }

    func staticType(in context: EvaluationContext) throws -> ValueType {
        var options: Options?, childTypes: ValueType = .void
        return try staticType(in: context, options: &options, childTypes: &childTypes)
    }

    func staticType(
        in context: EvaluationContext,
        options: inout Options?,
        childTypes: inout ValueType
    ) throws -> ValueType {
        var types = [ValueType]()
        try context.pushScope { context in
            statements.gatherDefinitions(in: context)
            for statement in statements {
                statement.inferTypes(for: &childTypes, in: context)
            }
            context.define("children", as: .placeholder(.list(childTypes)))
            for statement in statements {
                if options != nil, case let .option(identifier, expression) = statement.type {
                    let type = try expression.staticType(in: context)
                    context.define(identifier.name, as: .placeholder(type))
                    options?[identifier.name] = type
                } else {
                    let type = try statement.staticType(in: context)
                    if type != .void {
                        types.append(type)
                    }
                }
            }
        }
        switch types.count {
        case 0: return .void
        case 1: return types[0]
        default:
            return .list(types.dropFirst().reduce(types[0]) { $0.union($1) })
        }
    }
}

extension CaseStatement {
    func inferTypes(
        for params: inout Parameters,
        in context: EvaluationContext,
        with type: ValueType
    ) {
        context.pushScope { context in
            pattern.inferTypes(for: &params, in: context, with: type)
            body.inferTypes(for: &params, in: context)
        }
    }
}

extension Statement {
    func inferTypes(for childTypes: inout ValueType, in context: EvaluationContext) {
        var params: [String: ValueType] = [:]
        inferTypes(for: &params, in: context)
        if var type = params["children"] {
            if case let .list(elementType) = type {
                type = elementType
            } else if case let .tuple(types) = type {
                type = .union(Set(types))
            }
            if childTypes == .void {
                // TODO: can narrow handle this case internally?
                childTypes = type
            } else {
                childTypes.narrow(with: type)
            }
        }
    }

    func inferTypes(for params: inout Parameters, in context: EvaluationContext) {
        switch type {
        case let .command(identifier, expression):
            guard let expression, let symbol = context.symbol(for: identifier.name)?.setter else {
                expression?.inferTypes(for: &params, in: context, with: .any)
                if identifier.name == "children" {
                    let childTypes = context.state.childTypes == .void ? .any : context.state.childTypes
                    params["children", default: .any].narrow(with: childTypes)
                }
                return
            }
            switch symbol {
            case let .function(type, _):
                expression.inferTypes(for: &params, in: context, with: type.parameterType)
            case let .property(type, _, _):
                expression.inferTypes(for: &params, in: context, with: type)
            case let .block(type, _):
                expression.inferTypes(for: &params, in: context, with: .list(type.childTypes))
            case .constant, .option, .placeholder, .enumeration:
                return
            }
        case let .expression(type):
            Expression(type: type, range: range).inferTypes(for: &params, in: context, with: .any)
        case let .define(identifier, definition):
            definition.inferTypes(for: &params, in: context)
            let symbol = (try? definition.staticSymbol(in: context)) ?? .placeholder(.any)
            context.define(identifier.name, as: SymbolPair(getter: symbol))
        case let .option(_, expression):
            expression.inferTypes(for: &params, in: context, with: .any)
        }
    }

    func staticType(in context: EvaluationContext) throws -> ValueType {
        switch type {
        case let .command(identifier, parameter):
            let name = identifier.name
            let symbol = context.symbol(for: name).map { parameter == nil ? $0.getter : $0.setter }
            guard let symbol else {
                if parameter == nil, let type = context.enumCaseType(named: name) { return type }
                throw RuntimeError(
                    .unknownSymbol(name, options: context.commandSymbols),
                    at: identifier.range
                )
            }
            switch symbol {
            case .property:
                return .void
            case let .function(functionType, _):
                return functionType.returnType
            case let .block(blockType, _):
                return blockType.returnType
            case let .constant(value), let .option(value):
                return value.type
            case let .placeholder(type):
                return type
            case let .enumeration(enumeration):
                throw RuntimeError(enumeration.missingCase, at: identifier.range)
            }
        case let .expression(type):
            return try Expression(type: type, range: range).staticType(in: context)
        case .option:
            throw RuntimeError(.unknownSymbol("option", options: []), at: range)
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
            let symbol = try definition.staticSymbol(in: context)
            context.define(identifier.name, as: SymbolPair(getter: symbol))
            return .void
        }
    }
}

extension [Statement] {
    func gatherDefinitions(in context: EvaluationContext) {
        for statement in self {
            switch statement.type {
            case let .define(identifier, definition):
                if context.symbol(for: identifier.name) == nil {
                    let symbol = try? definition.staticSymbol(in: context)
                    if case let .enumeration(enumeration) = symbol {
                        context.define(identifier.name, as: .init(getter: .enumeration(enumeration)))
                    } else {
                        let type = (try? symbol?.valueType(at: definition.range)) ?? .any
                        context.define(identifier.name, as: .placeholder(type))
                    }
                }
            case .command, .option, .expression:
                break
            }
        }
    }
}
