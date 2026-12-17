//
//  Parser.swift
//  ShapeScript
//
//  Created by Nick Lockwood on 26/09/2018.
//  Copyright © 2018 Nick Lockwood. All rights reserved.
//

import Euclid
import Foundation

// MARK: Public interface

public func parse(_ input: String, at url: URL? = nil) throws -> Program {
    var tokens = try ArraySlice(tokenize(input).filter { !$0.type.isComment })
    try tokens.validateNestingDepth()
    let statements = try tokens.readStatements()
    if let token = tokens.first, token.type != .eof {
        throw ParserError(.unexpectedToken(token, expected: nil))
    }
    return Program(source: input, fileURL: url, statements: statements)
}

public struct Program: Equatable, Sendable {
    public let source: String
    public let fileURL: URL?
    public let statements: [Statement]
}

public enum StatementType: Equatable, Sendable {
    case command(Identifier, Expression?)
    case define(Identifier, Definition)
    case option(Identifier, Expression)
    case expression(ExpressionType)
}

public struct Statement: Equatable, Sendable {
    public let type: StatementType
    public let range: SourceRange
}

public enum DefinitionType: Equatable, Sendable {
    case block(Block)
    case function([Identifier], Block)
    case expression(Expression)
    case enumeration(Identifier, Block)
}

public struct Definition: Equatable, Sendable {
    public let type: DefinitionType
    public var range: SourceRange {
        switch type {
        case let .block(block), let .function(_, block), let .enumeration(_, block):
            block.range
        case let .expression(expression):
            expression.range
        }
    }
}

public enum ExpressionType: Equatable, Sendable {
    case number(Double)
    case string(String)
    case color(Color)
    case identifier(String)
    case block(Identifier, Block)
    case tuple([Expression])
    indirect case prefix(PrefixOperator, Expression)
    indirect case infix(Expression, InfixOperator, Expression)
    indirect case member(Expression, Identifier)
    indirect case `subscript`(Expression, Expression)
    indirect case `import`(Expression, Block?)
    indirect case ifelse(Expression, Block, else: Block?)
    indirect case forloop(Identifier?, in: Expression, Block)
    indirect case switchcase(Expression, [CaseStatement], else: Block?)
}

public struct Expression: Equatable, Sendable {
    public let type: ExpressionType
    public let range: SourceRange
}

public struct Block: Equatable, Sendable {
    public let statements: [Statement]
    public let range: SourceRange
}

public struct CaseStatement: Equatable, Sendable {
    var pattern: Expression
    var body: Block
    var range: SourceRange
}

public struct Identifier: Equatable, Sendable {
    public let name: String
    public let range: SourceRange
}

public enum ParserErrorType: Equatable, Sendable {
    case unexpectedToken(Token, expected: String?)
    case duplicateParameter(String, at: SourceRange)
    case custom(String, hint: String?, at: SourceRange?)
}

public struct ParserError: Error, Equatable, Sendable {
    public let type: ParserErrorType

    public init(_ type: ParserErrorType) {
        self.type = type
    }
}

public extension ParserErrorType {
    var message: String {
        switch self {
        case let .unexpectedToken(token, _):
            "Unexpected \(token.type.errorDescription)"
        case let .duplicateParameter(name, _):
            "Duplicate function parameter '\(name)'"
        case let .custom(message, _, _):
            message
        }
    }

    var suggestions: [String] {
        switch self {
        case let .unexpectedToken(token, expected):
            guard case let .identifier(string) = token.type else {
                return []
            }
            guard let expected else {
                let options = Keyword.allCases.map(\.rawValue)
                return string.bestMatches(in: options)
            }
            switch expected {
            case "if body", "operator":
                let options = InfixOperator.allCases.map(\.rawValue)
                if let alternative = Self.alternatives[string.lowercased()] { return [alternative] }
                return string.bestMatches(in: options)
            case "case statement":
                return string == "default" ? ["else"] : []
            default:
                return []
            }
        case .duplicateParameter, .custom:
            return []
        }
    }

    var hint: String? {
        switch self {
        case let .unexpectedToken(_, expected: expected):
            suggestions.suggestionHint ?? expected.map { "Expected \($0)." }
        case .duplicateParameter:
            "Function parameter names must be unique."
        case let .custom(_, hint: hint, _):
            hint
        }
    }
}

public extension ParserError {
    var range: SourceRange? {
        switch type {
        case let .unexpectedToken(token, _):
            token.range
        case let .duplicateParameter(_, at: range):
            range
        case let .custom(_, _, at: range):
            range
        }
    }

