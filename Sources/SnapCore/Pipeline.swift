import CoreGraphics
import Foundation
import ImageIO
import libwebp

public enum PipelineError: Error, Equatable {
    case cannotRender
    case cannotEncode(ImageFormat)
    case badLogo
}

public enum ImageFormat: String, Codable, CaseIterable, Sendable, Identifiable {
    case jpeg, png, avif, webp

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .jpeg: "JPEG"
        case .png: "PNG"
        case .avif: "AVIF"
        case .webp: "WebP"
        }
    }

    public var isLossy: Bool { self != .png }
    public var mimeType: String { "image/\(rawValue)" }
    public var fileExtension: String { self == .jpeg ? "jpg" : rawValue }

    var typeIdentifier: String? {
        switch self {
        case .jpeg: "public.jpeg"
        case .png: "public.png"
        case .avif: "public.avif"
        case .webp: nil
        }
    }
}

public struct Encoding: Codable, Hashable, Sendable {
    public var format: ImageFormat
    /// 0.1 to 1. PNG ignores it.
    public var quality: Double

    public init(format: ImageFormat = .jpeg, quality: Double = 0.8) {
        self.format = format
        self.quality = quality
    }

    /// Two encodings with the same key give the same bytes.
    var key: Encoding { format.isLossy ? self : Encoding(format: format, quality: 1) }
}

public enum Pipeline {
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    static func context(_ width: Int, _ height: Int, alpha: CGImageAlphaInfo) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: alpha.rawValue)
    }

    /// Turn, crop, masks, then logo. The result is a new opaque picture: nothing under a mask survives in it.
    public static func render(_ camera: CGImage, edit: Edit, logo: CGImage? = nil) throws -> CGImage {
        guard let frame = turned(camera, edit.turns) else { throw PipelineError.cannotRender }
        let crop = edit.crop.pixels(width: frame.width, height: frame.height)
        let size = CGRect(origin: .zero, size: crop.size)
        guard let cropped = frame.cropping(to: crop),
              let c = context(Int(crop.width), Int(crop.height), alpha: .noneSkipLast) else { throw PipelineError.cannotRender }
        let black = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        c.setFillColor(black)
        c.fill(size)
        c.interpolationQuality = .none
        c.draw(cropped, in: size)

        c.setShouldAntialias(false)
        for mask in edit.masks {
            let r = mask.rect.coveringPixels(width: frame.width, height: frame.height).intersection(crop)
            guard !r.isNull, !r.isEmpty else { continue }
            c.fill(CGRect(x: r.minX - crop.minX, y: crop.maxY - r.maxY, width: r.width, height: r.height))
        }

        if let logo, let p = edit.logo {
            c.setShouldAntialias(true)
            c.interpolationQuality = .high
            let w = p.width * crop.width
            let h = w * CGFloat(logo.height) / CGFloat(logo.width)
            c.draw(logo, in: CGRect(x: p.x * crop.width, y: crop.height - p.y * crop.height - h, width: w, height: h))
        }
        guard let out = c.makeImage() else { throw PipelineError.cannotRender }
        return out
    }

    /// The picture after quarter turns clockwise.
    public static func turned(_ image: CGImage, _ turns: Int) -> CGImage? {
        guard turns != 0 else { return image }
        let w = image.width, h = image.height, onItsSide = turns % 2 != 0
        guard let c = context(onItsSide ? h : w, onItsSide ? w : h, alpha: .noneSkipLast) else { return nil }
        c.interpolationQuality = .none
        c.translateBy(x: CGFloat(c.width) / 2, y: CGFloat(c.height) / 2)
        c.rotate(by: -CGFloat(turns) * .pi / 2)
        c.draw(image, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        return c.makeImage()
    }

    /// Bytes with no metadata beyond what the format needs.
    public static func encode(_ image: CGImage, _ encoding: Encoding) throws -> Data {
        let quality = encoding.quality.isFinite ? min(max(encoding.quality, 0.05), 1) : 0.8
        guard let type = encoding.format.typeIdentifier else { return try webp(image, quality: quality) }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else {
            throw PipelineError.cannotEncode(encoding.format)
        }
        let options = encoding.format.isLossy ? [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary : nil
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination), data.length > 0 else { throw PipelineError.cannotEncode(encoding.format) }
        return data as Data
    }

    private static func webp(_ image: CGImage, quality: Double) throws -> Data {
        guard image.width <= Int(WEBP_MAX_DIMENSION), image.height <= Int(WEBP_MAX_DIMENSION),
              let c = context(image.width, image.height, alpha: .noneSkipLast) else { throw PipelineError.cannotEncode(.webp) }
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let pixels = c.data?.assumingMemoryBound(to: UInt8.self) else { throw PipelineError.cannotEncode(.webp) }

        var config = WebPConfig()
        var picture = WebPPicture()
        var writer = WebPMemoryWriter()
        guard WebPConfigPreset(&config, WEBP_PRESET_PHOTO, Float(quality * 100)) != 0, WebPPictureInit(&picture) != 0 else {
            throw PipelineError.cannotEncode(.webp)
        }
        config.thread_level = 1
        WebPMemoryWriterInit(&writer)
        defer {
            WebPPictureFree(&picture)
            WebPMemoryWriterClear(&writer)
        }
        picture.width = Int32(image.width)
        picture.height = Int32(image.height)
        guard WebPPictureImportRGBX(&picture, pixels, Int32(c.bytesPerRow)) != 0 else { throw PipelineError.cannotEncode(.webp) }
        let ok = withUnsafeMutablePointer(to: &writer) { pointer -> Bool in
            picture.writer = WebPMemoryWrite
            picture.custom_ptr = UnsafeMutableRawPointer(pointer)
            return WebPEncode(&config, &picture) != 0
        }
        guard ok, let bytes = writer.mem, writer.size > 0 else { throw PipelineError.cannotEncode(.webp) }
        return Data(bytes: bytes, count: writer.size)
    }

    public static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Accepts PNG files only.
    public static func logo(from data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.png",
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width > 0, image.height > 0 else { throw PipelineError.badLogo }
        return image
    }

    /// A small copy for the history.
    public static func thumbnail(_ image: CGImage, longest: Int = 320) -> CGImage? {
        let scale = min(1, Double(longest) / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        guard let c = context(w, h, alpha: .noneSkipLast) else { return nil }
        c.interpolationQuality = .high
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()
    }
}
