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
    var outputIssue: String?
}

protocol FrameOutput: AnyObject {
    func send(_ image: CVPixelBuffer, at time: CMTime) throws -> Bool
}
extension CameraOutput: FrameOutput {}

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
    private var output: FrameOutput?
    private var nextOutputAttempt = 0.0
    private var gesturesWanted = true
    private var openOBS: () throws -> FrameOutput = { try CameraOutput(destination: .obs) }
    #if TESTING
    private let pool = FramePool(shared: false)
    #else
    private let pool = FramePool()
    #endif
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
        nextOutputAttempt = 0
        gesturesWanted = true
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
        updateDetector()
    }

    // The first frame eligible for OBS is the completed background shot.
    // Retry on the capture queue, with no delayed work surviving camera changes.
    private func connectOBSIfNeeded(at now: Double) {
        guard state.running, state.ready, captureAt == nil, output == nil, now >= nextOutputAttempt else { return }
        do {
            output = try openOBS()
            state.destination = .obs
            state.outputIssue = nil
            resetMeter()
        } catch {
            outputFailed(error, at: now)
        }
    }

    private func outputFailed(_ error: Error, at now: Double) {
        output = nil
        nextOutputAttempt = now + 5
        if state.destination != .preview { state.destination = .preview }
        if state.outputIssue != error.localizedDescription { state.outputIssue = error.localizedDescription }
    }

    func calibrate() {
        guard state.running else { return }
        guard captureAt == nil else { return }
        output = nil
        nextOutputAttempt = 0
        state.destination = .preview
        state.outputIssue = nil
        state.ready = false
        updateDetector()
        background = nil
        fade = Fade()
        state.hidden = false
        effects.clear()
        landed = nil
        teleportFrame = nil
        prepareEffect = false
        state.message = nil
        state.countdown = 5
        captureAt = CACurrentMediaTime() + 5
    }

    func setGestures(_ enabled: Bool) {
        guard state.ready else { return }
        gesturesWanted = enabled
        state.message = nil
        updateDetector()
    }

    private func updateDetector() {
        generation += 1
        resetMeter()
        trigger = Trigger(hold: state.mode == .teleport ? 1 : 0.32)
        handDetector = gesturesWanted && state.ready ? HandDetector(mode: state.mode) : nil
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

    #if TESTING
    // Drive the real calibration path without using a camera or a CMIO stream.
    func simulateStart(open: @escaping () throws -> FrameOutput) {
        openOBS = open
        state.running = true
    }
    var testState: CameraState { state }
    func simulateFrame(_ frame: CVPixelBuffer, at time: Double) {
        lastCheck = time
        if let image = process(frame, now: time) {
            sendToOBS(image, timestamp: CMTime(seconds: time, preferredTimescale: 600), now: time)
        }
    }
    #endif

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
                updateDetector()
            }
        }
        connectOBSIfNeeded(at: now)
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
        let timestamp = CMClockGetTime(CMClockGetHostTimeClock())
        do {
            let sessionID = epoch
            try enqueuePreview(image,at:timestamp) { [weak self] in
                guard let self else { return }
                self.queue.async { if self.epoch == sessionID { self.meter.preview += 1 } }
            }
        } catch {
            state.message = error.localizedDescription
        }
        sendToOBS(image, timestamp: timestamp, now: now)
        if let rates = meter.read(at: CACurrentMediaTime()) { state.rates = rates }
    }

    private func sendToOBS(_ image: CVPixelBuffer, timestamp: CMTime, now: Double) {
        do {
            if try output?.send(image, at: timestamp) == true { meter.sent += 1 }
        } catch {
            outputFailed(error, at: now)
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
