#if !PREVIEW_BUILD
import Foundation
import Combine
import SystemExtensions

final class ExtensionInstaller: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
    @Published var note: String?
    @Published var busy = false
    private var installing = false

    func request(activate: Bool) {
        guard !busy else { return }
        let id = Video.extensionID
        installing = activate
        busy = true
        let request = activate ?
            OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: id, queue: .main) :
            OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: id, queue: .main)
        request.delegate = self
        note = "正在等待 macOS 确认…"
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        note = "请在系统设置里允许 VanishCam 的摄像头扩展。"
    }

    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        busy = false
        if result == .willCompleteAfterReboot { note = "重启 Mac 后生效。" }
        else { note = installing ? "已启用扩展，请选择 VanishCam Camera 输出。" : "已移除扩展。" }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        busy = false
        note = "请确认 App 已放入「应用程序」并已正确签名。\(error.localizedDescription)"
    }
}
#endif