    var message: String { type.message }
    var suggestions: [String] { type.suggestions }
    var hint: String? { type.hint }

    @available(*, deprecated, message: "Use suggestions instead")
    var suggestion: String? { type.suggestions.first }
}

// MARK: Implementation

extension ParserErrorType {
    static let alternatives: [String: String] = [
        "mod": "%",
        "fmod": "%",
        "equals": "=",
        "eq": "=",
        "is": "=",
    ]
}

private extension TokenType {
    var errorDescription: String {
        switch self {
        case .linebreak: "end of line"
        case .comment: "comment"
        case let .identifier(name): "token '\(name)'"
        case let .keyword(keyword): "keyword '\(keyword)'"
        case let .hexColor(string): "color \(string)"
        case let .infix(op): "operator '\(op.rawValue)'"
        case let .prefix(op): "prefix operator '\(op.rawValue)'"
        case .number: "numeric literal"
        case .string: "text literal"
        case .lbrace: "opening brace"
        case .rbrace: "closing brace"
        case .lparen, .call: "opening paren"
        case .rparen: "closing paren"
        case .lbracket, .subscript: "opening bracket"
        case .rbracket: "closing bracket"
        case .dot: "dot"
        case .eof: "end of file"
        }
    }
}

private extension Expression {
    init?(tuple expressions: ArraySlice<Expression>) {
        guard let first = expressions.first, let last = expressions.last else { return nil }
        self = expressions.count == 1 ? first : Expression(
            type: .tuple(Array(expressions)), range: first.range.lowerBound ..< last.range.upperBound
        )
    }
}

private extension CaseStatement {
    mutating func splitInlineBody() {
        // Parenthesized patterns and calls have delimiters outside the tuple's elements.
        guard case let .tuple(expressions) = pattern.type,
              let first = expressions.first, let last = expressions.last,
              pattern.range == first.range.lowerBound ..< last.range.upperBound,
              let bodyStart = expressions.dropFirst().first,
              let result = Expression(tuple: expressions.dropFirst())
        else { return }

        let type: StatementType = if case let .identifier(name) = bodyStart.type {
            .command(
                Identifier(name: name, range: bodyStart.range),
                Expression(tuple: expressions.dropFirst(2))
            )
        } else {
            .expression(result.type)
        }
        pattern = first
        body = Block(statements: [Statement(type: type, range: result.range)], range: result.range)
        range = range.lowerBound ..< result.range.upperBound
    }
}

private extension ArraySlice<Token> {
    func validateNestingDepth() throws {
        var depth = 0
        for token in self {
            switch token.type {
            case .lbrace, .lparen, .call, .lbracket, .subscript:
                depth += 1
                guard depth <= 256 else {
                    throw ParserError(.custom(
                        "Maximum parser nesting depth exceeded",
                        hint: "Reduce the number of nested blocks, parentheses, or brackets.",
                        at: token.range
                    ))
                }
            case .rbrace, .rparen, .rbracket:
                depth = Swift.max(0, depth - 1)
            case .linebreak, .identifier, .keyword, .hexColor, .comment, .infix, .prefix,
                 .number, .string, .dot, .eof:
                break
            }
        }
    }

    var nextToken: Token {
        first!
    }

    mutating func readToken() -> Token {
        popFirst()!
    }

    mutating func readToken(_ type: TokenType) -> Bool {
        guard nextToken.type == type else {
            return false
        }
        removeFirst()
        return true
    }

    mutating func requireToken(_ type: TokenType, as expected: String?) throws {
        guard readToken(type) else {
            throw ParserError(.unexpectedToken(nextToken, expected: expected))
        }
    }

    mutating func requireToken(_ type: TokenType) throws {
        try requireToken(type, as: type.errorDescription)
    }

    func require<T>(_ result: T?, as expected: String) throws -> T {
        guard let result else {
            throw ParserError(.unexpectedToken(nextToken, expected: expected))
        }
        return result
    }

    mutating func readIdentifier() -> Identifier? {
        let token = nextToken
        guard case let .identifier(name) = token.type else {
            return nil
        }
        removeFirst()
        return Identifier(name: name, range: token.range)
    }

    mutating func readBlock() throws -> Block? {
        let start = self
        guard readToken(.lbrace) else {
            return nil
        }
        let statements = try readStatements()
        let end = nextToken
        try requireToken(.rbrace)
        let range = start.nextToken.range.lowerBound ..< end.range.upperBound
        return Block(statements: statements, range: range)
    }

