//
//  Values.swift
//  ShapeScript Lib
//
//  Created by Nick Lockwood on 26/10/2023.
//  Copyright © 2023 Nick Lockwood. All rights reserved.
//

import Euclid
import Foundation

enum Value: Hashable, Sendable {
    case color(Color)
    case texture(Texture?)
    case material(Material)
    case boolean(Bool)
    case number(Double)
    case radians(Double)
    case halfturns(Double)
    case vector(Vector)
    case size(Vector)
    case rotation(Rotation)
    case string(String)
    case font(String)
    case text(TextValue)
    case path(Path)
    case mesh(Geometry)
    case polygon(Polygon)
    case point(PathPoint, detail: Int? = nil)
    case tuple([Value])
    case list([Value])
    case range(RangeValue)
    case bounds(Bounds)
    case object([String: Value])
    indirect case objectEntry(NameValue)
    case enumCase(EnumCaseValue)
    indirect case pretransformed(Value)
}

extension Value: ExpressibleByStringLiteral {
    init(stringLiteral value: String) {
        self = .string(value)
    }
}

extension Value: ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral {
    init(floatLiteral value: Double) {
        self = .number(value)
    }

    init(integerLiteral value: Int) {
        self = .number(Double(value))
    }
}

extension Value: ExpressibleByBooleanLiteral {
    init(booleanLiteral value: Bool) {
        self = .boolean(value)
    }
}

extension Value: ExpressibleByArrayLiteral {
    init(arrayLiteral elements: Value...) {
        self = .list(elements)
    }

    init(_ elements: Value...) {
        self = elements.count == 1 ? elements[0] : .tuple(elements)
    }
}

extension Value: ExpressibleByDictionaryLiteral {
    init(dictionaryLiteral elements: (String, Value)...) {
        self.init(Dictionary(elements) { $1 })
    }

    init(_ elements: [String: Value]) {
        self = .object(elements)
    }
}

struct NameValue: Hashable, Sendable {
    let name: String
    let value: Value

    var tuple: Value { .tuple([.string(name), value]) }
}

struct RangeValue: Hashable {
    var start: Double
    var end, step: Double?

    var isFinite: Bool {
        start.isFinite && end?.isFinite != false && step?.isFinite != false
    }

    init(from start: Double, to end: Double?) {
        self.start = start
        self.end = end
    }
}

extension RangeValue {
    init?(from start: Double, to end: Double?, step: Double?) {
        guard step != 0 else {
            return nil
        }
        self.init(from: start, to: end)
        self.step = step
    }

    var stepIsPositive: Bool { step ?? 1 > 0 }
    private static let epsilon: Double = 0.0000001
    private var adjustedEnd: Double? {
        end.map { $0 + (stepIsPositive ? 1 : -1) * Self.epsilon }
    }

    var stride: StrideThrough<Double>? {
        guard isFinite else { return nil }
        return adjustedEnd.map { Swift.stride(from: start, through: $0, by: step ?? 1) }
    }

    private func element(at index: Int) -> Double? {
        guard index >= 0, isFinite, let adjustedEnd else { return nil }
        // Match the fused multiply-add used by Swift's floating-point stride.
        let value = start.addingProduct(Double(index), step ?? 1)
        guard stepIsPositive ? value <= adjustedEnd : value >= adjustedEnd else { return nil }
        return value
    }

    var count: Int? {
        guard isFinite, let adjustedEnd else { return nil }
        guard element(at: 0) != nil else { return 0 }
        let distance = (adjustedEnd - start) / (step ?? 1)
        if let last = Int(exactly: distance.rounded(.down)), last < Int.max,
           element(at: last) != nil, element(at: last + 1) == nil
        {
            return last + 1
        }
        // Division can overflow or round across the inclusive endpoint.
        guard element(at: Int.max) == nil else { return nil }
        var low = 0, high = Int.max
        while high - low > 1 {
            let mid = low + (high - low) / 2
            if element(at: mid) == nil { high = mid } else { low = mid }
        }
        return high
    }

    subscript(index: Int) -> Double? {
        if index >= 0 { return element(at: index) }
        guard let count else { return nil }
        return element(at: count + index)
    }

    func contains(_ value: Double) -> Bool {
        if stepIsPositive ? value < start : value > start { return false }
        if let step,
           case let remainder = abs((value - start).remainder(dividingBy: step)),
           remainder > Self.epsilon, abs(step) - remainder > Self.epsilon
        {
            return false
        }
        guard let adjustedEnd else { return true }
        return stepIsPositive ? value <= adjustedEnd : value >= adjustedEnd
    }
}

