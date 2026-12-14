import SwiftUI
import AVFoundation
import CoreAudio

@main
struct VanishCam: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        Window("VanishCam · 2.9", id: "camera") {
            CameraWindow()
        }
        .defaultSize(width: 680,height: 586)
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
    @Published private(set) var startup = CameraStartup.initial
    @Published private var checkWaiting = false
    var waiting: Bool { startup.busy || checkWaiting }
    let engine = Capture()
    private let discovery = CameraDiscovery()
    private var active = true
    private let shortcuts = Shortcuts()
    private let check = OutputCheck()
    @Published var checking = false
    @Published var checkResult: String?


    @Published var microphones = [SoundDevice]()
    @Published var micID = ""
    @Published var hasCable = false
    @Published private(set) var mixWanted = true
    var mixAvailable: Bool { hasCable && !micID.isEmpty }
    var sendingEffects: Bool { mixWanted && effectGain > 0 }

    func setMix(_ enabled: Bool) {
        guard !audioTest else { return }
        mixWanted = enabled
        mix?.setEffectsEnabled(enabled)
        if !audioBusy && !state.running { audioNote = nil }
    }

    private func startVoice() {
        if mixAvailable { startAudio(test: false) }
        else { audioNote = "未发送人声，请检查麦克风和 BlackHole 2ch，然后在「更多」中刷新设备。" }
    }

    @Published var audioBusy = false
    @Published var audioTest = false
    @Published var audioLive = false
    @Published var audioNote: String?
    @Published var effectGain: Float = 0.8 {
        didSet { if audioLive { mix?.volume(effectGain) } }
    }
    private var mix: MeetingAudio?

    func refreshAudio() {
        guard !audioBusy else { return }
        let devices = SoundDevice.list()
        hasCable = devices.contains(where: { $0.isCable })
        microphones = devices.filter { $0.isMic }
        if !microphones.contains(where: { $0.id == micID }) {
            micID = microphones.first(where:{ $0.transport == kAudioDeviceTransportTypeBuiltIn })?.id
                ?? microphones.first?.id ?? ""
        }
        audioNote = nil
    }

    func selectMicrophone(_ id: String) {
        guard active, !audioTest, id != micID, microphones.contains(where: { $0.id == id }) else { return }
        if audioBusy { stopAudio() }
        micID = id
        if state.running { startVoice() }
    }

    func startAudio(test: Bool) {
        guard active, !audioBusy, mixAvailable,
              test ? (!state.running && !waiting && !checking) : state.running else { return }
        if test && startup == .awaitingDevice { startup = .idle }
        checkResult = nil
        let channel = MeetingAudio()
        let source = micID
        channel.setEffectsEnabled(mixWanted)
        mix = channel
        audioTest = test
        audioBusy = true
        audioNote = "正在请求麦克风权限…"
        AVCaptureDevice.requestAccess(for:.audio) { [weak self, weak channel] allowed in
            DispatchQueue.main.async {
                guard let self, let channel, self.mix === channel, self.active else { return }
                guard allowed else {
                    self.stopAudio("请在「系统设置 → 隐私与安全性 → 麦克风」中允许 VanishCam 访问。")
                    return
                }
                self.audioNote = "正在连接 BlackHole 2ch…"
                channel.start(micID:source, test:test, gain:self.effectGain, ready:{ [weak self, weak channel] in
                    guard let self, let channel, self.mix === channel else { return }
                    self.audioLive = !test
                    self.audioNote = test ? (self.mixWanted ?
                        "请说一句话，正在检测麦克风和两段音效。" :
                        "请说一句话，正在检测人声，不发送音效。") : nil
                }, ended:{ [weak self, weak channel] message in
                    guard let self, let channel, self.mix === channel else { return }
                    self.stopAudio(message)
                })
            }
        }
    }

    func stopAudio(_ note: String? = nil) {
        mix?.stop()
        mix = nil
        audioBusy = false
        audioLive = false
        audioTest = false
        audioNote = note
    }

    func checkOutput(cardOnly: Bool) {
        guard !audioTest, !checking, !waiting, !state.running else { return }
        audioNote = nil
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.obsproject.obs-studio").isEmpty else {
            checkResult = "请先退出 OBS 主程序，再测试扩展能否独立工作。"
            return
        }
        if startup == .awaitingDevice { startup = .idle }
        checking = true
        checkWaiting = true
        checkResult = "等待相机权限。测试只使用 OBS 虚拟相机。"
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self, self.active, self.checking else { return }
                self.checkWaiting = false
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
    @Published var localSound = true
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
            keyError = !shortcuts.enable()
        } else { shortcuts.disable() }
    }

    func cycle() {
        guard !waiting, !checking, !audioTest, cameras.count > 1, let i = cameras.firstIndex(where: { $0.uniqueID == selection }) else { return }
        let id = cameras[(i+1) % cameras.count].uniqueID
        if state.running {
            notify("已切换摄像头，请重新采集背景")
            switchCamera(id)
        } else { selection = id }
    }

    func mode(_ mode: Effect) {
        engine.queue.async { self.engine.changeMode(mode) }
    }

    init() {
        check.showPreview = { [weak engine] frame,time in try engine?.enqueuePreview(frame,at:time) }
        engine.didChange = { [weak self] status in
            guard let self, self.active else { return }
            let runningChanged = self.state.running != status.running
            if runningChanged { self.setGlobals(status.running) }
            if status.gestures != self.state.gestures {
                self.notify(status.gestures ? "手势已开启 · " + status.mode.gesture : "手势已关闭")
            } else if status.hidden != self.state.hidden && status.ready {
                self.notify(status.hidden ? "正在隐身" : "正在现身")
            }
            if self.state.running && !status.running && self.audioBusy {
                self.stopAudio("摄像头已关闭，已停止向 BlackHole 发送音频。")
            }
            self.state = status
            if runningChanged && status.running { self.startVoice() }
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
                if self.audioLive && self.sendingEffects { self.mix?.play(mode) }
                guard self.localSound else { return }
                let player = self.sounds[mode]
                player?.currentTime = 0
                if player?.play() != true {
                    self.state.message = "无法播放音效，请检查音频输出和应用资源。"
                }
            }
        }
        refreshAudio()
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
        if !previous.isEmpty {
            engine.queue.async { [engine] in engine.disconnected(id: previous) }
        }
        if !checking, !audioTest, !state.running, startup.deviceArrived(next) {
            refreshAudio()
            switchCamera(next)
        }
    }

    func start(manual: Bool = false, permissionRestored: Bool = false) {
        guard active, !state.running, !audioTest, !checking, !waiting,
              startup.begin(selection: selection, manual: manual, permissionRestored: permissionRestored)
        else { return }
        refreshAudio()
        checkResult = nil
        denied = false
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self, self.active, case .authorizing = self.startup else { return }
                self.denied = !granted
                if granted { self.refresh() }
                if self.startup.authorized(granted, current: self.selection) {
                    self.switchCamera(self.selection)
                }
            }
        }
    }

    func checkPermissionOnReturn() {
        guard startup == .denied, AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        start(permissionRestored: true)
    }

    func switchCamera(_ id: String) {
        guard active, let device = cameras.first(where: { $0.uniqueID == id }) else {
            startup = .idle
            return
        }
        startup = .opening
        selection = id
        UserDefaults.standard.set(id, forKey: "camera")
        engine.queue.async { [engine, weak self] in
            engine.start(camera: device)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active, self.startup == .opening else { return }
                self.startup = .idle
            }
        }
    }

    func stop() {
        startup = .idle
        engine.queue.async { self.engine.stop() }
    }

    func close() {
        setGlobals(false)
        active = false
        stopAudio()
        discovery.invalidate()
        check.stop()
        stop()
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
    private var mixHint: String {
        guard model.hasCable else { return "发送音效需要 BlackHole 2ch，安装后在「更多」中刷新设备。" }
        guard let mic = model.microphones.first(where: { $0.id == model.micID }) else { return "未发现麦克风。" }
        return "关闭后，对方仍能听到你通过「" + mic.name + "」说话，本机播放不受影响。"
    }

    private var canCheck: Bool {
        !state.running && !model.checking && !model.waiting && !model.audioBusy
    }

    private var moreMenu: some View {
        Menu {
            if state.running || model.startup == .awaitingDevice {
                Button("暂停采集") { model.stop() }.disabled(model.waiting)
            } else {
                Button("恢复采集") { model.start(manual: true) }
                    .disabled(model.waiting || model.checking || model.audioTest)
            }
            Divider()
            Picker("麦克风", selection: Binding(get: { model.micID }, set: model.selectMicrophone)) {
                if model.microphones.isEmpty { Text("未发现麦克风").tag("") }
                ForEach(model.microphones) { mic in Text(mic.name).tag(mic.id) }
            }.pickerStyle(.menu).disabled(model.audioTest || model.waiting || model.checking)
            Toggle("本机播放音效", isOn: $model.localSound)
            Button("刷新设备") {
                model.refresh()
                model.refreshAudio()
                if state.running && model.mixAvailable { model.startAudio(test: false) }
            }.disabled(model.waiting || model.checking || model.audioBusy)
            Divider()
            Button("检测 OBS 输出 · 5 秒") { model.checkOutput(cardOnly: false) }
                .disabled(!canCheck)
            Button("发送 OBS 测试图 · 90 秒") { model.checkOutput(cardOnly: true) }
                .disabled(!canCheck)
            Button(model.mixWanted ? "检测人声和音效 · 5 秒" : "检测人声 · 5 秒") { model.startAudio(test: true) }
                .disabled(!canCheck || !model.mixAvailable)
                .help("会前使用。按「发送音效」的设置检测人声或人声和音效，检查 BlackHole 回读电平，不保存录音。")
            #if !PREVIEW_BUILD
            Divider()
            Button("启用扩展") { installer.request(activate: true) }.disabled(installer.busy)
            Button("移除扩展") { installer.request(activate: false) }.disabled(installer.busy)
            #endif
        } label: {
            Image(systemName: "ellipsis.circle").font(.title3)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("更多").help("暂停或恢复采集、麦克风、本机音效和会前检测")
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Picker("摄像头", selection: Binding(get: { model.selection }, set: { id in
                    if state.running { model.switchCamera(id) } else { model.selection = id }
                })) {
                    if model.cameras.isEmpty { Text("未发现摄像头").tag("") }
                    ForEach(model.cameras, id: \.uniqueID) { device in
                        Text(device.isContinuityCamera ? device.localizedName + "（连续互通）" : device.localizedName).tag(device.uniqueID)
                    }
                }
                .disabled(model.waiting || model.checking || model.audioTest)
                Spacer(minLength: 12)
                if model.audioTest {
                    Button("停止检测") { model.stopAudio() }
                } else if model.checking {
                    Button(model.waiting ? "等待授权…" : "停止检测") { model.stopCheck() }.disabled(model.waiting)
                }
                moreMenu
            }
            ZStack {
                Color.black
                Preview(display: model.engine.preview)
                if !state.running && (!model.checking || model.waiting) {
                    LinearGradient(colors:[Color(white:0.14),Color(white:0.075)],
                                   startPoint:.topLeading,endPoint:.bottomTrailing)
                    VStack(spacing: 12) {
                        if model.checking || model.audioTest || model.waiting {
                            ProgressView().controlSize(.large)
                        } else {
                            Image(systemName:"video.slash").font(.system(size:34,weight:.light))
                        }
                        Text(previewStatus)
                        if model.denied && !model.checking && !model.audioTest {
                            Button("打开相机权限设置") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
                            }
                        }
                    }.foregroundStyle(.white.opacity(0.8))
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

            Picker("特效", selection: Binding(get: { state.mode }, set: model.mode)) {
                ForEach(Effect.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .disabled(model.checking || model.audioTest || state.hidden || state.countdown != nil)

            HStack(spacing: 12) {
                Button(state.ready ? "重新采集背景" : "采集背景 · 5 秒") { model.calibrate() }
                    .disabled(!state.running || state.countdown != nil)
                Spacer()
                if model.audioLive && model.mixWanted {
                    Text("音量").foregroundStyle(.secondary)
                    Slider(value: $model.effectGain, in: 0...1)
                        .frame(width: 86).accessibilityLabel("会议音效音量")
                }
                Toggle("发送音效", isOn: Binding(get: {
                    model.mixWanted && model.mixAvailable && (!state.running || model.audioBusy)
                }, set: model.setMix))
                .toggleStyle(.switch)
                .disabled(!model.mixAvailable || model.audioTest ||
                          model.checking || model.waiting || (state.running && !model.audioBusy))
                .help(mixHint)
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(model.checkResult ?? state.message ?? hint)
                        .foregroundStyle(state.message == nil ? Color.secondary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if state.running {
                        Text("预览 " + number(state.rates?.preview) + " FPS")
                        if state.destination == .obs { Text("OBS " + number(state.rates?.sent) + " FPS") }
                    }
                }
                .help(state.gestures ? "手势识别每秒 " + number(state.rates?.gesture) + " 次，⌘⇧T 开关手势，⌘⇧C 切换相机。" : "")
                if let issue = state.outputIssue { Text("仅本机预览，每 5 秒重试 · " + issue).foregroundStyle(.orange) }
                if model.keyError { Text("全局快捷键被占用，可在窗口内用 T 和 C。").foregroundStyle(.orange) }
                if model.audioLive {
                    Text(model.sendingEffects ? "BlackHole 2ch · 人声和音效" : "BlackHole 2ch · 仅人声")
                } else if let note = model.audioNote { Text(note) }
                #if !PREVIEW_BUILD
                if let note = installer.note { Text(note) }
                #endif
            }
            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(minWidth: 570, idealWidth: 680, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity)
        .onAppear { model.start() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.checkPermissionOnReturn()
        }
        .onDisappear { model.close() }
        .background {
            Group {
                Button("切换可见性") { model.toggle() }.keyboardShortcut(.space,modifiers: []).disabled(!state.ready)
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

    private var previewStatus: String {
        if model.audioTest { return "音频检测中" }
        if model.checking { return "虚拟相机检测中" }
        if model.denied { return "请在系统设置中允许相机访问" }
        if model.startup == .awaitingDevice { return "正在等待摄像头" }
        if model.waiting || model.startup == .initial { return "正在启动摄像头…" }
        if state.message != nil { return "摄像头不可用" }
        return "采集已暂停"
    }

    private var hint: String {
        if model.denied { return "允许相机访问后，返回 VanishCam。" }
        if !state.running {
            if model.startup == .awaitingDevice { return "连接摄像头后会自动开始预览。" }
            if model.waiting || model.startup == .initial {
                return model.mixAvailable ? "预览开始后，麦克风声音会送到 BlackHole 2ch。" : "摄像头就绪后可采集背景。"
            }
            return "在右上角「更多」中选择「恢复采集」。"
        }
        if let seconds = state.countdown { return "请离开画面，\(seconds) 秒后采集背景。" }
        if !state.ready { return "固定机位，点击「采集背景」后离开画面 5 秒。" }
        let action = state.hidden ? "现身" : "隐身"
        if !state.gestures { return "手势已暂停，按 T 恢复。按空格\(action)。" }
        return "\(state.mode.gesture)或按空格\(action)。"
    }
}
