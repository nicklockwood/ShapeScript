//
//  Euclid+Extensions.swift
//  ShapeScript Lib
//
//  Created by Nick Lockwood on 19/10/2021.
//  Copyright © 2021 Nick Lockwood. All rights reserved.
//

import Euclid

enum TextDirection: String, CaseIterable {
    case natural, ltr, rtl
}

extension Color {
    init(unchecked components: [Double]) {
        if let color = Color(components) {
            self = color
        } else {
            assertionFailure()
            self = .clear
        }
    }
}

extension Angle {
    var halfturns: Double {
        radians / .pi
    }

    init(halfturns: Double) {
        self.init(radians: halfturns * .pi)
    }

    static func halfturns(_ halfturns: Double) -> Angle {
        self.init(halfturns: halfturns)
    }
}

extension Rotation {
    var rollYawPitchInHalfTurns: [Double] {
        [roll.halfturns, yaw.halfturns, pitch.halfturns]
    }

    var isFinite: Bool {
        rollYawPitchInHalfTurns.allSatisfy(\.isFinite)
    }

    init(rollYawPitchInHalfTurns: [Double]) {
        var roll = 0.0, yaw = 0.0, pitch = 0.0
        switch rollYawPitchInHalfTurns.count {
        case 3...:
            pitch = rollYawPitchInHalfTurns[2]
            fallthrough
        case 2:
            yaw = rollYawPitchInHalfTurns[1]
            fallthrough
        case 1:
            roll = rollYawPitchInHalfTurns[0]
        default:
            break
        }
        self.init(
            roll: .halfturns(roll),
            yaw: .halfturns(yaw),
            pitch: .halfturns(pitch)
        )
    }
}

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

#if canImport(CoreText)

import CoreText

extension CTFont {
    static func familyNames(in list: String) -> [String] {
        list.split(separator: ",").map {
            unquotedFamilyName(String($0))
        }.filter { !$0.isEmpty }
    }

    static func unquotedFamilyName(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.count > 1, let quote = name.first, quote == "\"" || quote == "'", name.last == quote {
            return String(name.dropFirst().dropLast())
        }
        return name
    }

    static func matching(_ name: String, size: CGFloat) -> CTFont? {
        let name = switch name.lowercased() {
        case "serif": "Times"
        case "sans-serif": "Helvetica"
        case "monospace": "Courier"
        default: name
        }
        let font = CTFontCreateWithName(name as CFString, size, nil)
        let fullName = CTFontCopyFullName(font) as String
        // Core Text returns a fallback font if the requested name cannot be matched.
        let names = [fullName, CTFontCopyPostScriptName(font) as String, CTFontCopyFamilyName(font) as String]
        let lowercasedName = name.lowercased()
        return names.contains { $0.lowercased() == lowercasedName } ||
            fullName.lowercased().hasPrefix("\(lowercasedName) ") ? font : nil
    }

    func withTraits(_ traits: CTFontSymbolicTraits, mask: CTFontSymbolicTraits) -> CTFont? {
        let requested = traits.intersection(mask)
        if CTFontGetSymbolicTraits(self).intersection(mask) == requested {
            return self
        }
        guard let font = CTFontCreateCopyWithSymbolicTraits(self, 0, nil, traits, mask),
              CTFontGetSymbolicTraits(font).intersection(mask) == requested
        else {
            return nil
        }
        return font
    }
}

extension NSAttributedString {
    convenience init(
        string: String,
        font: String?,
        color: Color?,
        linespacing: Double?,
        letterspacing: Double? = nil,
        direction: TextDirection = .natural
    ) {
        var fontName = (font ?? "Helvetica") as CFString
        #if canImport(CoreGraphics)
        fontName = CGFont(fontName)?.postScriptName ?? fontName
        #endif
        let font = CTFontCreateWithName(fontName as CFString, 1, nil)
        var attributes = [NSAttributedString.Key.font: font as Any]
        if let letterspacing, letterspacing != 0 {
            attributes[NSAttributedString.Key(kCTTrackingAttributeName as String)] = letterspacing
        }
        #if canImport(AppKit) || canImport(UIKit)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = CGFloat(linespacing ?? 0)
        if direction != .natural {
            paragraphStyle.alignment = .left
            paragraphStyle.baseWritingDirection = direction == .rtl ? .rightToLeft : .leftToRight
        }
        attributes[.paragraphStyle] = paragraphStyle
        attributes[.foregroundColor] = color.map(OSColor.init)
        #endif
        self.init(string: string, attributes: attributes)
    }
}

#endif

extension TextAlignment {
    init(_ value: Value?) {
        let names: [String] = value?.values.compactMap {
            guard case let .enumCase(value) = $0.unpretransformed() else { return nil }
            return value.name
        } ?? []
        self.init(
            horizontal: names.first.flatMap(Horizontal.init(rawValue:)) ?? .left,
            vertical: names.dropFirst().first.flatMap(Vertical.init(rawValue:)) ?? .baseline
        )
    }
}

extension Path {
    /// Create an array of text paths
    static func text(
        _ text: [TextValue],
        along: Path? = nil,
        width: Double? = nil,
        alignment: TextAlignment = .init(),
        direction: TextDirection = .natural,
        detail: Int = 2,
        isCancelled: CancellationHandler
    ) -> [Path] {
        #if canImport(CoreText)
        let attributedString = NSMutableAttributedString()
        for text in text {
            var string = text.string
            if attributedString.length > 0, text.continuesLine != true {
                string = "\n\(string)"
            }
            attributedString.append(NSAttributedString(
                string: string,
                font: text.font,
                color: text.color,
                linespacing: text.linespacing,
                letterspacing: text.letterspacing,
                direction: direction
            ))
        }
        return Path.text(
            attributedString,
            alignment: alignment,
            along: along,
            width: width,
            detail: detail,
            isCancelled: isCancelled
        )
        #else
        // TODO: throw error when CoreText not available
        return []
        #endif
    }
}