public enum TextDecoration: String, CaseIterable, Codable, Sendable {
    case underline, overline, strikethrough
}

public struct TextValue: Hashable, Sendable, Codable {
    public var string: String
    public var font: String?
    public var color: Color?
    public var linespacing: Double?
    public var letterspacing: Double?
    public var wordspacing: Double?
    public var language: String?
    public var decorations: [TextDecoration]?
    public var size: Vector?
    public var offset: Vector?
    var continuesLine: Bool?

    public init(
        string: String,
        font: String? = nil,
        color: Color? = nil,
        linespacing: Double? = nil,
        letterspacing: Double? = nil,
        wordspacing: Double? = nil,
        language: String? = nil,
        decorations: [TextDecoration]? = nil,
        size: Vector? = nil,
        offset: Vector? = nil
    ) {
        self.string = string
        self.font = font
        self.color = color
        self.linespacing = linespacing
        self.letterspacing = letterspacing
        self.wordspacing = wordspacing
        self.language = language
        self.decorations = decorations
        self.size = size
        self.offset = offset
    }
}

extension Value {
    static let void: Value = .tuple([])

    static func pretransformed(_ array: [Value]) -> Value {
        switch array.count {
        case 0:
            .void
        case 1:
            array[0].pretransformed()
        default:
            .tuple(array.map { $0.pretransformed() })
        }
    }

    /// Mark only values that have already received the child transform in addValue(_:).
    /// Collections can mix geometry with ordinary values, so mark their elements individually.
    func pretransformed() -> Value {
        switch self {
        case .vector, .point, .polygon, .path, .mesh:
            .pretransformed(self)
        case let .tuple(values):
            .tuple(values.map { $0.pretransformed() })
        case let .list(values):
            .list(values.map { $0.pretransformed() })
        case let .objectEntry(entry):
            .objectEntry(.init(name: entry.name, value: entry.value.pretransformed()))
        case .color, .texture, .material, .boolean, .number, .radians, .halfturns,
             .size, .rotation, .string, .font, .text, .range, .bounds, .object, .enumCase, .pretransformed:
            self
        }
    }

    static func colorOrTexture(_ value: MaterialProperty) -> Value {
        switch value {
        case let .color(color):
            .color(color)
        case let .texture(texture):
            .texture(texture)
        }
    }

    static func numberOrTexture(_ value: MaterialProperty) -> Value {
        switch value {
        case let .color(color):
            .number(color.red)
        case let .texture(texture):
            .texture(texture)
        }
    }

    static func optional(_ value: Value?) -> Value {
        value ?? .void
    }

    /// Bridges void / empty tuple to Swift Optional.
    var optionalValue: Value? {
        switch self {
        case .void:
            nil
        case let .pretransformed(value):
            value.optionalValue == nil ? nil : self
        default:
            self
        }
    }

    var isFinite: Bool {
        switch self {
        case let .color(color):
            color.isFinite
        case let .texture(texture):
            texture?.intensity.isFinite != false
        case let .material(material):
            material.isFinite
        case let .number(value), let .radians(value), let .halfturns(value):
            value.isFinite
        case let .vector(vector), let .size(vector):
            vector.isFinite
        case let .rotation(rotation):
            rotation.isFinite
        case let .text(text):
            text.linespacing?.isFinite != false && text.letterspacing?.isFinite != false &&
                text.wordspacing?.isFinite != false && text.size?.isFinite != false && text.offset?
                .isFinite != false && text.color?.isFinite != false
        case let .point(point, _):
            point.position.isFinite
        case let .tuple(values), let .list(values):
            values.allSatisfy(\.isFinite)
        case let .range(range):
            range.isFinite
        case let .bounds(bounds):
            bounds == .empty || bounds.isFinite
        case let .object(values):
            values.values.allSatisfy(\.isFinite)
        case let .objectEntry(entry):
            entry.value.isFinite
        case let .pretransformed(value):
            value.isFinite
        case .boolean, .string, .font, .path, .mesh, .polygon, .enumCase:
            true
        }
    }

    /// Returns this value if it passes `isFinite`, or throws `RuntimeErrorType.nonFiniteValue`.
    var finiteValue: Value {
        get throws {
            guard isFinite else { throw RuntimeErrorType.nonFiniteValue }
            return self
        }
    }

    /// Enforces the finiteness required by colors and textures.
    func validatingIntrinsicFiniteness() throws -> Value {
        switch self {
        case .color, .texture:
            try finiteValue
        default:
            self
        }
    }

