import CoreMedia
import CoreVideo
import Foundation

enum Video {
    static let width = 1280
    static let height = 720
    static let duration = CMTime(value: 1, timescale: 30)
    static let deviceID = UUID(uuidString: "E9C8D817-C305-4541-AD1E-FDB2BEF99762")!
    static let obsID = UUID(uuidString: "7626645E-4425-469E-9D8B-97E0FA59AC75")!
    static let appID = "wang.karik.VanishCam"
    static let extensionID = appID + ".Camera"
    static let bounds = CGRect(x: 0, y: 0, width: width, height: height)

    // Neither the CMSampleBuffer nor the pixel buffer sent to CMIO is handed
    // to the display layer. Both frameworks can attach private metadata.
    static func outputSample(_ image: CVPixelBuffer, at time: CMTime, pool: FramePool) throws -> CMSampleBuffer? {
        guard CVPixelBufferGetWidth(image) == width, CVPixelBufferGetHeight(image) == height,
              CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
              let copy = pool.next(), CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard CVPixelBufferLockBaseAddress(copy, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(copy, []) }
        guard let src = CVPixelBufferGetBaseAddress(image), let dst = CVPixelBufferGetBaseAddress(copy) else { return nil }
        let a = CVPixelBufferGetBytesPerRow(image), b = CVPixelBufferGetBytesPerRow(copy)
        if a == b && a == width*4 { memcpy(dst,src,height*a) }
        else {
            for y in 0..<height { memcpy(dst.advanced(by:y*b),src.advanced(by:y*a),width*4) }
        }
        return try sample(copy,at:time)
    }

    static func sample(_ image: CVPixelBuffer, at time: CMTime) throws -> CMSampleBuffer {
        let format = try CMVideoFormatDescription(imageBuffer: image)
        let timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        return try CMSampleBuffer(imageBuffer: image, formatDescription: format, sampleTiming: timing)
    }
}

final class FramePool {
    private let pool: CVPixelBufferPool?
    private let limits = [kCVPixelBufferPoolAllocationThresholdKey: 6] as CFDictionary

    init(shared: Bool = true) {
        var settings: [CFString: Any] = [
            kCVPixelBufferWidthKey: Video.width,
            kCVPixelBufferHeightKey: Video.height,
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA
        ]
        if shared {
            settings[kCVPixelBufferIOSurfacePropertiesKey] = [:] as NSDictionary
            settings[kCVPixelBufferMetalCompatibilityKey] = true
        }
        var result: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, settings as CFDictionary, &result)
        pool = result
    }

    func next() -> CVPixelBuffer? {
        guard let pool else { return nil }
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limits, &pixelBuffer)
        return pixelBuffer
    }
}

struct FrameRates {
    var preview = 0.0
    var gesture = 0.0
    var sent = 0.0
}

// Count completed operations over the same wall-clock window on the video queue.
struct FrameMeter {
    var preview = 0, gesture = 0, sent = 0
    private var start: Double
    init(at time: Double) { start = time }
    mutating func read(at time: Double) -> FrameRates? {
        let elapsed = time-start
        guard elapsed >= 2 else { return nil }
        let result = FrameRates(preview: Double(preview)/elapsed, gesture: Double(gesture)/elapsed,
                                sent: Double(sent)/elapsed)
        self = FrameMeter(at:time)
        return result
    }
}
