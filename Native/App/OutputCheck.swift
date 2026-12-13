import AVFoundation
import Foundation
import CoreMedia
import CoreVideo

// A repeating, self-identifying test card. The two middle rows are complements.
// The receiver checks all bits, so a frozen frame or an OBS splash cannot pass.
enum TestCard {
    static func paint(_ frame: CVPixelBuffer, id: Int) -> Bool {
        guard CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(frame, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(frame, []) }
        guard let base = CVPixelBufferGetBaseAddress(frame) else { return false }
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
        let row = CVPixelBufferGetBytesPerRow(frame)
        let colors: [UInt32] = [0xffdedede,0xffedca53,0xff4dd2ce,0xff68be6a,0xffbf67aa,0xffed685c,0xff465cc1,0xff212b39]
        let word = 0xAC00 | (id & 255)
        for y in 0..<h {
            let line = base.advanced(by:y*row).assumingMemoryBound(to: UInt32.self)
            let section = y*8/h
            if section == 3 || section == 4 {
                for i in 0..<16 {
                    let white = ((word >> (15-i)) & 1 == 1) == (section == 3)
                    memset(line.advanced(by:i*w/16), white ? 255 : 0, ((i+1)*w/16-i*w/16)*4)
                    if !white { for x in i*w/16..<(i+1)*w/16 { line[x] = 0xff080808 } }
                }
            } else if section == 7 {
                let x = (id % 90)*w/90
                for i in 0..<w { line[i] = i <= x ? 0xff4dd2ce : 0xff132233 }
            } else {
                for i in 0..<8 {
                    let start = i*w/8
                    line.advanced(by: start).update(repeating: colors[i],count: (i+1)*w/8-start)
                }
            }
        }
        return true
    }

    static func read(_ frame: CVPixelBuffer) -> Int? {
        guard CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(frame) else { return nil }
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
        let row = CVPixelBufferGetBytesPerRow(frame)
        var word = 0
        for i in 0..<16 {
            let x = ((2*i+1)*w/32)*4+1
            let top = Int(base.load(fromByteOffset: (7*h/16)*row+x, as: UInt8.self))
            let bottom = Int(base.load(fromByteOffset: (9*h/16)*row+x, as: UInt8.self))
            guard abs(top-bottom) > 130 else { return nil }
            word = (word << 1) | (top > bottom ? 1 : 0)
        }
        return word >> 8 == 0xAC ? word & 255 : nil
    }
}

final class OutputCheck: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    var showPreview: ((CVPixelBuffer, CMTime) throws -> Void)?
    private let worker = DispatchQueue(label: "wang.karik.vanish.outputcheck", qos: .userInitiated)
    private let pool = FramePool()
    private var source: AVCaptureVideoDataOutput?
    private var reader: AVCaptureSession?
    private var writer: CameraOutput?
    private var timer: DispatchSourceTimer?
    private var sent = Set<Int>()
    private var seen = Set<Int>()
    private var dimensions = ""
    private var physicalFrames = 0
    private var sequence = 0
    private var startTime: TimeInterval = 0
    private var cardOnly = false
    private var completion: ((String) -> Void)?

    func run(cardOnly: Bool, done: @escaping (String) -> Void) {
        worker.async {
            guard self.completion == nil else { return }
            self.completion = done
            self.cardOnly = cardOnly
            self.sent = []; self.seen = []; self.physicalFrames = 0; self.sequence = 0
            self.dimensions = ""
            do { try self.begin() } catch { self.finish(error.localizedDescription) }
        }
    }
    func stop() { worker.async { self.finish("检测已停止，已关闭测试图输出。") } }

    private func begin() throws {
        let list = AVCaptureDevice.DiscoverySession(deviceTypes: [.externalUnknown],mediaType: .video,position: .unspecified)
        guard let device = list.devices.first(where: { UUID(uuidString: $0.uniqueID) == Video.obsID }) else {
            finish("系统未发现 OBS Virtual Camera。请先在 OBS 中启用虚拟摄像机并允许扩展，再停止并退出 OBS。")
            return
        }
        guard !device.isInUseByAnotherApplication else {
            finish("OBS Virtual Camera 正被其他应用占用。请先退出使用它的应用，再检测。")
            return
        }
        writer = try CameraOutput(destination: .obs)
        if !cardOnly {
            let session = AVCaptureSession()
            let input = try AVCaptureDeviceInput(device: device)
            let video = AVCaptureVideoDataOutput()
            video.alwaysDiscardsLateVideoFrames = true
            video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            guard session.canAddInput(input) else { finish("已找到虚拟相机，但无法读取。请检查相机权限。"); return }
            session.addInput(input)
            guard session.canAddOutput(video) else { finish("无法创建虚拟相机接收端。"); return }
            session.addOutput(video)
            video.setSampleBufferDelegate(self,queue: worker)
            reader = session
            source = video
            session.startRunning()
            guard session.isRunning else { finish("虚拟相机接收端未启动。请退出 OBS 再试。"); return }
        }
        startTime = ProcessInfo.processInfo.systemUptime
        let clock = DispatchSource.makeTimerSource(queue: worker)
        clock.schedule(deadline: .now(),repeating: .nanoseconds(33_333_333),leeway: .milliseconds(1))
        clock.setEventHandler { [weak self] in self?.tick() }
        timer = clock
        clock.resume()
    }

    private func tick() {
        guard let writer else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - startTime
        if elapsed >= (cardOnly ? 90 : 5) {
            if cardOnly { finish("90 秒测试结束，已关闭测试图输出。"); return }
            let stats = "已送入 \(sent.count) 帧，校验通过 \(seen.count) 帧。\(dimensions)"
            if seen.count >= 30 && seen.count*2 >= sent.count {
                finish("OBS 虚拟相机收发正常。"+stats)
            } else {
                finish("检测未通过。"+stats+" 收到共 \(physicalFrames) 帧，请检查扩展是否被占用。")
            }
            return
        }
        guard let frame = pool.next(), TestCard.paint(frame,id:sequence) else { return }
        do {
            let time = CMClockGetTime(CMClockGetHostTimeClock())
            try showPreview?(frame,time)
            if try writer.send(frame,at:time) { sent.insert(sequence & 255) }
            sequence += 1
        } catch { finish(error.localizedDescription) }
    }

    func captureOutput(_ output: AVCaptureOutput,didOutput sampleBuffer: CMSampleBuffer,from connection: AVCaptureConnection) {
        guard source === output, let frame = sampleBuffer.imageBuffer else { return }
        physicalFrames += 1
        guard let number = TestCard.read(frame), sent.contains(number) else { return }
        dimensions = "\(CVPixelBufferGetWidth(frame)) × \(CVPixelBufferGetHeight(frame))"
        seen.insert(number)
    }
    private func finish(_ text: String) {
        timer?.cancel()
        timer = nil
        source?.setSampleBufferDelegate(nil,queue: nil)
        source = nil
        reader?.stopRunning()
        reader = nil
        writer = nil
        guard let done = completion else { return }
        completion = nil
        DispatchQueue.main.async { done(text) }
    }
}