    /// Describe the value that failed a contextual conversion, without exposing
    /// a singleton collection wrapper used to pass block children or arguments.
    var typeForError: ValueType {
        switch self {
        case let .tuple(values) where values.count == 1,
             let .list(values) where values.count == 1:
            values[0].typeForError
        case let .pretransformed(value):
            value.typeForError
        case .color, .texture, .material, .boolean, .number,
             .radians, .halfturns, .vector, .size, .rotation,
             .string, .font, .text, .path, .mesh, .polygon, .point,
             .bounds, .object, .objectEntry, .range, .tuple, .list, .enumCase:
            type
        }
    }

    var errorDescription: String {
        switch self {
        case let .mesh(geometry):
            switch geometry.type {
            case .cone: "cone"
            case .cylinder: "cylinder"
            case .icosphere: "icosphere"
            case .sphere: "sphere"
            case .cube: "cube"
            case .circle, .square, .text, .path: "path"
            case .group, .extrude, .lathe, .loft, .fill, .hull, .minkowski, .union, .difference,
                 .intersection, .xor, .stencil, .mesh:
                "mesh"
            case .camera: "camera"
            case .light: "light"
            }
        default:
            type.errorDescription
        }
    }

    /// Returns the underlying Swift value
    var value: AnyHashable {
        switch unwrapped(recursive: true) {
        case let .color(color): color
        case let .texture(texture): texture.map { $0 as AnyHashable } ?? AnyHashable("")
        case let .material(material): material
        case let .boolean(boolean): boolean
        case let .number(number): number
        case let .radians(radians): radians
        case let .halfturns(halfturns): halfturns
        case let .vector(vector): vector
        case let .size(size): size
        case let .rotation(rotation): rotation
        case let .string(string): string
        case let .font(font): font
        case let .text(text): text
        case let .path(path): path
        case let .mesh(geometry): geometry
        case let .polygon(polygon): polygon
        case let .point(point, _): point
        case let .tuple(values), let .list(values): values.map(\.value)
        case let .range(range): range
        case let .bounds(bounds): bounds
        case let .object(values): values.mapValues { $0.value }
        case let .objectEntry(entry): entry.tuple.value
        case let .enumCase(value): value
        case let .pretransformed(value): value.value
        }
    }