    mutating func readInlineStatementBlock(as expected: String) throws -> Block? {
        if let block = try readBlock() {
            return block
        }
        let startToken = nextToken
        guard let statement = try readStatement() else {
            return nil
        }
        switch nextToken.type {
        case .linebreak, .rbrace, .rparen, .rbracket, .eof, .keyword(.else):
            break
        default:
            throw ParserError(.unexpectedToken(startToken, expected: expected))
        }
        return Block(statements: [statement], range: statement.range)
    }

    mutating func readOption() throws -> StatementType? {
        guard readToken(.identifier("option")) else {
            return nil
        }
        let name = try require(readIdentifier(), as: "option name")
        let expression = try require(readExpressions(), as: "default value")
        return .option(name, expression)
    }

    mutating func readParameters() throws -> [Identifier]? {
        let start = self
        guard let expression = try readExpressions() else {
            return []
        }
        switch expression.type {
        case let .identifier(name):
            return [Identifier(name: name, range: expression.range)]
        case let .tuple(expressions):
            var names = [Identifier]()
            for expression in expressions {
                guard case let .identifier(name) = expression.type else {
                    fallthrough
                }
                if names.contains(where: { $0.name == name }) {
                    throw ParserError(.duplicateParameter(name, at: expression.range))
                }
                names.append(Identifier(name: name, range: expression.range))
            }
            return names
        default:
            self = start
            return nil
        }
    }

    mutating func readDefine() throws -> StatementType? {
        guard readToken(.keyword(.define)) else {
            return nil
        }
        let name = try require(readIdentifier(), as: "symbol name")
        let start = self
        if readToken(.identifier("enum")), let block = try readEnumBlock() {
            return .define(name, Definition(type: .enumeration(name, block)))
        }
        self = start
        // TODO: should lparen be permitted here?
        guard readToken(.call) || readToken(.lparen),
              let names = try readParameters(),
              readToken(.rparen),
              let block = try readBlock()
        else {
            self = start
            if let block = try readBlock() {
                return .define(name, Definition(type: .block(block)))
            }
            let expression = try require(readExpressions(), as: "value")
            return .define(name, Definition(type: .expression(expression)))
        }
        return .define(name, Definition(type: .function(names, block)))
    }

    mutating func readEnumBlock() throws -> Block? {
        let lowerBound = nextToken.range.lowerBound
        guard readToken(.lbrace) else { return nil }
        var statements = [Statement]()
        var names = Set<String>()
        while readToken(.linebreak) {}
        while nextToken.type != .rbrace {
            let name = try require(readIdentifier(), as: "enum case name")
            guard names.insert(name.name).inserted else {
                throw ParserError(.custom("Duplicate enum case '\(name.name)'", hint: nil, at: name.range))
            }
            let value = try readExpressions()
            let range = name.range.lowerBound ..< (value?.range.upperBound ?? name.range.upperBound)
            statements.append(.init(type: .command(name, value), range: range))
            if nextToken.type != .rbrace {
                try requireToken(.linebreak, as: "line break")
                while readToken(.linebreak) {}
            }
        }
        let range = lowerBound ..< readToken().range.upperBound
        guard !statements.isEmpty else {
            throw ParserError(.custom("An enum must declare at least one case", hint: nil, at: range))
        }
        return Block(statements: statements, range: range)
    }

    mutating func readIfElse() throws -> ExpressionType {
        let condition = try require(readExpression(), as: "condition")
        let body = try require(readInlineStatementBlock(as: "if body"), as: "if body")
        let start = self
        _ = readToken(.linebreak)
        guard readToken(.keyword(.else)) else {
            self = start
            return .ifelse(condition, body, else: nil)
        }
        if let elseBody = try readInlineStatementBlock(as: "else body") {
            return .ifelse(condition, body, else: elseBody)
        }
        throw ParserError(.unexpectedToken(nextToken, expected: "else body"))
    }

    mutating func readForLoop() throws -> ExpressionType {
        let indexToken = first
        let start = self
        var expression = try require(readExpression(), as: "index or range")
        let body = try require(readBlock(), as: "loop body")
        if case let .tuple(elements) = expression.type,
           case .infix(_, .in, _)? = elements.first?.type,
           elements.count == 1
        {
            expression = elements[0]
        }
        if case let .infix(lhs, .in, rhs) = expression.type {
            guard case let .identifier(name) = lhs.type else {
                self = start
                throw ParserError(.unexpectedToken(indexToken!, expected: "loop index"))
            }
            let identifier = Identifier(name: name, range: lhs.range)
            return .forloop(identifier, in: rhs, body)
        }
        return .forloop(nil, in: expression, body)
    }

