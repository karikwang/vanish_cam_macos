import CoreMediaIO
import CoreMedia
import CoreVideo
import Foundation
import IOKit.audio

final class CameraService: NSObject, CMIOExtensionProviderSource, CMIOExtensionDeviceSource {
    private let queue = DispatchQueue(label: "wang.karik.vanish.camera", qos: .userInteractive)
    private var provider: CMIOExtensionProvider!
    private var device: CMIOExtensionDevice!
    private var sink: Endpoint!
    private var source: Endpoint!
    private var timer: DispatchSourceTimer?
    private var readers = 0
    private var writer: CMIOExtensionClient?
    private var busy = false
    private var session = 0
    private var lastDelivery = -Double.infinity
    private let pool = FramePool()
    private var blank: CVPixelBuffer?

    func run() throws {
        provider = CMIOExtensionProvider(source: self, clientQueue: queue)
        device = CMIOExtensionDevice(localizedName: "VanishCam Camera", deviceID: Video.deviceID,
                                     legacyDeviceID: nil, source: self)
        let description = try CMVideoFormatDescription(
            videoCodecType: .init(rawValue: kCVPixelFormatType_32BGRA),
            width: Video.width, height: Video.height)
        let format = CMIOExtensionStreamFormat(formatDescription: description,
                                               maxFrameDuration: Video.duration,
                                               minFrameDuration: Video.duration,
                                               validFrameDurations: nil)
        source = Endpoint(owner: self, format: format, input: false)
        sink = Endpoint(owner: self, format: format, input: true)
        try device.addStream(source.stream)
        try device.addStream(sink.stream)
        try provider.addDevice(device)
        CMIOExtensionProvider.startService(provider: provider)
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        [.providerManufacturer, .deviceModel, .deviceTransportType]
    }

    func connect(to client: CMIOExtensionClient) throws {}
    func disconnect(from client: CMIOExtensionClient) {
        if writer?.clientID == client.clientID { endWriter() }
    }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let result = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) { result.manufacturer = "VanishCam" }
        return result
    }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let result = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceModel) { result.model = "VanishCam Camera" }
        if properties.contains(.deviceTransportType) { result.transportType = kIOAudioDeviceTransportTypeVirtual }
        return result
    }

    func setDeviceProperties(_ properties: CMIOExtensionDeviceProperties) throws {}
    func setProviderProperties(_ properties: CMIOExtensionProviderProperties) throws {}

    func canWrite(_ client: CMIOExtensionClient) -> Bool {
        client.signingID == Video.appID && (writer == nil || writer?.clientID == client.clientID)
    }

    func startWriter(_ client: CMIOExtensionClient) throws {
        guard canWrite(client) else { throw CocoaError(.fileWriteNoPermission) }
        writer = client
        updateTimer()
    }

    func endWriter() {
        session += 1
        busy = false
        writer = nil
        lastDelivery = -Double.infinity
        updateTimer()
    }

    func countReader(_ delta: Int) {
        readers = max(0, readers + delta)
        updateTimer()
    }

    private func updateTimer() {
        if writer == nil && readers == 0 {
            timer?.cancel()
            timer = nil
            blank = nil
            return
        }
        guard timer == nil else { return }
        let clock = DispatchSource.makeTimerSource(queue: queue)
        clock.schedule(deadline: .now(), repeating: .nanoseconds(33_333_333), leeway: .milliseconds(1))
        clock.setEventHandler { [weak self] in self?.tick() }
        timer = clock
        clock.resume()
    }

    private func tick() {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        if readers > 0 && now.seconds - lastDelivery > 0.35 {
            // Do not keep showing a camera frame when the producer has gone away.
            if blank == nil, let frame = pool.next() {
                guard CVPixelBufferLockBaseAddress(frame, []) == kCVReturnSuccess else { return }
                if let address = CVPixelBufferGetBaseAddress(frame) {
                    memset(address, 0, CVPixelBufferGetDataSize(frame))
                }
                CVPixelBufferUnlockBaseAddress(frame, [])
                blank = frame
            }
            if let blank, let sample = try? Video.sample(blank, at: now) {
                source.stream.send(sample, discontinuity: [], hostTimeInNanoseconds: nanoseconds(now))
            }
        }
        guard let writer, !busy else { return }
        busy = true
        let current = session
        sink.stream.consumeSampleBuffer(from: writer) { [weak self] buffer, sequence, flags, _, error in
            guard let self else { return }
            self.queue.async {
                guard current == self.session else { return }
                self.busy = false
                guard error == nil, let buffer else { return }
                let delivered = CMClockGetTime(CMClockGetHostTimeClock())
                let stamp = self.nanoseconds(delivered)
                defer {
                    self.sink.stream.notifyScheduledOutputChanged(
                        CMIOExtensionScheduledOutput(sequenceNumber: sequence, hostTimeInNanoseconds: stamp))
                }
                guard self.readers > 0, let image = buffer.imageBuffer,
                      CVPixelBufferGetWidth(image) == Video.width,
                      CVPixelBufferGetHeight(image) == Video.height,
                      CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
                      let sample = try? Video.sample(image, at: delivered) else { return }
                self.source.stream.send(sample, discontinuity: flags, hostTimeInNanoseconds: stamp)
                self.lastDelivery = delivered.seconds
            }
        }
    }

    private func nanoseconds(_ time: CMTime) -> UInt64 {
        UInt64(CMTimeConvertScale(time, timescale: 1_000_000_000, method: .default).value)
    }
}

final class Endpoint: NSObject, CMIOExtensionStreamSource {
    let formats: [CMIOExtensionStreamFormat]
    private let input: Bool
    private unowned let owner: CameraService
    private var client: CMIOExtensionClient?
    private(set) var stream: CMIOExtensionStream!

    init(owner: CameraService, format: CMIOExtensionStreamFormat, input: Bool) {
        self.owner = owner
        self.input = input
        formats = [format]
        super.init()
        let id = input ? "67F71C36-1C8F-438E-88CD-72AE0D27BF8F" : "8D3845B0-568B-487D-8837-6DA110D68757"
        stream = CMIOExtensionStream(localizedName: input ? "VanishCam Input" : "VanishCam Camera",
                                     streamID: UUID(uuidString: id)!, direction: input ? .sink : .source,
                                     clockType: .hostTime, source: self)
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        var properties: Set<CMIOExtensionProperty> = [.streamActiveFormatIndex, .streamFrameDuration]
        if input { properties.formUnion([.streamSinkBufferQueueSize, .streamSinkBuffersRequiredForStartup]) }
        return properties
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let result = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { result.activeFormatIndex = 0 }
        if properties.contains(.streamFrameDuration) { result.frameDuration = Video.duration }
        if input && properties.contains(.streamSinkBufferQueueSize) { result.sinkBufferQueueSize = 2 }
        if input && properties.contains(.streamSinkBuffersRequiredForStartup) { result.sinkBuffersRequiredForStartup = 1 }
        return result
    }

    func setStreamProperties(_ properties: CMIOExtensionStreamProperties) throws {}

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        guard input else { return true }
        guard owner.canWrite(client) else { return false }
        self.client = client
        return true
    }

    func startStream() throws {
        if input {
            guard let client else { throw CocoaError(.fileWriteNoPermission) }
            try owner.startWriter(client)
        } else {
            owner.countReader(1)
        }
    }

    func stopStream() throws {
        if input {
            client = nil
            owner.endWriter()
        } else {
            owner.countReader(-1)
        }
    }
}

let service = CameraService()
try service.run()
CFRunLoopRun()
