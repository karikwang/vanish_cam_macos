import AVFoundation
import Foundation

// Retain the discovery session for the window's lifetime. Watching the device
// list does not start a capture session or request camera access.
final class CameraDiscovery {
    static var deviceTypes: [AVCaptureDevice.DeviceType] {
        if #available(macOS 14.0, *) {
            return [.builtInWideAngleCamera, .continuityCamera, .external]
        }
        return [.builtInWideAngleCamera, .externalUnknown]
    }

    private let session = AVCaptureDevice.DiscoverySession(
        deviceTypes: CameraDiscovery.deviceTypes, mediaType: .video, position: .unspecified)
    private var observation: NSKeyValueObservation?

    func observe(_ refresh: @escaping () -> Void) {
        observation = session.observe(\.devices, options: [.new]) { _,_ in
            // Read the latest snapshot on the UI thread even for a burst of changes.
            DispatchQueue.main.async { refresh() }
        }
    }

    func invalidate() {
        observation?.invalidate()
        observation = nil
    }

    static func accepts(id: String, name: String) -> Bool {
        let uuid = UUID(uuidString: id)
        return uuid != Video.deviceID && uuid != Video.obsID &&
            name != Destination.native.rawValue && name != Destination.obs.rawValue
    }

    var inputs: [AVCaptureDevice] {
        var ids = Set<String>()
        return session.devices.filter {
            $0.isConnected && Self.accepts(id: $0.uniqueID, name: $0.localizedName) &&
                ids.insert($0.uniqueID).inserted
        }
    }

    static func selectedID(_ current: String, available: [String], saved: String?) -> String {
        if available.contains(current) { return current }
        if let saved, available.contains(saved) { return saved }
        return available.first ?? ""
    }
}

// One launch per window. Only an initially empty device list can trigger
// automatic capture on arrival. Never silently switch a live or paused feed.
enum CameraStartup: Equatable {
    case initial, authorizing(String), awaitingDevice, denied, opening, idle

    var busy: Bool {
        switch self {
        case .authorizing, .opening: return true
        default: return false
        }
    }

    mutating func begin(selection: String, manual: Bool = false, permissionRestored: Bool = false) -> Bool {
        guard !busy, manual || self == .initial || (self == .denied && permissionRestored) else { return false }
        self = .authorizing(selection)
        return true
    }

    mutating func authorized(_ granted: Bool, current: String) -> Bool {
        guard case .authorizing(let requested) = self else { return false }
        guard granted else { self = .denied; return false }
        guard requested.isEmpty || requested == current else { self = .idle; return false }
        guard !current.isEmpty else { self = .awaitingDevice; return false }
        self = .opening
        return true
    }

    mutating func deviceArrived(_ id: String) -> Bool {
        guard self == .awaitingDevice, !id.isEmpty else { return false }
        self = .opening
        return true
    }
}