    mutating func readSwitch() throws -> ExpressionType {
        let condition = try require(readExpression(), as: "condition")
        try requireToken(.lbrace)
        var cases = [CaseStatement]()
        var statements = [Statement]()
        var defaultCase: Block?
        func closeCase() {
            if let start = statements.first, let end = statements.last {
                let block = Block(
                    statements: statements,
                    range: start.range.lowerBound ..< end.range.upperBound
                )
                if defaultCase != nil {
                    defaultCase = block
                } else if var caseStatement = cases.last {
                    caseStatement.body = block
                    let range = caseStatement.range.lowerBound ..< end.range.upperBound
                    caseStatement.range = range
                    cases[cases.count - 1] = caseStatement
                }
            } else if defaultCase == nil, let index = cases.indices.last {
                cases[index].splitInlineBody()
            }
            statements.removeAll()
        }
        loop: while let token = first {
            switch token.type {
            case .rbrace:
                closeCase()
                break loop
            case .identifier("case"):
                if defaultCase != nil {
                    break loop
                }
                closeCase()
                let start = removeFirst()
                try cases.append(CaseStatement(
                    pattern: require(readExpressions(), as: "pattern"),
                    body: Block(statements: [], range: start.range),
                    range: start.range
                ))
            case .keyword(.else):
                closeCase()
                let start = removeFirst()
                defaultCase = Block(statements: [], range: start.range)
            case .linebreak:
                removeFirst()
            default:
                if cases.isEmpty, defaultCase == nil {
                    throw ParserError(.unexpectedToken(
                        token, expected: "case statement"
                    ))
                }
                try statements.append(require(readStatement(), as: "statement"))
            }
        }
        try requireToken(.rbrace)
        return .switchcase(condition, cases, else: defaultCase)
    }

    mutating func readOperand() throws -> Expression? {
        let start = self
        let token = readToken()
        var range = token.range
        let type: ExpressionType
        switch token.type {
        // TODO: should call be permitted here?
        case .lparen, .call:
            _ = readToken(.linebreak)
            let expression = try readExpressions(allowLinebreaks: true) ??
                Expression(
                    type: .tuple([]),
                    range: range.upperBound ..< nextToken.range.lowerBound
                )
            range = range.lowerBound ..< nextToken.range.upperBound
            try requireToken(
                .rparen,
                as: expression.type == .tuple([]) ?
                    "expression" : TokenType.rparen.errorDescription
            )
            switch expression.type {
            case .tuple:
                type = expression.type
            default:
                type = .tuple([expression])
            }
        case let .prefix(op):
            let operand = try require(readOperand(), as: "operand")
            range = range.lowerBound ..< operand.range.upperBound
            type = .prefix(op, operand)
        case let .number(number):
            type = .number(number)
        case let .string(string):
            type = .string(string)
        case let .hexColor(string):
            type = .color(Color(hexString: string) ?? .black)
        case .identifier("switch"):
            type = try readSwitch()
            let end = start[start.index(before: startIndex)]
            range = range.lowerBound ..< end.range.upperBound
        case let .identifier(name):
            guard readToken(.call) else {
                type = .identifier(name)
                break
            }
            let expression = try readExpressions()
            let endToken = nextToken
            try requireToken(.rparen, as: "expression or \(TokenType.rparen.errorDescription)")
            // repackage function syntax as a lisp-style subexpression
            // TODO: should we support this as a distinct construct?
            var expressions = [Expression(
                type: .identifier(name),
                range: range
            )]
            if let expression {
                if case let .tuple(params) = expression.type {
                    expressions += params
                } else {
                    expressions.append(expression)
                }
            }
            type = .tuple(expressions)
            range = range.lowerBound ..< endToken.range.upperBound
        case .keyword(.import):
            let expression = try require(readExpressions(), as: "file path")
            type = try .import(expression, readBlock())
        case .keyword(.if):
            type = try readIfElse()
            let end = start[start.index(before: startIndex)]
            range = range.lowerBound ..< end.range.upperBound
        case .keyword(.for):
            type = try readForLoop()
            let end = start[start.index(before: startIndex)]
            range = range.lowerBound ..< end.range.upperBound
        case .dot, .linebreak, .keyword, .comment, .infix, .lbrace, .lbracket,
             .subscript, .rbrace, .rparen, .rbracket, .eof:
            self = start
            return nil
        }
        let expression = Expression(type: type, range: range)
        return try readMemberOrSubscript(for: expression)
    }

