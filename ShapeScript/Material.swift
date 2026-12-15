//
//  Material.swift
//  ShapeScript
//
//  Created by Nick Lockwood on 16/01/2019.
//  Copyright © 2019 Nick Lockwood. All rights reserved.
//

import Euclid

public typealias Color = Euclid.Color

public enum MaterialProperty: Hashable, Sendable, Codable {
    case color(Color)
    case texture(Texture)
}

public extension MaterialProperty {
    init?(_ value: Any) {
        switch value {
        case let color as Color:
            self = .color(color)
        case let texture as Texture:
            self = .texture(texture)
        default:
            return nil
        }
    }

    var color: Color? {
        switch self {
        case let .color(color):
            color
        case .texture:
            nil
        }
    }

    var texture: Texture? {
        switch self {
        case let .texture(texture):
            texture
        case .color:
            nil
        }
    }
}

extension MaterialProperty {
    var isFinite: Bool {
        switch self {
        case let .color(color): color.isFinite
        case let .texture(texture): texture.intensity.isFinite
        }
    }

    var averageOpacity: Double {
        switch self {
        case let .color(color):
            color.alpha
        case let .texture(texture):
            texture.averageOpacity
        }
    }

    var averageLuminance: Double {
        switch self {
        case let .color(color):
            color.luminance
        case let .texture(texture):
            texture.averageLuminance * texture.intensity
        }
    }
}

public struct Material: Hashable, Sendable, Codable {
    public var opacity: Optional<MaterialProperty>
    public var albedo: Optional<MaterialProperty>
    public var normals: Optional<Texture>
    public var metallicity: Optional<MaterialProperty>
    public var roughness: Optional<MaterialProperty>
    public var glow: Optional<MaterialProperty>
    public var wrapMode: Optional<Mesh.WrapMode>
}

extension Mesh.WrapMode {
    private static let scriptModes: [Self] = [.default, .shrink, .tube, .box, .none]
    static let scriptEnum = Enum.named("textureWrap", scriptModes.map(\.scriptName))

    var scriptName: String {
        switch self {
        case .default: "default"
        case .shrink: "shrink"
        case .tube: "tube"
        case .box: "box"
        case .none: "none"
        }
    }

    var scriptValue: Value { Self.scriptEnum.member(scriptName)!.value }

    init?(scriptValue: Value?) {
        guard let name = scriptValue?.stringValue,
              let mode = Self.scriptModes.first(where: { $0.scriptName == name })
        else { return nil }
        self = mode
    }
}

public extension Material {
    static let `default`: Material = .init()

    init(color: Color? = nil) {
        self.init(
            opacity: nil,
            albedo: color.map { .color($0) },
            normals: nil,
            metallicity: nil,
            roughness: nil,
            glow: nil,
            wrapMode: nil
        )
    }

    var isOpaque: Bool {
        averageOpacity > 0.999
    }

    var isVisible: Bool {
        averageOpacity > 0.001
    }

    var color: Color? {
        albedo?.color
    }

    var texture: Texture? {
        albedo?.texture
    }
}

extension Material {
    var isFinite: Bool {
        normals?.intensity.isFinite != false &&
            [opacity, albedo, metallicity, roughness, glow].allSatisfy { $0?.isFinite != false }
    }

    var averageOpacity: Double {
        opacityPropertyAverageOpacity * (albedo?.averageOpacity ?? 1)
    }

    /// Opacity properties use alpha when present; opaque properties fall back
    /// to luminance so grayscale opacity masks work without alpha channels.
    var opacityPropertyAverageOpacity: Double {
        guard let opacity else {
            return 1
        }
        switch opacity {
        case let .color(color):
            return color.alpha < 1 ? color.alpha : color.luminance
        case let .texture(texture):
            let alpha = texture.averageOpacity
            return (alpha < 1 ? alpha : texture.averageLuminance) * texture.intensity
        }
    }
}

// Material overrides replace paint channels, but a numeric opacity scales the
// source opacity independently of the alpha embedded in its color or texture.
extension Material {
    func withOverrides(_ override: Material) -> Material {
        var result = self
        if override.opacity != nil, opacityPropertyAverageOpacity == 1 {
            result.opacity = override.opacity
        } else if override.opacity?.color != nil {
            let multiplier = override.opacityPropertyAverageOpacity
            switch opacity ?? .color(.white) {
            case .color:
                let alpha = opacityPropertyAverageOpacity * multiplier
                result.opacity = .color(.init(white: alpha, alpha: alpha))
            case let .texture(texture):
                result.opacity = .texture(texture.withIntensity(texture.intensity * multiplier))
            }
        }
        result.albedo = override.albedo ?? albedo
        result.normals = override.normals ?? normals
        result.glow = override.glow ?? glow
        result.metallicity = override.metallicity ?? metallicity
        result.roughness = override.roughness ?? roughness
        return result
    }
}
