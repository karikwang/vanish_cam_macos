import CoreVideo
import CoreMediaIO
import CoreMedia
import Foundation

enum Destination: String, CaseIterable {
    case preview = "仅本机预览"
    case native = "VanishCam Camera"
    case obs = "OBS Virtual Camera"

    var deviceID: UUID? {
        switch self {
        case .preview: return nil
        case .native: return Video.deviceID
        case .obs: return Video.obsID
        }
    }
}

// Accessed only from the video queue. The system consumes ownership of enqueued samples.
final class CameraOutput {
    private let device: CMIODeviceID
    private let stream: CMIOStreamID
    private let queue: CMSimpleQueue
    private let transferPool = FramePool()
    private var blockedSince: TimeInterval?

    init(destination: Destination) throws {
        guard let id = destination.deviceID,
              let device = Self.objects(CMIOObjectID(kCMIOObjectSystemObject), UInt32(kCMIOHardwarePropertyDevices))
                .first(where: { Self.uid($0) == id }),
              let stream = Self.objects(device, UInt32(kCMIODevicePropertyStreams)).first(where: Self.isSink)
        else {
            throw OutputError.missing(destination)
        }

        var result: Unmanaged<CMSimpleQueue>?
        let status = CMIOStreamCopyBufferQueue(stream, { _, _, _ in }, nil, &result)
        guard status == noErr, let queue = result?.takeRetainedValue() else {
            throw OutputError.failed(status)
        }
        self.device = device
        self.stream = stream
        self.queue = queue
        let started = CMIODeviceStartStream(device, stream)
        guard started == noErr else { throw OutputError.failed(started) }
    }

    deinit {
        CMIODeviceStopStream(device, stream)
    }

    @discardableResult
    func send(_ image: CVPixelBuffer, at time: CMTime) throws -> Bool {
        guard CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue),
              let sample = try Video.outputSample(image, at: time, pool: transferPool) else {
            let now = ProcessInfo.processInfo.systemUptime
            if let since = blockedSince {
                if now - since > 3 { throw OutputError.stalled }
            } else {
                blockedSince = now
            }
            return false
        }
        let retained = Unmanaged.passRetained(sample)
        let status = CMSimpleQueueEnqueue(queue, element: retained.toOpaque())
        if status != noErr {
            retained.release()
            throw OutputError.failed(status)
        }
        blockedSince = nil
        return true
    }

    private static func address(_ property: CMIOObjectPropertySelector) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: property, mScope: UInt32(kCMIOObjectPropertyScopeGlobal),
                                  mElement: UInt32(kCMIOObjectPropertyElementMain))
    }

    private static func objects(_ object: CMIOObjectID, _ property: CMIOObjectPropertySelector) -> [CMIOObjectID] {
        var key = address(property)
        var bytes: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(object, &key, 0, nil, &bytes) == noErr, bytes > 0 else { return [] }
        let stride = MemoryLayout<CMIOObjectID>.stride
        guard Int(bytes) % stride == 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(bytes) / stride)
        var used: UInt32 = 0
        let status = ids.withUnsafeMutableBytes {
            CMIOObjectGetPropertyData(object, &key, 0, nil, bytes, &used, $0.baseAddress!)
        }
        return status == noErr ? Array(ids.prefix(Int(used) / stride)) : []
    }

    private static func uid(_ device: CMIODeviceID) -> UUID? {
        var key = address(UInt32(kCMIODevicePropertyDeviceUID))
        var value: Unmanaged<CFString>?
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout.size(ofValue: value))
        guard CMIOObjectGetPropertyData(device, &key, 0, nil, size, &used, &value) == noErr,
              let string = value?.takeRetainedValue() else { return nil }
        return UUID(uuidString: string as String)
    }

    private static func isSink(_ stream: CMIOStreamID) -> Bool {
        var key = address(UInt32(kCMIOStreamPropertyDirection))
        var direction: UInt32 = 1
        var used: UInt32 = 0
        return CMIOObjectGetPropertyData(stream, &key, 0, nil, 4, &used, &direction) == noErr && direction == 0
    }
}

enum OutputError: LocalizedError {
    case missing(Destination)
    case failed(OSStatus)
    case stalled

    var errorDescription: String? {
        switch self {
        case .missing(.obs):
            return "未找到 OBS 扩展。请在 OBS 里启动一次虚拟摄像机，按系统提示允许，然后停止并退出 OBS，再重试。"
        case .missing:
            return "未找到 VanishCam Camera，请先启用摄像头扩展。"
        case .failed(let code):
            return "无法启动虚拟摄像头（\(code)）。请退出正在推送画面的程序后重试。"
        case .stalled:
            return "虚拟摄像头未接收画面，已暂停输出。请重新选择输出设备。"
        }
    }
}