    mutating func readMemberOrSubscript(for expression: Expression) throws -> Expression {
        var expression = expression
        loop: while true {
            switch nextToken.type {
            case .dot:
                removeFirst()
                let rhs = try require(readIdentifier(), as: "member name")
                expression = Expression(
                    type: .member(expression, rhs),
                    range: expression.range.lowerBound ..< rhs.range.upperBound
                )
            case .subscript:
                removeFirst()
                let rhs = try require(readExpression(), as: "expression")
                let end = nextToken.range.upperBound
                try requireToken(.rbracket)
                expression = Expression(
                    type: .subscript(expression, rhs),
                    range: expression.range.lowerBound ..< end
                )
            default:
                break loop
            }
        }
        return expression
    }

    mutating func readTerm() throws -> Expression? {
        guard var lhs = try readOperand() else {
            return nil
        }
        while case let .infix(op) = nextToken.type,
              [.times, .divide, .modulo].contains(op)
        {
            removeFirst()
            let rhs = try require(readOperand(), as: "operand")
            lhs = Expression(
                type: .infix(lhs, op, rhs),
                range: lhs.range.lowerBound ..< rhs.range.upperBound
            )
        }
        return lhs
    }

    mutating func readSum() throws -> Expression? {
        guard var lhs = try readTerm() else {
            return nil
        }
        while case let .infix(op) = nextToken.type, [.plus, .minus].contains(op) {
            removeFirst()
            let rhs = try require(readTerm(), as: "operand")
            lhs = Expression(
                type: .infix(lhs, op, rhs),
                range: lhs.range.lowerBound ..< rhs.range.upperBound
            )
        }
        return lhs
    }

    mutating func readRange() throws -> Expression? {
        guard var lhs = try readSum() else {
            return nil
        }
        if case .identifier("from") = lhs.type,
           let rhs = try readSum()
        {
            lhs = Expression(
                type: .tuple([lhs, rhs]),
                range: lhs.range.lowerBound ..< rhs.range.upperBound
            )
        }
        guard case .identifier("to") = nextToken.type else {
            return lhs
        }
        removeFirst()
        let rhs = try require(readSum(), as: "end value")
        return Expression(
            type: .infix(lhs, .to, rhs),
            range: lhs.range.lowerBound ..< rhs.range.upperBound
        )
    }

    mutating func readStep() throws -> Expression? {
        guard let lhs = try readRange() else {
            return nil
        }
        guard case .identifier("step") = nextToken.type else {
            return lhs
        }
        let start = self
        removeFirst()
        guard let rhs = try readSum() else {
            self = start
            return lhs
        }
        if case .identifier("step") = nextToken.type {
            // TODO: should multiple step values actually be permitted?
            // TODO: or is there a better error than "unexpected token"?
            throw ParserError(.unexpectedToken(nextToken, expected: nil))
        }
        return Expression(
            type: .infix(lhs, .step, rhs),
            range: lhs.range.lowerBound ..< rhs.range.upperBound
        )
    }

    mutating func readInRange() throws -> Expression? {
        guard let lhs = try readStep() else {
            return nil
        }
        if case let .infix(_, op, _) = lhs.type, [.to, .step].contains(op) {
            return lhs
        }
        guard case .identifier("in") = nextToken.type else {
            return lhs
        }
        removeFirst()
        let rhs = try require(readStep(), as: "range")
        return Expression(
            type: .infix(lhs, .in, rhs),
            range: lhs.range.lowerBound ..< rhs.range.upperBound
        )
    }

