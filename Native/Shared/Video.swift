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
