import CoreImage
import Vision
import Foundation
import ImageIO

enum Effect: String, CaseIterable {
    case fade = "渐变隐身", smoke = "替身术", particles = "粒子消散", teleport = "瞬间移动"
    var gesture: String {
        switch self {
        case .fade, .particles: return "剪刀手"
        case .smoke: return "双手合十"
        case .teleport: return "双指并拢抵住额头 1 秒"
        }
    }
    var duration: Double {
        switch self {
        case .fade: return 1.2
        case .smoke: return 1.45
        case .particles: return 2.1
        case .teleport: return 0.52
        }
    }
}

struct Trigger {
    private var started: Double?
    private var released: Double?
    private var armed = true
    private var previous: Double?
    let hold: Double
    init(hold: Double = 0.32) { self.hold = hold }

    mutating func update(seen: Bool, at time: Double) -> Bool {
        if let previous, time - previous > 0.55 { started = nil }
        previous = time
        if !seen {
            started = nil
            if released == nil { released = time }
            if let released, time - released >= 0.35 { armed = true }
            return false
        }
        released = nil
        guard armed else { return false }
        if started == nil { started = time }
        guard let started, time - started >= hold else { return false }
        armed = false
        return true
    }
}

typealias Joint = VNHumanHandPoseObservation.JointName
typealias Hand = [Joint: CGPoint]
private func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

struct Pose {
    static func matches(_ mode: Effect, hands: [Hand], face: CGRect?) -> Bool {
        if mode == .smoke {
            guard hands.count == 2, let a = hands[0][.wrist], let b = hands[1][.wrist],
                  let c = hands[0][.middleMCP], let d = hands[1][.middleMCP],
                  let e = hands[0][.middleTip], let f = hands[1][.middleTip] else { return false }
            let l = dist(a,c), r = dist(b,d), size = (l+r)/2
            let dot = (c.x-a.x)*(d.x-b.x) + (c.y-a.y)*(d.y-b.y)
            return min(l,r) > 0.015 && max(l,r) < 2.2*min(l,r) && dot > 0.25*l*r &&
                dist(c,d) < 1.55*size && dist(e,f) < 1.9*size && dist(a,e) > l && dist(b,f) > r
        }
        return hands.contains { points in
            guard let wrist = points[.wrist], let index = points[.indexTip],
                  let middle = points[.middleTip], let base = points[.middleMCP] else { return false }
            func ratio(_ tip: Joint, _ pip: Joint) -> CGFloat? {
                guard let a = points[tip], let b = points[pip] else { return nil }
                return dist(a,wrist) / max(0.001,dist(b,wrist))
            }
            guard let i = ratio(.indexTip,.indexPIP), let m = ratio(.middleTip,.middlePIP) else { return false }
            let r = ratio(.ringTip,.ringPIP), p = ratio(.littleTip,.littlePIP)
            if mode == .teleport {
                guard let face, i > 1.04, m > 1.04, (r ?? 1) < 1.12 || (p ?? 1) < 1.12,
                      dist(index, middle) < 0.58 * dist(middle,base) else { return false }
                let mid = CGPoint(x: (index.x+middle.x)/2, y: (index.y+middle.y)/2)
                let forehead = CGPoint(x: face.midX, y: face.maxY - 0.13*face.height)
                return dist(mid,forehead) < max(face.width * 0.52,face.height * 0.4)
            }
            guard let r, let p else { return false }
            return i > 1.16 && m > 1.16 && r < 1.12 && p < 1.12 && dist(index,middle) > 0.42*dist(base,wrist)
        }
    }
}

final class HandDetector {
    private let request = VNDetectHumanHandPoseRequest()
    private let faces = VNDetectFaceRectanglesRequest()
    private let queue = DispatchQueue(label: "wang.karik.vanish.hand", qos: .userInitiated)
    private let slot = DispatchSemaphore(value: 1)
    private let mode: Effect
    private var lastFace: (CGRect,Double)?

    init(mode: Effect) {
        self.mode = mode
        request.maximumHandCount = mode == .smoke ? 2 : 1
    }

    func check(_ image: CVPixelBuffer, completion: @escaping (Result<Bool, Error>) -> Void) {
        guard slot.wait(timeout: .now()) == .success else { return }
        queue.async {
            defer { self.slot.signal() }
            autoreleasepool {
                completion(Result {
                    let handler = VNImageRequestHandler(cvPixelBuffer: image, orientation: .up)
                    let requests: [VNRequest] = self.mode == .teleport ? [self.request,self.faces] : [self.request]
                    try handler.perform(requests)
                    let aspect = CGFloat(CVPixelBufferGetWidth(image)) / CGFloat(CVPixelBufferGetHeight(image))
                    let now = ProcessInfo.processInfo.systemUptime
                    if let f = self.faces.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }) {
                        self.lastFace = (f.boundingBox.applying(.init(scaleX: aspect,y: 1)),now)
                    }
                    if let last = self.lastFace, now - last.1 > 0.65 { self.lastFace = nil }
                    let hands: [Hand] = try (self.request.results ?? []).map { hand in
                        try hand.recognizedPoints(.all).compactMapValues { p in
                            p.confidence < 0.3 ? nil : CGPoint(x: p.location.x * aspect, y: p.location.y)
                        }
                    }
                    return Pose.matches(self.mode, hands: hands, face: self.lastFace?.0)
                })
            }
        }
    }
}

struct Fade {
    private(set) var hidden = false
    private var from: Double = 0
    private var start: Double = 0
    private var duration = 0.65
    private var linear = false

    mutating func toggle(at time: Double, duration: Double = 0.65, linear: Bool = false) {
        from = amount(at: time)
        hidden.toggle()
        start = time
        self.duration = duration
        self.linear = linear
    }

    func amount(at time: Double) -> Double {
        let t = min(max((time - start) / duration, 0), 1)
        let u = linear ? t : t * t * (3 - 2 * t)
        return from + ((hidden ? 1 : 0) - from) * u
    }
}
