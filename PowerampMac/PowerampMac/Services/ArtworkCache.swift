//
//  ArtworkCache.swift
//  PowerampMac
//

import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

actor ArtworkCache {
    static let shared = ArtworkCache()

    private let memoryFullCache = NSCache<NSString, NSImage>()
    private let memoryThumbCache = NSCache<NSString, NSImage>()
    private let cacheDirectory: URL

    private init() {
        memoryFullCache.countLimit = 40
        memoryThumbCache.countLimit = 200

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        cacheDirectory = appSupport
            .appendingPathComponent("PowerampMac", isDirectory: true)
            .appendingPathComponent("ArtworkCache", isDirectory: true)

        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    nonisolated func cacheKey(for data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated func cachedArtworkExists(forKey key: String) -> Bool {
        let fullURL = cacheDirectory.appendingPathComponent("\(key)_full.jpg")
        let thumbURL = cacheDirectory.appendingPathComponent("\(key)_thumb.jpg")
        return FileManager.default.fileExists(atPath: fullURL.path)
            && FileManager.default.fileExists(atPath: thumbURL.path)
    }

    func clearCache() {
        memoryFullCache.removeAllObjects()
        memoryThumbCache.removeAllObjects()
        let fm = FileManager.default
        if let contents = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for url in contents {
                try? fm.removeItem(at: url)
            }
        }
        try? fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    /// Stores resized full (1024px) and thumb (480px) artwork on disk if not already present,
    /// returning `(artworkKey, palette)`.
    func storeArtworkIfNeeded(data: Data) -> (key: String, palette: ArtworkPalette)? {
        guard !data.isEmpty else { return nil }
        let key = cacheKey(for: data)

        let fullURL = cacheDirectory.appendingPathComponent("\(key)_full.jpg")
        let thumbURL = cacheDirectory.appendingPathComponent("\(key)_thumb.jpg")

        var fullCGImage: CGImage?
        if !FileManager.default.fileExists(atPath: fullURL.path),
           let cg = Self.downsampledCGImage(from: data, maxDimension: 1024),
           let jpeg = Self.jpegData(for: cg, quality: 0.9) {
            try? jpeg.write(to: fullURL, options: .atomic)
            let nsImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            memoryFullCache.setObject(nsImage, forKey: key as NSString)
            fullCGImage = cg
        }

        var thumbCGImage: CGImage?
        if !FileManager.default.fileExists(atPath: thumbURL.path),
           let cg = Self.downsampledCGImage(from: data, maxDimension: 480),
           let jpeg = Self.jpegData(for: cg, quality: 0.84) {
            try? jpeg.write(to: thumbURL, options: .atomic)
            let nsImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            memoryThumbCache.setObject(nsImage, forKey: key as NSString)
            thumbCGImage = cg
        }

        let paletteCG = fullCGImage ?? thumbCGImage ?? Self.downsampledCGImage(from: data, maxDimension: 240)
        guard let paletteCG else { return nil }
        let palette = Self.extractPalette(from: paletteCG)
        return (key, palette)
    }

    func image(forKey key: String, thumbnail: Bool) -> NSImage? {
        let nsKey = key as NSString
        if thumbnail, let cached = memoryThumbCache.object(forKey: nsKey) {
            return cached
        }
        if !thumbnail, let cached = memoryFullCache.object(forKey: nsKey) {
            return cached
        }

        let suffix = thumbnail ? "thumb" : "full"
        let fileURL = cacheDirectory.appendingPathComponent("\(key)_\(suffix).jpg")
        if let image = NSImage(contentsOf: fileURL) {
            if thumbnail {
                memoryThumbCache.setObject(image, forKey: nsKey)
            } else {
                memoryFullCache.setObject(image, forKey: nsKey)
            }
            return image
        }
        return nil
    }

    nonisolated static func extractPalette(from image: NSImage) -> ArtworkPalette {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return .defaultDark
        }
        return extractPalette(from: cgImage)
    }

    nonisolated private static func extractPalette(from cgImage: CGImage) -> ArtworkPalette {
        let size = 24
        let bytesPerPixel = 4
        let bytesPerRow = size * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: size * size * bytesPerPixel)

        guard let context = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return .defaultDark
        }

        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        struct ColorSample {
            let r: Double
            let g: Double
            let b: Double
            let score: Double
        }

        var totalR = 0.0
        var totalG = 0.0
        var totalB = 0.0
        var count = 0.0
        var bestAccent: ColorSample?
        var bestPrimary: ColorSample?

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255.0
            let g = Double(pixels[i + 1]) / 255.0
            let b = Double(pixels[i + 2]) / 255.0

            let maxC = max(r, g, b)
            let minC = min(r, g, b)
            let delta = maxC - minC
            let saturation = maxC > 0 ? delta / maxC : 0
            let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b

            totalR += r
            totalG += g
            totalB += b
            count += 1

            // Vibrant accent: prefer saturated, mid-to-bright colors
            let accentScore = saturation * 2.2 + (luminance > 0.2 && luminance < 0.85 ? 0.8 : 0.1)
            if bestAccent == nil || accentScore > bestAccent!.score {
                bestAccent = ColorSample(r: r, g: g, b: b, score: accentScore)
            }

            // Primary backdrop: prefer rich mid-dark colors
            let primaryScore = saturation * 1.4 + (1.0 - abs(luminance - 0.35))
            if bestPrimary == nil || primaryScore > bestPrimary!.score {
                bestPrimary = ColorSample(r: r, g: g, b: b, score: primaryScore)
            }
        }

        let avgR = count > 0 ? totalR / count : 0.15
        let avgG = count > 0 ? totalG / count : 0.18
        let avgB = count > 0 ? totalB / count : 0.26

        let primary = bestPrimary.map {
            tuneColor(r: $0.r, g: $0.g, b: $0.b, minBrightness: 0.22, maxBrightness: 0.52, saturationBoost: 1.2)
        } ?? tuneColor(r: avgR, g: avgG, b: avgB, minBrightness: 0.20, maxBrightness: 0.48, saturationBoost: 1.15)

        let secondary = tuneColor(
            r: avgR * 0.65,
            g: avgG * 0.65,
            b: avgB * 0.65,
            minBrightness: 0.08,
            maxBrightness: 0.22,
            saturationBoost: 1.05
        )

        let accent = bestAccent.map {
            tuneColor(r: $0.r, g: $0.g, b: $0.b, minBrightness: 0.55, maxBrightness: 0.92, saturationBoost: 1.35)
        } ?? ArtworkPalette.defaultDark.accentHex

        return ArtworkPalette(primaryHex: primary, secondaryHex: secondary, accentHex: accent)
    }

    nonisolated private static func tuneColor(
        r: Double,
        g: Double,
        b: Double,
        minBrightness: Double,
        maxBrightness: Double,
        saturationBoost: Double
    ) -> String {
        let color = NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        var h: CGFloat = 0
        var s: CGFloat = 0
        var br: CGFloat = 0
        var a: CGFloat = 0
        color.getHue(&h, saturation: &s, brightness: &br, alpha: &a)

        let tunedS = min(1.0, max(0.08, s * saturationBoost))
        let tunedB = min(maxBrightness, max(minBrightness, br))
        let tuned = NSColor(hue: h, saturation: tunedS, brightness: tunedB, alpha: 1.0)

        var rr: CGFloat = 0
        var gg: CGFloat = 0
        var bb: CGFloat = 0
        tuned.getRed(&rr, green: &gg, blue: &bb, alpha: &a)

        return String(
            format: "#%02X%02X%02X",
            Int((rr * 255).rounded()),
            Int((gg * 255).rounded()),
            Int((bb * 255).rounded())
        )
    }

    nonisolated private static func downsampledCGImage(from data: Data, maxDimension: Int) -> CGImage? {
        guard maxDimension > 0,
              let source = CGImageSourceCreateWithData(
                  data as CFData,
                  [kCGImageSourceShouldCache: false] as CFDictionary
              ) else {
            return nil
        }

        // Clamp to true pixel dimensions so DPI metadata never shrinks covers and small art is never upscaled
        var targetMax = maxDimension
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? Int,
           let height = props[kCGImagePropertyPixelHeight] as? Int {
            let longest = max(width, height)
            if longest > 0 {
                targetMax = min(maxDimension, longest)
            }
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMax
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    nonisolated private static func jpegData(for cgImage: CGImage, quality: CGFloat) -> Data? {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return mutableData as Data
    }
}