    mutating func readComparison() throws -> Expression? {
        let not = nextToken.type == .identifier("not") ? readToken() : nil
        guard var lhs = try readInRange() else {
            return not.map {
                Expression(type: .identifier("not"), range: $0.range)
            }
        }
        if case let .infix(op) = nextToken.type, [
            .lt, .lte, .gt, .gte, .equal, .unequal,
        ].contains(op) {
            removeFirst()
            // TODO: should we allow chained comparison operators?
            let not = nextToken.type == .identifier("not") ? readToken() : nil
            var rhs = try require(readSum(), as: "operand")
            if let not {
                rhs = Expression(type: .tuple([
                    Expression(type: .identifier("not"), range: not.range),
                    rhs,
                ]), range: not.range.lowerBound ..< rhs.range.upperBound)
            }
            lhs = Expression(
                type: .infix(lhs, op, rhs),
                range: lhs.range.lowerBound ..< rhs.range.upperBound
            )
        }
        return not.map {
            let not = Expression(type: .identifier("not"), range: $0.range)
            return Expression(
                type: .tuple([not, lhs]),
                range: $0.range.lowerBound ..< lhs.range.upperBound
            )
        } ?? lhs
    }

    mutating func readExpression() throws -> Expression? {
        guard var lhs = try readComparison() else {
            return nil
        }
        while case let .identifier(name) = nextToken.type,
              let op = InfixOperator(rawValue: name),
              [.and, .or].contains(op)
        {
            removeFirst()
            let rhs = try require(readComparison(), as: "operand")
            lhs = Expression(
                type: .infix(lhs, op, rhs),
                range: lhs.range.lowerBound ..< rhs.range.upperBound
            )
        }
        return lhs
    }

    mutating func readExpressions(allowLinebreaks: Bool = false) throws -> Expression? {
        var expressions = [Expression]()
        var lineExpressions = [Expression]()
        func appendLineExpressions() {
            switch lineExpressions.count {
            case 0:
                break
            case 1:
                expressions.append(lineExpressions[0])
            default:
                let range = lineExpressions[0].range.lowerBound ..< lineExpressions.last!.range.upperBound
                expressions.append(Expression(type: .tuple(lineExpressions), range: range))
            }
            lineExpressions.removeAll()
        }
        while var expression = try readExpression() {
            if case let .identifier(name) = expression.type, let block = try readBlock() {
                let range = expression.range.lowerBound ..< block.range.upperBound
                let identifier = Identifier(name: name, range: expression.range)
                expression = Expression(type: .block(identifier, block), range: range)
                expression = try readMemberOrSubscript(for: expression)
            }
            if allowLinebreaks {
                lineExpressions.append(expression)
                while readToken(.linebreak) {
                    appendLineExpressions()
                }
            } else {
                expressions.append(expression)
            }
        }
        if allowLinebreaks {
            appendLineExpressions()
        }
        return Expression(tuple: expressions[...])
    }

    mutating func readStatementType() throws -> StatementType? {
        if let statement = try readDefine() ?? readOption() {
            return statement
        }
        let start = self
        guard let identifier = readIdentifier(), identifier.name != "switch" else {
            self = start
            return try readExpressions().map { .expression($0.type) }
        }
        if nextToken.type == .call, case .function = Symbols.all[identifier.name]?.getter {
            // Function call syntax, not a command or read-only property getter
            self = start
            return try readExpressions().map { .expression($0.type) }
        }
        switch nextToken.type {
        case .infix, .dot, .identifier, .lbrace, .subscript:
            self = start
            guard let expression = try readExpressions() else {
                return nil
            }
            switch expression.type {
            case var .tuple(expressions) where expressions[0].type == .identifier(identifier.name):
                expressions.removeFirst()
                let expression: Expression?
                if expressions.count > 1 {
                    let range = expressions[0].range.lowerBound ..< expressions.last!.range.upperBound
                    expression = Expression(type: .tuple(expressions), range: range)
                } else {
                    expression = expressions.first
                }
                return .command(identifier, expression)
            default:
                return .expression(expression.type)
            }
        case .number, .linebreak, .keyword, .hexColor, .comment, .prefix, .string,
             .rbrace, .lparen, .call, .rparen, .lbracket, .rbracket, .eof:
            return try .command(identifier, readExpressions())
        }
    }

    mutating func readStatement() throws -> Statement? {
        let start = self
        guard let type = try readStatementType() else {
            return nil
        }
        let end = start[start.index(before: startIndex)]
        let range = start.nextToken.range.lowerBound ..< end.range.upperBound
        return Statement(type: type, range: range)
    }

    mutating func readStatements() throws -> [Statement] {
        _ = readToken(.linebreak)
        var statements = [Statement]()
        while let statement = try readStatement() {
            statements.append(statement)
            switch nextToken.type {
            case .linebreak:
                removeFirst()
            case .eof, .rbrace:
                break
            default:
                throw ParserError(.unexpectedToken(nextToken, expected: nil))
            }
        }
        return statements
    }
}
