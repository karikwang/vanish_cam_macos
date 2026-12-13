import AVFoundation
import CoreImage
import Foundation

struct CameraState {
    var running = false
    var destination: Destination = .preview
    var countdown: Int?
    var ready = false
    var hidden = false
    var gestures = false
    var message: String?
}

final class Capture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let queue = DispatchQueue(label: "wang.karik.vanish.video", qos: .userInitiated)
    let preview = AVSampleBufferDisplayLayer()
    var didChange: ((CameraState) -> Void)?
    private var state = CameraState() {
        didSet {
            let snapshot = state
            DispatchQueue.main.async { self.didChange?(snapshot) }
        }
    }
    private var session: AVCaptureSession?
    private var source: AVCaptureVideoDataOutput?
    private var output: CameraOutput?
    private let pool = FramePool()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var background: CVPixelBuffer?
    private var captureAt: Double?
    private var fade = Fade()
    private var trigger = Trigger()
    private var handDetector: HandDetector?
    private var generation = 0
    private var lastCheck = -Double.infinity
    private var lastFrame = -Double.infinity
    private var watchdog: DispatchSourceTimer?
    private let previewSlot = DispatchSemaphore(value: 1)
    private var nextFrame = 0.0

    func start(id: String) {
        stop()
        guard let camera = AVCaptureDevice(uniqueID: id) else {
            state.message = "摄像头已断开，请刷新设备列表。"
            return
        }
        do {
            let capture = AVCaptureSession()
            let input = try AVCaptureDeviceInput(device: camera)
            let video = AVCaptureVideoDataOutput()
            video.alwaysDiscardsLateVideoFrames = true
            video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            guard capture.canAddInput(input) else { throw CaptureError.unavailable }
            capture.addInput(input)
            if capture.canSetSessionPreset(.hd1280x720) { capture.sessionPreset = .hd1280x720 }
            guard capture.canAddOutput(video) else { throw CaptureError.unavailable }
            capture.addOutput(video)
            video.setSampleBufferDelegate(self, queue: queue)
            session = capture
            source = video
            capture.startRunning()
            guard capture.isRunning else { throw CaptureError.unavailable }
            state.running = true
            lastFrame = CACurrentMediaTime()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 6, repeating: 2)
            timer.setEventHandler { [weak self] in
                guard let self, CACurrentMediaTime() - self.lastFrame > 5 else { return }
                self.stop()
                self.state.message = "摄像头没有返回画面。请检查连接或选择其他摄像头后重试。"
            }
            watchdog = timer
            timer.resume()
        } catch {
            stop()
            state.message = error.localizedDescription
        }
    }

    func stop() {
        watchdog?.cancel()
        watchdog = nil
        source?.setSampleBufferDelegate(nil, queue: nil)
        source = nil
        output = nil
        session?.stopRunning()
        session = nil
        captureAt = nil
        background = nil
        handDetector = nil
        generation += 1
        fade = Fade()
        nextFrame = 0
        lastCheck = -Double.infinity
        DispatchQueue.main.async { self.preview.flushAndRemoveImage() }
        state = CameraState()
    }

    func select(_ destination: Destination) {
        guard state.running else { return }
        output = nil
        state.destination = .preview
        state.message = nil
        guard destination != .preview else { return }
        do {
            output = try CameraOutput(destination: destination)
            state.destination = destination
        } catch { state.message = error.localizedDescription }
    }

    func calibrate() {
        guard state.running else { return }
        setGestures(false)
        state.message = nil
        state.countdown = 5
        state.ready = false
        captureAt = CACurrentMediaTime() + 5
    }

    func setGestures(_ enabled: Bool) {
        generation += 1
        trigger = Trigger()
        handDetector = enabled && state.ready ? HandDetector() : nil
        state.gestures = handDetector != nil
    }

    func toggleVisibility() {
        guard state.ready else { return }
        fade.toggle(at: CACurrentMediaTime())
        state.hidden = fade.hidden
    }

    private func detect(_ frame: CVPixelBuffer, now: Double) {
        guard let detector = handDetector, now - lastCheck >= 0.09 else { return }
        lastCheck = now
        let current = generation
        detector.check(frame) { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard current == self.generation else { return }
                switch result {
                case .success(let seen):
                    if self.trigger.update(seen: seen, at: now) { self.toggleVisibility() }
                case .failure(let error):
                    self.setGestures(false)
                    self.state.message = "手势识别已暂停。\(error.localizedDescription)"
                }
            }
        }
    }

    private func normalized(_ frame: CVPixelBuffer) -> CIImage {
        let input = CIImage(cvPixelBuffer: frame)
        let target = Video.bounds
        let scale = max(target.width / input.extent.width, target.height / input.extent.height)
        let scaled = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let x = target.midX - scaled.extent.midX
        let y = target.midY - scaled.extent.midY
        return scaled.transformed(by: CGAffineTransform(translationX: x, y: y)).cropped(to: target)
    }

    private func process(_ frame: CVPixelBuffer, now: Double) -> CVPixelBuffer? {
        if let deadline = captureAt {
            let remaining = max(0, Int(ceil(deadline - now)))
            if remaining > 0 {
                if state.countdown != remaining { state.countdown = remaining }
            } else if let snapshot = pool.next() {
                context.render(normalized(frame), to: snapshot)
                background = snapshot
                captureAt = nil
                state.countdown = nil
                fade = Fade()
                state.ready = true
                state.hidden = false
            }
        }
        detect(frame, now: now)
        let amount = fade.amount(at: now)
        if let background, amount >= 1 { return background }
        if amount == 0, CVPixelBufferGetWidth(frame) == Video.width,
           CVPixelBufferGetHeight(frame) == Video.height, CVPixelBufferGetIOSurface(frame) != nil {
            return frame
        }
        guard let rendered = pool.next() else { return nil }
        var image = normalized(frame)
        if let background, amount > 0 {
            image = image.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: CIImage(cvPixelBuffer: background),
                kCIInputTimeKey: amount
            ])
        }
        context.render(image, to: rendered)
        return rendered
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard output === source, let frame = sampleBuffer.imageBuffer else { return }
        let now = CACurrentMediaTime()
        guard now >= nextFrame - 0.003 else { return }
        nextFrame = max(nextFrame, now - 0.01) + Video.duration.seconds
        guard let image = process(frame, now: now) else { return }
        lastFrame = now
        do {
            let timestamp = CMClockGetTime(CMClockGetHostTimeClock())
            let sample = try Video.sample(image, at: timestamp)
            if previewSlot.wait(timeout: .now()) == .success {
                DispatchQueue.main.async {
                    defer { self.previewSlot.signal() }
                    if self.preview.status == .failed { self.preview.flush() }
                    if self.preview.isReadyForMoreMediaData { self.preview.enqueue(sample) }
                }
            }
            try self.output?.send(sample)
        } catch {
            self.output = nil
            state.destination = .preview
            state.message = error.localizedDescription
        }
    }
}

private enum CaptureError: LocalizedError {
    case unavailable
    var errorDescription: String? { "无法打开摄像头，请检查相机权限和设备连接。" }
}