    /// Match switch patterns without comparing curve sampling detail.
    func matches(_ other: Value) -> Bool {
        switch (self, other) {
        case let (.point(lhs, _), .point(rhs, _)):
            lhs == rhs
        case let (.tuple(lhs), .tuple(rhs)), let (.list(lhs), .list(rhs)):
            lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.matches($1) }
        case let (.object(lhs), .object(rhs)):
            lhs.count == rhs.count && lhs.allSatisfy { key, value in
                rhs[key].map { value.matches($0) } == true
            }
        case let (.objectEntry(lhs), rhs):
            lhs.tuple.matches(rhs)
        case let (lhs, .objectEntry(rhs)):
            lhs.matches(rhs.tuple)
        case let (.pretransformed(lhs), rhs), let (lhs, .pretransformed(rhs)):
            lhs.matches(rhs)
        default:
            self == other
        }
    }

    var values: [Value] {
        switch self {
        case let .tuple(values), let .list(values): values
        case let .objectEntry(entry): entry.tuple.values
        case .color, .texture, .material, .boolean, .number,
             .radians, .halfturns, .vector, .size, .rotation,
             .string, .font, .text, .path, .mesh, .polygon, .point,
             .bounds, .object, .range, .enumCase, .pretransformed:
            [self]
        }
    }

    var isObjectEntry: Bool {
        switch self {
        case .objectEntry: true
        default: false
        }
    }

    /// Extract outlines only when an operation needs path data rather than geometry.
    var materializedPathValue: Value {
        switch self {
        case let .mesh(geometry) where geometry.isPath:
            if case .text = geometry.type {
                return .tuple(geometry.paths(pretransformed: true).map(Value.path))
            }
            return geometry.path(pretransformed: true).map(Value.path) ?? self
        case .list:
            return self
        case let .tuple(values):
            return .tuple(values.flatMap { value -> [Value] in
                if case let .mesh(geometry) = value.unpretransformed(),
                   case .text = geometry.type
                {
                    return value.materializedPathValue.values
                }
                return [value.materializedPathValue]
            })
        case let .pretransformed(value):
            return value.materializedPathValue.pretransformed()
        case let .objectEntry(entry):
            return entry.tuple.materializedPathValue
        case .color, .texture, .material, .boolean, .number, .radians, .halfturns,
             .vector, .size, .rotation, .string, .font, .mesh, .text, .path,
             .polygon, .point, .range, .bounds, .object, .enumCase:
            return self
        }
    }

    var doubleValue: Double {
        assert(value is Double)
        return value as? Double ?? 0
    }

    var doublesValue: [Double] {
        switch self {
        case let .tuple(values), let .list(values):
            return values.map(\.doubleValue)
        case let .number(value):
            return [value]
        case let .pretransformed(value):
            return value.doublesValue
        default:
            assertionFailure()
            return []
        }
    }

    var angleValue: Angle {
        get throws {
            let radians = type == .radians ? doubleValue : doubleValue * .pi
            // Euclid's Angle initializer would normalize a nonfinite value to zero.
            guard radians.isFinite else { throw RuntimeErrorType.nonFiniteValue }
            return .radians(radians)
        }
    }

    func mapNumber(_ transform: (Double) -> Double) -> Value {
        let number = transform(doubleValue)
        return switch type {
        case .radians: .radians(number)
        case .halfturns: .halfturns(number)
        default: .number(number)
        }
    }

    var intValue: Int {
        Int(truncating: doubleValue as NSNumber)
    }

    var boolValue: Bool {
        assert(value is Bool)
        return value as? Bool ?? false
    }

    var displayValue: Value {
        get throws {
            switch self {
            case let .enumCase(value): try value.displayValue
            case let .objectEntry(entry):
                try .string(NameValue(name: entry.name, value: entry.value.displayValue).logDescription)
            case let .tuple(values): try .tuple(values.map { try $0.displayValue })
            case let .list(values): try .list(values.map { try $0.displayValue })
            case let .object(values): try .object(values.mapValues { try $0.displayValue })
            default: self
            }
        }
    }

    var stringValue: String {
        switch self {
        case let .tuple(values), let .list(values):
            var spaceNeeded = false
            return values.map {
                switch $0 {
                case let .string(string):
                    spaceNeeded = false
                    return string
                case let value:
                    defer { spaceNeeded = true }
                    let string = value.stringValue
                    return spaceNeeded ? " \(string)" : string
                }
            }.joined()
        case let .pretransformed(value):
            return value.stringValue
        case let .objectEntry(entry):
            return entry.logDescription
        case let .enumCase(value):
            return (try? value.displayValue.stringValue) ?? value.name
        default:
            assert(value is Loggable)
            return (value as? Loggable)?.logDescription ?? ""
        }
    }

    var tupleValue: [AnyHashable] {
        values.map(\.value)
    }

    var objectValue: [String: AnyHashable] {
        value as? [String: AnyHashable] ?? [:]
    }

    func transformed(by transform: Transform) -> Value {
        switch self {
        case let .path(path): .path(path.transformed(by: transform))
        case let .mesh(geometry): .mesh(geometry.transformed(by: transform))
        case let .polygon(polygon): .polygon(polygon.transformed(by: transform))
        case let .point(point, detail):
            .point(point.transformed(by: transform), detail: detail)
        case let .list(values): .list(values.map { $0.transformed(by: transform) })
        case let .tuple(values): .tuple(values.map { $0.transformed(by: transform) })
        case let .objectEntry(entry):
            .objectEntry(.init(name: entry.name, value: entry.value.transformed(by: transform)))
        case let .pretransformed(value): value.transformed(by: transform)
        case .color, .texture, .material, .boolean, .number,
             .radians, .halfturns, .vector, .size, .rotation,
             .string, .font, .text, .bounds, .object, .range, .enumCase:
            self
        }
    }

    var sequenceValue: AnySequence<Value>? {
        switch self {
        case let .range(range):
            return range.stride.map { AnySequence($0.lazy.map { .number($0) }) }
        case let .path(path):
            return AnySequence(path.subpaths.lazy.flatMap { path in
                (path.isClosed && path.points.count > 1 ? path.points.dropLast() : path.points[...]).lazy
                    .map { Value.point($0) }
            })
        case let .mesh(geometry):
            guard geometry.isPath else { return nil }
            return geometry.path(pretransformed: true).flatMap { Value.path($0).sequenceValue }
        case let .pretransformed(value):
            return value.sequenceValue
        case let .tuple(values):
            if values.count == 1, let first = values.first {
                if case .range = first {
                    // Special case to handle unbounded ranges
                    return first.sequenceValue
                } else if case .mesh = first.unwrapped(recursive: true).unpretransformed(), first.sequenceValue == nil {
                    return nil
                } else if let sequenceValue = first.sequenceValue {
                    return sequenceValue
                }
            }
            return AnySequence(values.map { value in
                if case let .pretransformed(value) = value {
                    return value
                }
                return value
            })
        case let .list(values):
            return AnySequence(values.lazy.map { $0.unpretransformed() })
        case let .object(values):
            return AnySequence(values.sorted(by: {
                $0.0 < $1.0
            }).map {
                .objectEntry(.init(name: $0, value: $1))
            })
        case let .objectEntry(entry):
            return entry.tuple.sequenceValue
        case .boolean, .vector, .size, .rotation, .color, .texture, .material,
             .number, .radians, .halfturns, .string, .font, .text,
             .polygon, .point, .bounds, .enumCase:
            return nil
        }
    }

    var vectorValue: Vector {
        assert(value is Vector)
        return value as? Vector ?? .zero
    }

    var rotationValue: Rotation {
        assert(value is Rotation)
        return value as? Rotation ?? .identity
    }

    var colorValue: Color {
        assert(value is Color)
        return value as? Color ?? .white
    }

    var colorOrTextureValue: MaterialProperty? {
        switch self {
        case let .color(color):
            .color(color)
        case let .texture(texture):
            texture.map { .texture($0) }
        case .boolean, .vector, .size, .rotation, .range, .tuple, .number,
             .radians, .halfturns, .string, .font, .text, .path, .material, .mesh,
             .polygon, .point, .bounds, .object, .objectEntry, .pretransformed, .list, .enumCase:
            nil
        }
    }

    var numberOrTextureValue: MaterialProperty? {
        switch self {
        case let .number(value):
            .color(.init(white: value, alpha: value))
        case let .texture(texture):
            texture.map { .texture($0) }
        case .boolean, .vector, .size, .rotation, .range, .tuple, .color,
             .radians, .halfturns, .string, .font, .text, .path, .material,
             .mesh, .polygon, .point, .bounds, .object, .objectEntry, .pretransformed, .list, .enumCase:
            nil
        }
    }

    func equals(_ other: Value) throws -> Bool {
        let left = unwrapped(recursive: true).unpretransformed()
        let right = other.unwrapped(recursive: true).unpretransformed()
        if case let .enumCase(left) = left, case let .enumCase(right) = right {
            return try left.equals(right)
        }
        return left.value == right.value
    }

    /// Unwrap a single-element tuple, optionally repeating for nested tuples.
    func unwrapped(recursive: Bool) -> Value {
        switch self {
        case let .tuple(values) where values.count == 1:
            recursive ? values[0].unwrapped(recursive: true) : values[0]
        case .color, .texture, .material, .boolean, .number,
             .radians, .halfturns, .vector, .size, .rotation,
             .string, .font, .text, .path, .mesh, .polygon, .point,
             .range, .tuple, .list, .bounds, .object, .objectEntry, .pretransformed, .enumCase:
            self
        }
    }

    /// Recursively flatten nested tuples and lists
    func flattened(recursive: Bool) -> [Value] {
        [self].flattened(recursive: recursive)
    }

    /// Recursively remove wrappers that do not affect block geometry matching
    func unpretransformed() -> Value {
        switch self {
        case let .pretransformed(value):
            value.unpretransformed()
        case let .tuple(values):
            .tuple(values.map { $0.unpretransformed() })
        case let .list(values):
            .list(values.map { $0.unpretransformed() })
        case let .objectEntry(entry):
            .objectEntry(.init(name: entry.name, value: entry.value.unpretransformed()))
        case .color, .texture, .material, .boolean, .number,
             .radians, .halfturns, .vector, .size, .rotation,
             .string, .font, .text, .path, .mesh, .polygon, .point,
             .range, .bounds, .object, .enumCase:
            self
        }
    }
}

extension [Value] {
    /// Recursively unwrap a list containing only one tuple value
    func unwrapped(recursive: Bool) -> [Value] {
        guard count == 1 else {
            return self
        }
        switch self[0] {
        case let .tuple(values):
            return recursive ? values.unwrapped(recursive: true) : values
        case .color, .texture, .material, .boolean, .number,
             .radians, .halfturns, .vector, .size, .rotation,
             .string, .font, .text, .path, .mesh, .polygon, .point,
             .range, .list, .bounds, .object, .objectEntry, .pretransformed, .enumCase:
            return self
        }
    }

    /// Recursively flatten nested tuples and lists
    func flattened(recursive: Bool) -> [Value] {
        flatMap { value -> [Value] in
            switch value {
            case let .tuple(values), let .list(values):
                recursive ? values.flattened(recursive: true) : values
            case let .objectEntry(entry):
                entry.tuple.flattened(recursive: recursive)
            case .color, .texture, .material, .boolean, .number,
                 .radians, .halfturns, .vector, .size, .rotation,
                 .string, .font, .text, .path, .mesh, .polygon, .point,
                 .range, .bounds, .object, .pretransformed, .enumCase:
                [value]
            }
        }
    }
}
