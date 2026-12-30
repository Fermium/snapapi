import CoreGraphics
import Foundation

public struct Mask: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// In fractions of the whole camera frame, so a mask stays on the scene when the crop changes.
    public var rect: UnitRect

    public init(id: UUID = UUID(), rect: UnitRect) {
        self.id = id
        self.rect = rect
    }
}

/// Where the logo sits, in fractions of the cropped picture. Its height follows from the PNG's proportions.
public struct LogoPlacement: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double

    public init(x: Double, y: Double, width: Double) {
        self.x = x
        self.y = y
        self.width = width
    }

    public static let initial = LogoPlacement(x: 0.04, y: 0.04, width: 0.2)
}

/// What happens to every frame before it is encoded: turn, then crop, then masks, then logo.
/// Crop and masks are fractions of the turned frame.
public struct Edit: Codable, Hashable, Sendable {
    /// Quarter turns clockwise, 0 to 3.
    public private(set) var turns: Int
    public var crop: UnitRect
    public var masks: [Mask]
    public var logo: LogoPlacement?

    public init(turns: Int = 0, crop: UnitRect = .full, masks: [Mask] = [], logo: LogoPlacement? = nil) {
        self.turns = Self.whole(turns)
        self.crop = crop
        self.masks = masks
        self.logo = logo
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        turns = Self.whole(try c.decodeIfPresent(Int.self, forKey: .turns) ?? 0)
        crop = try c.decode(UnitRect.self, forKey: .crop)
        masks = try c.decode([Mask].self, forKey: .masks)
        logo = try c.decodeIfPresent(LogoPlacement.self, forKey: .logo)
    }

    private static func whole(_ turns: Int) -> Int { (turns % 4 + 4) % 4 }

    /// Turns the picture. The crop and the masks turn along, so what was hidden stays hidden.
    public mutating func turn(to wanted: Int) {
        let steps = Self.whole(Self.whole(wanted) - turns)
        for _ in 0..<steps {
            crop = crop.turned
            for i in masks.indices { masks[i].rect = masks[i].rect.turned }
        }
        turns = Self.whole(wanted)
    }
}

/// The sizes that decide how tall the logo is on the camera frame, which is what the editor draws on.
public struct LogoGeometry: Sendable {
    public var frame: CGSize
    public var logo: CGSize

    public init(frame: CGSize, logo: CGSize) {
        self.frame = frame
        self.logo = logo
    }

    /// Height over width of the logo in fractions of the frame.
    public var aspect: Double {
        guard logo.width > 0, frame.height > 0 else { return 1 }
        return Double(logo.height / logo.width * frame.width / frame.height)
    }

    /// The first place for a new logo: top left, small enough to fit.
    public func initial(crop: UnitRect) -> LogoPlacement {
        var p = LogoPlacement.initial
        let height = p.width * crop.width * aspect, room = crop.height * 0.5
        if height > room { p.width *= room / height }
        return p
    }
}
