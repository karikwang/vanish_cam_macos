import AVFoundation
import Foundation

struct CameraState {
    var mode: Effect = .fade
    var rates: FrameRates?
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
    private var background: CVPixelBuffer?
    private var captureAt: Double?
    private var fade = Fade()
    private var trigger = Trigger()
    private let effects = Effects()
    private var prepareEffect = false
    private var landed: CVPixelBuffer?
    private var teleportFrame: CVPixelBuffer?
    var playSound: ((Effect) -> Void)?
    private var handDetector: HandDetector?
    private var generation = 0
    private var lastCheck = -Double.infinity
    private var lastFrame = -Double.infinity
    private var watchdog: DispatchSourceTimer?
    private let previewSlot = DispatchSemaphore(value: 1)
    private var nextFrame = 0.0
    private var meter = FrameMeter(at: 0)
    private var epoch = 0

    private func resetMeter() {
        epoch &+= 1
        meter = FrameMeter(at: CACurrentMediaTime())
        state.rates = nil
    }

    func disconnected(id: String) {
        guard let input = session?.inputs.first as? AVCaptureDeviceInput,
              input.device.uniqueID == id else { return }
        stop()
        state.message = "当前摄像头已断开，输出已停止。请确认摄像头后重新打开并采集背景。"
    }

    func start(camera: AVCaptureDevice) {
        if session != nil { stop() }
        state.message = nil
        guard camera.isConnected else {
            state.message = "摄像头已断开，请重新选择设备。"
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
            resetMeter()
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
        epoch &+= 1
        lastCheck = -Double.infinity
        DispatchQueue.main.async { self.preview.flushAndRemoveImage() }
        effects.clear()
        landed = nil
        teleportFrame = nil
        prepareEffect = false
        state = CameraState(mode: state.mode)
    }

    func changeMode(_ mode: Effect) {
        guard state.mode != mode, !state.hidden, captureAt == nil else { return }
        state.mode = mode
        fade = Fade()
        effects.clear()
        landed = nil
        teleportFrame = nil
        prepareEffect = false
        setGestures(state.gestures)
    }

    func select(_ destination: Destination) {
        guard state.running else { return }
        guard captureAt == nil || destination == .preview else { return }
        resetMeter()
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
        guard captureAt == nil else { return }
        select(.preview)
        setGestures(false)
        background = nil
        fade = Fade()
        state.hidden = false
        effects.clear()
        landed = nil
        teleportFrame = nil
        prepareEffect = false
        state.message = nil
        state.countdown = 5
        state.ready = false
        captureAt = CACurrentMediaTime() + 5
    }

    func setGestures(_ enabled: Bool) {
        generation += 1
        resetMeter()
        trigger = Trigger(hold: state.mode == .teleport ? 1 : 0.32)
        handDetector = enabled && state.ready ? HandDetector(mode: state.mode) : nil
        state.gestures = handDetector != nil
    }

    func toggleVisibility() {
        guard state.ready else { return }
        guard !prepareEffect else { return }
        prepareEffect = true
        state.hidden.toggle()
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
                    self.meter.gesture += 1
                    if self.trigger.update(seen: seen, at: now) { self.toggleVisibility() }
                case .failure(let error):
                    self.setGestures(false)
                    self.state.message = "手势识别已暂停。\(error.localizedDescription)"
                }
            }
        }
    }

    private func process(_ frame: CVPixelBuffer, now: Double) -> CVPixelBuffer? {
        if let deadline = captureAt {
            let remaining = max(0, Int(ceil(deadline - now)))
            if remaining > 0 {
                if state.countdown != remaining { state.countdown = remaining }
            } else if let snapshot = pool.next() {
                guard Effects.normalize(frame,to: snapshot) else { return nil }
                background = snapshot
                captureAt = nil
                state.countdown = nil
                fade = Fade()
                state.ready = true
                state.hidden = false
            }
        }
        detect(frame, now: now)
        let startingTeleport = prepareEffect && state.mode == .teleport
        if prepareEffect, let background {
            let snapshot: CVPixelBuffer
            // Freeze the departure image without holding an AVCapture buffer.
            let freeze = startingTeleport && state.hidden
            if !freeze, CVPixelBufferGetWidth(frame) == Video.width, CVPixelBufferGetHeight(frame) == Video.height {
                snapshot = frame
            } else if let scaled = pool.next() {
                guard Effects.normalize(frame,to: scaled) else { return nil }
                snapshot = scaled
            } else { return nil }
            teleportFrame = freeze ? snapshot : nil
            // Sample the scene at both ends without moving the landed log.
            effects.prepare(snapshot, background: background, mode: state.mode,
                            keepSmokeAnchor: state.mode == .smoke && !state.hidden)
            prepareEffect = false
            landed = nil
            playSound?(state.mode)
            fade.toggle(at: CACurrentMediaTime(), duration: state.mode.duration, linear: startingTeleport)
        }
        let amount = fade.amount(at: now)
        if let background, amount >= 1, !startingTeleport {
            teleportFrame = nil
            if state.mode == .smoke {
                if let landed { return landed }
                guard let result = pool.next() else { return nil }
                guard effects.render(background,background: background,mode: .smoke,amount: 1,to: result) else { return nil }
                landed = result
                return result
            }
            if state.hidden { effects.clear() }
            return background
        }
        if amount == 0 && !state.hidden { effects.clear() }
        if !startingTeleport, amount == 0, CVPixelBufferGetWidth(frame) == Video.width,
           CVPixelBufferGetHeight(frame) == Video.height, CVPixelBufferGetIOSurface(frame) != nil {
            return frame
        }
        guard let rendered = pool.next() else { return nil }
        if let background, amount > 0 || startingTeleport {
            var input = teleportFrame ?? frame
            if CVPixelBufferGetWidth(input) != Video.width || CVPixelBufferGetHeight(input) != Video.height {
                guard let scaled = pool.next(), Effects.normalize(frame,to: scaled) else { return nil }
                input = scaled
            }
            guard effects.render(input,background: background,mode: state.mode,amount: amount,returning: !state.hidden,to: rendered) else { return nil }
        } else if !Effects.normalize(frame,to: rendered) { return nil }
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
            let sessionID = epoch
            try enqueuePreview(image,at:timestamp) { [weak self] in
                guard let self else { return }
                self.queue.async { if self.epoch == sessionID { self.meter.preview += 1 } }
            }
            if try self.output?.send(image,at:timestamp) == true { meter.sent += 1 }
            if let rates = meter.read(at: CACurrentMediaTime()) { state.rates = rates }
        } catch {
            self.output = nil
            state.destination = .preview
            state.message = error.localizedDescription
        }
    }
    func enqueuePreview(_ image: CVPixelBuffer, at time: CMTime, completed: @escaping () -> Void = {}) throws {
        let displaySample = try Video.sample(image,at:time)
        guard previewSlot.wait(timeout: .now()) == .success else { return }
        DispatchQueue.main.async {
            defer { self.previewSlot.signal() }
            if self.preview.status == .failed { self.preview.flush() }
            guard self.preview.isReadyForMoreMediaData else { return }
            self.preview.enqueue(displaySample)
            completed()
        }
    }

}

private enum CaptureError: LocalizedError {
    case unavailable
    var errorDescription: String? { "无法打开摄像头，请检查相机权限和设备连接。" }
}
