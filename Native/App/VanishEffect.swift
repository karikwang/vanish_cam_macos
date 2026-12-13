import CoreImage
import Vision
import Foundation

struct Trigger {
    private var started: Double?
    private var released: Double?
    private var armed = true

    mutating func update(seen: Bool, at time: Double) -> Bool {
        if !seen {
            started = nil
            if released == nil { released = time }
            if let released, time - released >= 0.35 { armed = true }
            return false
        }
        released = nil
        guard armed else { return false }
        if started == nil { started = time }
        guard let started, time - started >= 0.32 else { return false }
        armed = false
        return true
    }
}

final class HandDetector {
    private let request = VNDetectHumanHandPoseRequest()
    private let queue = DispatchQueue(label: "wang.karik.vanish.hand", qos: .userInitiated)
    private let slot = DispatchSemaphore(value: 1)

    init() { request.maximumHandCount = 1 }

    func check(_ image: CVPixelBuffer, completion: @escaping (Result<Bool, Error>) -> Void) {
        guard slot.wait(timeout: .now()) == .success else { return }
        queue.async {
            defer { self.slot.signal() }
            autoreleasepool {
                completion(Result {
                    try VNImageRequestHandler(cvPixelBuffer: image, orientation: .up).perform([self.request])
                    guard let hand = self.request.results?.first else { return false }
                    return try self.isVictory(hand)
                })
            }
        }
    }

    private func isVictory(_ hand: VNHumanHandPoseObservation) throws -> Bool {
        let points = try hand.recognizedPoints(.all)
        typealias Joint = VNHumanHandPoseObservation.JointName
        func position(_ key: Joint) -> CGPoint? {
            guard let p = points[key], p.confidence > 0.35 else { return nil }
            return CGPoint(x: p.location.x * 16 / 9, y: p.location.y)
        }
        func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
        guard let wrist = position(.wrist), let index = position(.indexTip),
              let middle = position(.middleTip), let base = position(.middleMCP) else { return false }
        func extensionRatio(_ tip: Joint, _ pip: Joint) -> CGFloat? {
            guard let a = position(tip), let b = position(pip) else { return nil }
            return distance(a, wrist) / max(0.001, distance(b, wrist))
        }
        guard let i = extensionRatio(.indexTip, .indexPIP),
              let m = extensionRatio(.middleTip, .middlePIP),
              let r = extensionRatio(.ringTip, .ringPIP),
              let p = extensionRatio(.littleTip, .littlePIP) else { return false }
        return i > 1.16 && m > 1.16 && r < 1.12 && p < 1.12 &&
            distance(index, middle) > 0.42 * distance(base, wrist)
    }
}

struct Fade {
    private(set) var hidden = false
    private var from: Double = 0
    private var start: Double = 0

    mutating func toggle(at time: Double) {
        from = amount(at: time)
        hidden.toggle()
        start = time
    }

    func amount(at time: Double) -> Double {
        let t = min(max((time - start) / 0.65, 0), 1)
        return from + ((hidden ? 1 : 0) - from) * t * t * (3 - 2 * t)
    }
}
