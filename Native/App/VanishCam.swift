import SwiftUI
import AVFoundation

@main
struct VanishCam: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        Window("VanishCam", id: "camera") {
            CameraWindow()
        }
        .windowResizability(.contentSize)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

final class CameraModel: ObservableObject {
    @Published var state = CameraState()
    @Published var cameras: [AVCaptureDevice] = []
    @Published var selection = ""
    @Published var denied = false
    @Published var waiting = false
    let engine = Capture()
    private var active = true

    init() {
        engine.didChange = { [weak self] status in self?.state = status }
        refresh()
    }

    func refresh() {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .externalUnknown],
            mediaType: .video, position: .unspecified)
        cameras = discovery.devices.filter {
            let id = UUID(uuidString: $0.uniqueID)
            return id != Video.deviceID && id != Video.obsID &&
                ![Destination.native.rawValue, Destination.obs.rawValue].contains($0.localizedName)
        }
        if !cameras.contains(where: { $0.uniqueID == selection }) {
            let saved = UserDefaults.standard.string(forKey: "camera")
            selection = cameras.first(where: { $0.uniqueID == saved })?.uniqueID ?? cameras.first?.uniqueID ?? ""
        }
    }

    func start() {
        guard !waiting else { return }
        waiting = true
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self, self.active else { return }
                self.waiting = false
                self.denied = !granted
                guard granted else { return }
                self.refresh()
                guard !self.selection.isEmpty else { return }
                self.switchCamera(self.selection)
            }
        }
    }

    func switchCamera(_ id: String) {
        selection = id
        UserDefaults.standard.set(id, forKey: "camera")
        engine.queue.async { self.engine.start(id: id) }
    }

    func stop() {
        engine.queue.async { self.engine.stop() }
    }

    func close() {
        active = false
        stop()
    }

    func route(_ destination: Destination) {
        engine.queue.async { self.engine.select(destination) }
    }

    func calibrate() {
        engine.queue.async { self.engine.calibrate() }
    }

    func toggle() {
        engine.queue.async { self.engine.toggleVisibility() }
    }

    func gestures(_ enabled: Bool) {
        engine.queue.async { self.engine.setGestures(enabled) }
    }
}

private struct Preview: NSViewRepresentable {
    let display: AVSampleBufferDisplayLayer
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        display.videoGravity = .resizeAspect
        view.layer = display
        view.wantsLayer = true
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

struct CameraWindow: View {
    @StateObject private var model = CameraModel()
    #if !PREVIEW_BUILD
    @StateObject private var installer = ExtensionInstaller()
    #endif

    private var state: CameraState { model.state }
    private var destinations: [Destination] {
        #if PREVIEW_BUILD
        return [.preview, .obs]
        #else
        return Destination.allCases
        #endif
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 10) {
                Picker("摄像头", selection: Binding(get: { model.selection }, set: { id in
                    if state.running { model.switchCamera(id) } else { model.selection = id }
                })) {
                    if model.cameras.isEmpty { Text("未发现摄像头").tag("") }
                    ForEach(model.cameras, id: \.uniqueID) { device in
                        Text(device.localizedName).tag(device.uniqueID)
                    }
                }
                .disabled(model.waiting)
                Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .help("刷新摄像头").disabled(state.running || model.waiting)
                Spacer(minLength: 20)
                if state.running {
                    Button("关闭摄像头") { model.stop() }
                } else {
                    Button(model.waiting ? "等待授权…" : "打开摄像头") { model.start() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.waiting)
                }
            }
            ZStack {
                Color.black
                Preview(display: model.engine.preview)
                if !state.running {
                    VStack(spacing: 12) {
                        Image(systemName: "video.slash").font(.system(size: 32, weight: .light))
                        Text(model.denied ? "请在系统设置中允许相机访问" : "摄像头已关闭")
                        if model.denied {
                            Button("打开相机权限设置") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
                            }
                        }
                    }
                    .foregroundStyle(.white.opacity(0.82))
                }
                if let seconds = state.countdown {
                    VStack {
                        Text("\(seconds)").monospacedDigit().font(.system(size: 52, weight: .medium))
                        Text("暂时离开画面，正在采集背景")
                    }
                    .padding(20)
                    .foregroundStyle(.white)
                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .frame(width: 640, height: 360)
            .clipShape(RoundedRectangle(cornerRadius: 12))

            HStack(spacing: 12) {
                Button(state.ready ? "重新采集背景" : "采集背景 · 5 秒") { model.calibrate() }
                    .disabled(!state.running || state.countdown != nil)
                Button(state.hidden ? "现身" : "隐身") { model.toggle() }
                    .keyboardShortcut(.space, modifiers: [])
                    .buttonStyle(.borderedProminent)
                    .disabled(!state.ready)
                Spacer()
                Toggle("剪刀手触发", isOn: Binding(get: { state.gestures }, set: model.gestures))
                    .toggleStyle(.switch)
                    .disabled(!state.ready)
            }
            Divider()
            HStack {
                Picker("画面输出", selection: Binding(get: { state.destination }, set: model.route)) {
                    ForEach(destinations, id: \.self) { target in Text(target.rawValue).tag(target) }
                }
                .frame(width: 242)
                .disabled(!state.running)
                Spacer()
                #if !PREVIEW_BUILD
                Button("启用扩展") { installer.request(activate: true) }.disabled(installer.busy)
                Button("移除扩展") { model.route(.preview); installer.request(activate: false) }
                    .disabled(installer.busy)
                #else
                Text("预览版 · 720p").foregroundStyle(.secondary)
                #endif
            }
            #if !PREVIEW_BUILD
            if let note = installer.note { Text(note).frame(maxWidth: .infinity, alignment: .leading) }
            #endif
            Text(state.message ?? hint)
                .font(.callout)
                .foregroundStyle(state.message == nil ? Color.secondary : Color.orange)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(20)
        .frame(width: 680)
        .onDisappear { model.close() }
    }

    private var hint: String {
        if state.destination != .preview { return "请在会议软件的摄像头列表中选择 \(state.destination.rawValue)。" }
        if !state.running { return "点击「打开摄像头」开始本地预览。首次使用时，请允许相机访问。" }
        if !state.ready { return "保持机位固定，点击「采集背景」后离开画面，倒计时结束再回来。" }
        if state.gestures { return "比出剪刀手，保持片刻。放下手再比一次即可切换。也可按空格键。" }
        return "按空格键切换隐身和现身。试开会议时，请先退出 OBS，再从「画面输出」选择虚拟摄像头。"
    }
}
