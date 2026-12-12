import Foundation
import ImageIO
import CoreGraphics

public struct DecodedFrame: @unchecked Sendable {
    public let image: CGImage
    public let duration: TimeInterval

    public init(image: CGImage, duration: TimeInterval) {
        self.image = image
        self.duration = duration
    }
}

public final class DecodedEmoteMedia: @unchecked Sendable {
    public let frames: [DecodedFrame]
    public let totalDuration: TimeInterval
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let cumulativeTimes: [TimeInterval]
    /// Approximate decoded RGBA memory footprint in bytes (used for deterministic LRU budgeting).
    public let estimatedMemoryBytes: Int

    public var isAnimated: Bool { frames.count > 1 }
    public var firstFrame: CGImage? { frames.first?.image }
    public var aspectRatio: Double {
        guard pixelHeight > 0 else { return 1.0 }
        return Double(pixelWidth) / Double(pixelHeight)
    }

    public init(frames: [DecodedFrame]) {
        self.frames = frames
        if let first = frames.first {
            self.pixelWidth = first.image.width
            self.pixelHeight = first.image.height
        } else {
            self.pixelWidth = 28
            self.pixelHeight = 28
        }
        var sum: TimeInterval = 0
        var times: [TimeInterval] = []
        var totalBytes = 0
        times.reserveCapacity(frames.count)
        for frame in frames {
            sum += frame.duration
            times.append(sum)
            totalBytes += max(256, frame.image.bytesPerRow * frame.image.height)
        }
        self.totalDuration = max(0.01, sum)
        self.cumulativeTimes = times
        self.estimatedMemoryBytes = max(1024, totalBytes)
    }

    /// Returns the frame index corresponding to a shared animation clock timestamp (O(log N) binary search).
    public func frameIndex(at clockTime: TimeInterval) -> Int {
        guard !frames.isEmpty else { return -1 }
        if frames.count == 1 { return 0 }
        let modTime = clockTime.truncatingRemainder(dividingBy: totalDuration)
        let target = modTime < 0 ? modTime + totalDuration : modTime

        var lo = 0
        var hi = cumulativeTimes.count - 1
        while lo < hi {
            let mid = (lo + hi) >> 1
            if cumulativeTimes[mid] < target {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }
}

/// Fast native ImageIO decoder for static & animated emotes (WebP, GIF, APNG, PNG, JPEG).
public enum AnimatedImageDecoder {
    private static let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
    private static let maxSourceDimension = 4096
    private static let maxSourcePixels = 16_777_216 // 4096 x 4096
    private static let maxInspectableFrames = 600

    private static let delayDictionarySpecs: [(CFString, CFString, CFString)] = [
        (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
        (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
        (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime)
    ]

    /// Decodes image data into frames, capping max pixel dimension and rejecting decompression bombs.
    public static func decode(data: Data, maxPixelSize: Int = 96) -> DecodedEmoteMedia? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else {
            return nil
        }

        let rawCount = CGImageSourceGetCount(source)
        guard rawCount > 0 else { return nil }

        // Guard against image decompression bombs before decoding any pixel buffers.
        if let firstProps = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            let w = (firstProps[kCGImagePropertyPixelWidth] as? Int) ?? 0
            let h = (firstProps[kCGImagePropertyPixelHeight] as? Int) ?? 0
            if w > maxSourceDimension || h > maxSourceDimension || (w * h) > maxSourcePixels {
                return nil
            }
        }

        let count = min(rawCount, maxInspectableFrames)

        // Cap extreme animation frame counts cleanly: stride-decimate high-FPS/long animations to <= 90 frames
        // while preserving exact wall-clock timing (matches 30fps EmoteAnimationClock and cuts RAM 2-3x).
        let maxStoredFrames = 90
        let strideStep = count > maxStoredFrames ? Int(ceil(Double(count) / Double(maxStoredFrames))) : 1
        var frames: [DecodedFrame] = []
        frames.reserveCapacity(min(count, maxStoredFrames))

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]

        var i = 0
        while i < count && frames.count < maxStoredFrames {
            let cgImage: CGImage?
            if count == 1 {
                if let thumb = CGImageSourceCreateThumbnailAtIndex(source, i, thumbnailOptions as CFDictionary) {
                    cgImage = thumb
                } else if let full = CGImageSourceCreateImageAtIndex(source, i, nil) {
                    cgImage = downsampleIfNeeded(full, maxDimension: maxPixelSize)
                } else {
                    cgImage = nil
                }
            } else {
                // For multi-frame animated WebP/GIF, decode frame directly (thumbnail API can ignore frame deltas on some GIFs)
                if let full = CGImageSourceCreateImageAtIndex(source, i, [
                    kCGImageSourceShouldCacheImmediately: true
                ] as CFDictionary) {
                    cgImage = downsampleIfNeeded(full, maxDimension: maxPixelSize)
                } else {
                    cgImage = nil
                }
            }

            if let image = cgImage {
                var mergedDuration: TimeInterval = 0
                let endIdx = min(count, i + strideStep)
                for j in i..<endIdx {
                    mergedDuration += frameDuration(source: source, index: j)
                }
                frames.append(DecodedFrame(image: image, duration: max(0.02, mergedDuration)))
            }
            i += strideStep
        }

        guard !frames.isEmpty else { return nil }
        return DecodedEmoteMedia(frames: frames)
    }

    private static func frameDuration(source: CGImageSource, index: Int) -> TimeInterval {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else {
            return 0.08
        }

        for (dictKey, unclampedKey, clampedKey) in delayDictionarySpecs {
            if let dict = props[dictKey] as? [CFString: Any] {
                if let unclamped = dict[unclampedKey] as? Double, unclamped > 0.005 {
                    return max(0.02, unclamped)
                }
                if let delay = dict[clampedKey] as? Double, delay > 0.005 {
                    return max(0.02, delay)
                }
            }
        }

        return 0.08
    }

    private static func downsampleIfNeeded(_ image: CGImage, maxDimension: Int) -> CGImage {
        let w = image.width
        let h = image.height
        let maxSide = max(w, h)
        guard maxSide > maxDimension, maxSide > 0 else { return image }
        let scale = Double(maxDimension) / Double(maxSide)
        let newW = max(1, Int(round(Double(w) * scale)))
        let newH = max(1, Int(round(Double(h) * scale)))

        guard let ctx = CGContext(
            data: nil,
            width: newW,
            height: newH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: rgbColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        return ctx.makeImage() ?? image
    }
}
