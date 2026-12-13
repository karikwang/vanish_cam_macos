import SwiftUI
import AVFoundation

@main
struct VanishCam: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        Window("VanishCam · 2.5", id: "camera") {
            CameraWindow()
        }
        .defaultSize(width: 680,height: 650)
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
    private let discovery = CameraDiscovery()
    private var active = true
    private let shortcuts = Shortcuts()
    private let check = OutputCheck()
    @Published var checking = false
    @Published var checkResult: String?

    func checkOutput(cardOnly: Bool) {
        guard !checking, !waiting, !state.running else { return }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.obsproject.obs-studio").isEmpty else {
            checkResult = "请先退出 OBS 主程序，再测试扩展能否独立工作。"
            return
        }
        checking = true
        waiting = true
        checkResult = "等待相机权限。测试只使用 OBS 虚拟相机。"
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self, self.active, self.checking else { return }
                self.waiting = false
                self.denied = !granted
                guard granted else {
                    self.checking = false
                    self.checkResult = "未获得读取虚拟摄像头所需的相机权限。"
                    return
                }
                self.checkResult = cardOnly ? "正在输出动态彩条。在会议软件的会前预览中选择 OBS Virtual Camera。90 秒后自动停止。" :
                    "正在发送并校验 5 秒测试图。没有打开实体摄像头。"
                self.check.run(cardOnly: cardOnly) { [weak self] text in
                    self?.engine.preview.flushAndRemoveImage()
                    self?.checking = false
                    self?.checkResult = text
                }
            }
        }
    }
    func stopCheck() { check.stop() }
    @Published var globalKeys = false
    @Published var keyError = false
    private var sounds: [Effect: AVAudioPlayer] = [:]
    private var toast: NSPanel?
    private var toastDismiss: DispatchWorkItem?

    private func notify(_ label: String) {
        guard !NSApp.isActive, let screen = NSScreen.main else { return }
        toastDismiss?.cancel()
        toast?.orderOut(nil)
        let text = NSTextField(labelWithString: label)
        text.font = .systemFont(ofSize: 15,weight: .medium)
        text.textColor = .white
        text.sizeToFit()
        let w = text.frame.width + 44
        let panel = NSPanel(contentRect: NSRect(x: screen.visibleFrame.midX-w/2,y: screen.visibleFrame.maxY-76,width: w,height: 46),
                            styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        let view = NSView(frame: NSRect(x: 0,y: 0,width: w,height: 46))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
        view.layer?.cornerRadius = 14
        text.setFrameOrigin(NSPoint(x: 22,y: (46-text.frame.height)/2))
        view.addSubview(text)
        panel.contentView = view
        panel.orderFrontRegardless()
        toast = panel
        let dismiss = DispatchWorkItem { [weak self] in self?.toast?.orderOut(nil); self?.toast = nil }
        toastDismiss = dismiss
        DispatchQueue.main.asyncAfter(deadline: .now()+2.5,execute: dismiss)
    }

    func setGlobals(_ on: Bool) {
        keyError = false
        if on {
            globalKeys = shortcuts.enable()
            keyError = !globalKeys
        } else { shortcuts.disable(); globalKeys = false }
    }

    func cycle() {
        guard !waiting, cameras.count > 1, let i = cameras.firstIndex(where: { $0.uniqueID == selection }) else { return }
        let id = cameras[(i+1) % cameras.count].uniqueID
        if state.running {
            notify("已切换摄像头，请重新采集背景并选择输出")
            switchCamera(id)
        } else { selection = id }
    }

    func mode(_ mode: Effect) {
        engine.queue.async { self.engine.changeMode(mode) }
    }

    init() {
        check.showPreview = { [weak engine] frame,time in try engine?.enqueuePreview(frame,at:time) }
        engine.didChange = { [weak self] status in
            guard let self else { return }
            if status.gestures != self.state.gestures {
                self.notify(status.gestures ? "手势已开启 · " + status.mode.gesture : "手势已关闭")
            } else if status.hidden != self.state.hidden && status.ready {
                self.notify(status.hidden ? "正在隐身" : "正在现身")
            }
            self.state = status
        }
        shortcuts.action = { [weak self] key in
            guard let self, self.state.running else { return }
            if key == 1, self.state.ready { self.gestures(!self.state.gestures) }
            if key == 2 { self.cycle() }
        }
        for (mode, name) in [(Effect.teleport, "teleport"), (.smoke, "vanish")] {
            if let url = Bundle.main.url(forResource: name, withExtension: "MP3"),
               let player = try? AVAudioPlayer(contentsOf: url) {
                player.prepareToPlay()
                sounds[mode] = player
            }
        }
        engine.playSound = { [weak self] mode in
            guard mode == .smoke || mode == .teleport else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                let player = self.sounds[mode]
                player?.currentTime = 0
                if player?.play() != true {
                    self.state.message = "无法播放音效，请检查音频输出和应用资源。"
                }
            }
        }
        discovery.observe { [weak self] in self?.refresh() }
        refresh()
    }

    func refresh() {
        guard active else { return }
        let devices = discovery.inputs
        let ids = devices.map(\.uniqueID)
        let previous = selection
        let next = CameraDiscovery.selectedID(previous, available: ids,
                                             saved: UserDefaults.standard.string(forKey: "camera"))
        cameras = devices
        guard next != previous else { return }
        selection = next
        // Only a user action may start a different camera. Check the running
        // ID on the capture queue so pending starts and switches are covered.
        if !previous.isEmpty {
            engine.queue.async { [engine] in engine.disconnected(id: previous) }
        }
    }

    func start() {
        guard !waiting, !checking else { return }
        let requestedID = selection
        checkResult = nil
        waiting = true
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self, self.active else { return }
                self.waiting = false
                self.denied = !granted
                guard granted else { return }
                self.refresh()
                guard !self.selection.isEmpty,
                      requestedID.isEmpty || self.selection == requestedID else { return }
                self.switchCamera(self.selection)
            }
        }
    }

    func switchCamera(_ id: String) {
        guard let device = cameras.first(where: { $0.uniqueID == id }) else { return }
        selection = id
        UserDefaults.standard.set(id, forKey: "camera")
        engine.queue.async { self.engine.start(camera: device) }
    }

    func stop() {
        engine.queue.async { self.engine.stop() }
    }

    func close() {
        setGlobals(false)
        active = false
        discovery.invalidate()
        check.stop()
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
                        Text(device.isContinuityCamera ? device.localizedName + "（连续互通）" : device.localizedName).tag(device.uniqueID)
                    }
                }
                .disabled(model.waiting || model.checking)
                Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .help("摄像头列表会自动更新，也可以手动刷新。").disabled(model.waiting || model.checking)
                Spacer(minLength: 20)
                if model.checking {
                    Button(model.waiting ? "等待授权…" : "停止检测") { model.stopCheck() }.disabled(model.waiting)
                } else if state.running {
                    Button("关闭摄像头") { model.stop() }
                } else {
                    Button("检测输出") { model.checkOutput(cardOnly: false) }
                        .disabled(model.waiting).help("向空闲的 OBS 虚拟相机发送测试图并校验 5 秒，不打开实体相机。")
                    Button(model.waiting ? "等待授权…" : "打开摄像头") { model.start() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.waiting)
                }
            }
            ZStack {
                Color.black
                Preview(display: model.engine.preview)
                if !state.running && (!model.checking || model.waiting) {
                    VStack(spacing: 12) {
                        if model.checking { ProgressView().controlSize(.large) }
                        else { Image(systemName: "video.slash").font(.system(size: 32, weight: .light)) }
                        Text(model.checking ? "虚拟相机检测中" : (model.denied ? "请在系统设置中允许相机访问" : "摄像头已关闭"))
                        if !model.checking && !model.denied {
                            Button("向虚拟相机输出 90 秒测试图") { model.checkOutput(cardOnly: true) }
                                .disabled(model.waiting).buttonStyle(.bordered)
                                .help("先关闭正在使用虚拟相机的应用。开启后可在会前预览中核对动态彩条。")
                        }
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
            .aspectRatio(16.0/9.0,contentMode: .fit)
            .frame(minWidth: 512,minHeight: 288)
            .clipShape(RoundedRectangle(cornerRadius: 12))

            Picker("特效",selection: Binding(get: { state.mode },set: model.mode)) {
                ForEach(Effect.allCases,id: \.self) { mode in Text(mode.rawValue).tag(mode) }
            }
            .pickerStyle(.segmented)
            .disabled(model.checking || state.hidden || state.countdown != nil)
            HStack(spacing: 12) {
                Button(state.ready ? "重新采集背景" : "采集背景 · 5 秒") { model.calibrate() }
                    .disabled(!state.running || state.countdown != nil)
                Button(state.hidden ? "现身" : "隐身") { model.toggle() }
                    .keyboardShortcut(.space, modifiers: [])
                    .buttonStyle(.borderedProminent)
                    .disabled(!state.ready)
                Spacer()
                Toggle("手势识别", isOn: Binding(get: { state.gestures }, set: model.gestures))
                    .toggleStyle(.switch)
                    .disabled(!state.ready)
            }
            Divider()
            HStack {
                Picker("画面输出", selection: Binding(get: { state.destination }, set: model.route)) {
                    ForEach(destinations, id: \.self) { target in Text(target.rawValue).tag(target) }
                }
                .frame(width: 242)
                .disabled(!state.running || state.countdown != nil)
                Spacer()
                #if !PREVIEW_BUILD
                Button("启用扩展") { installer.request(activate: true) }.disabled(installer.busy)
                Button("移除扩展") { model.route(.preview); installer.request(activate: false) }
                    .disabled(installer.busy)
                #else
                Toggle("全局快捷键",isOn: Binding(get: { model.globalKeys }, set: model.setGlobals))
                    .disabled(!state.running)
                    .help("⌘⇧T 开关手势，⌘⇧C 切换相机。开启后会占用其他 App 的同名快捷键。")
                Text("720p").foregroundStyle(.secondary)
                #endif
            }
            #if !PREVIEW_BUILD
            if let note = installer.note { Text(note).frame(maxWidth: .infinity, alignment: .leading) }
            #endif
            #if !PREVIEW_BUILD
            Toggle("全局快捷键 · ⌘⇧T 切换手势，⌘⇧C 切换摄像头",isOn: Binding(get: { model.globalKeys },set: model.setGlobals))
            #endif
            if state.running {
                HStack(spacing: 18) {
                    Text("预览 " + number(state.rates?.preview) + " FPS")
                    if state.gestures { Text("手势 " + number(state.rates?.gesture) + " 次/秒") }
                    if state.destination != .preview { Text("输出 " + number(state.rates?.sent) + " FPS") }
                    Spacer()
                }.font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                 .help("每 2 秒更新。预览统计送入显示层的帧，输出统计虚拟相机队列接收的帧，手势统计已完成的识别次数。")
            }
            Text(model.checkResult ?? state.message ?? hint)
                .font(.callout)
                .foregroundStyle(state.message == nil ? Color.secondary : Color.orange)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(20)
        .frame(minWidth: 610,idealWidth: 680,maxWidth: .infinity,minHeight: 580,maxHeight: .infinity)
        .onDisappear { model.close() }
        .onChange(of: state.running) { running in
            if !running { DispatchQueue.main.asyncAfter(deadline: .now()+1.5) {
                if !model.state.running { model.setGlobals(false) }
            } }
        }
        .background {
            Group {
                Button("手势") { model.gestures(!state.gestures) }.keyboardShortcut("t",modifiers: []).disabled(!state.ready)
                Button("换相机") { model.cycle() }.keyboardShortcut("c",modifiers: [])
                Button("采集") { model.calibrate() }.keyboardShortcut("w",modifiers: []).disabled(!state.running)
                Button("消失") { if !state.hidden { model.toggle() } }.keyboardShortcut("v",modifiers: [])
                Button("回来") { if state.hidden { model.toggle() } }.keyboardShortcut("r",modifiers: [])
                Button("退出") { NSApp.terminate(nil) }.keyboardShortcut("q",modifiers: [])
                Button("全屏") { NSApp.keyWindow?.toggleFullScreen(nil) }.keyboardShortcut("f",modifiers: [])
            }.frame(width: 0,height: 0).opacity(0).accessibilityHidden(true)
        }
    }

    private func number(_ measurement: Double?) -> String {
        measurement.map { String(format: "%.1f", $0) } ?? "…"
    }

    private var hint: String {
        if model.keyError { return "全局快捷键被占用，可用窗口内的 T 和 C。" }
        if model.denied { return "允许相机访问后，再点击「打开摄像头」。" }
        if !state.running {
            if model.cameras.isEmpty { return "正在等待摄像头。连接设备后列表会自动更新。也可以点击「打开摄像头」请求权限。" }
            return "点击「打开摄像头」开始本地预览。首次使用时，请允许相机访问。"
        }
        if !state.ready { return "固定机位，点击「采集背景」后离开画面，倒计时结束再回来。重新采集会切回本机预览。" }
        let target = state.destination == .preview ? "" : "会议中选择 " + state.destination.rawValue + "。"
        let keys = model.globalKeys ? "⌘⇧T 切换手势，⌘⇧C 换相机。" : "空格切换隐身和现身。"
        return target + (state.gestures ? state.mode.gesture + "，放下手再做一次即可切换。" : "开启手势后可用" + state.mode.gesture + "触发。") + keys
    }
}
