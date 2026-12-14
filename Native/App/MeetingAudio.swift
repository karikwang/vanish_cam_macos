import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

struct SoundDevice: Identifiable {
    let id: String
    let name: String
    let transport: UInt32
    let input, output: Bool
    var isCable: Bool { name == "BlackHole 2ch" && input && output }
    var isMic: Bool {
        input && !isCable && transport != kAudioDeviceTransportTypeVirtual &&
        transport != kAudioDeviceTransportTypeAggregate && !name.lowercased().contains("blackhole")
    }

    static func list() -> [SoundDevice] {
        func key(_ selector: UInt32, _ scope: UInt32 = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
            .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        }
        func string(_ id: AudioDeviceID, _ selector: UInt32) -> String? {
            var a = key(selector), v: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout.size(ofValue: v))
            guard AudioObjectGetPropertyData(id,&a,0,nil,&size,&v) == noErr else { return nil }
            return v?.takeRetainedValue() as String?
        }
        func streams(_ id: AudioDeviceID, _ scope: UInt32) -> Bool {
            var a = key(kAudioDevicePropertyStreams,scope), bytes: UInt32 = 0
            return AudioObjectGetPropertyDataSize(id,&a,0,nil,&bytes) == noErr && bytes > 0
        }
        var a = key(kAudioHardwarePropertyDevices), size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system,&a,0,nil,&size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating:0,count:Int(size)/4)
        guard AudioObjectGetPropertyData(system,&a,0,nil,&size,&ids) == noErr else { return [] }
        return ids.compactMap { id in
            var t = key(kAudioDevicePropertyTransportType), value: UInt32 = 0, n: UInt32 = 4
            guard let uid = string(id,kAudioDevicePropertyDeviceUID), let name = string(id,kAudioObjectPropertyName),
                  AudioObjectGetPropertyData(id,&t,0,nil,&n,&value) == noErr else { return nil }
            return SoundDevice(id:uid,name:name,transport:value,input:streams(id,kAudioDevicePropertyScopeInput),
                               output:streams(id,kAudioDevicePropertyScopeOutput))
        }
    }

    static func cableIsDefault(_ uid: String) -> Bool {
        var a = AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyDefaultOutputDevice,
                                           mScope:kAudioObjectPropertyScopeGlobal,mElement:0)
        var id: AudioDeviceID = 0, n: UInt32 = 4
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),&a,0,nil,&n,&id) == noErr else { return true }
        a.mSelector = kAudioDevicePropertyDeviceUID
        var value: Unmanaged<CFString>?
        n = UInt32(MemoryLayout.size(ofValue:value))
        guard AudioObjectGetPropertyData(id,&a,0,nil,&n,&value) == noErr else { return true }
        return value?.takeRetainedValue() as String? == uid
    }
}

// Both audio queues deliver 10 ms blocks on one serial queue. The FIFO absorbs
// independent device clocks without allowing an ever-growing microphone delay.
struct VoiceMixer {
    static let block = 441
    private var ring = [Float](repeating:0,count:4410)
    private var read = 0
    private(set) var count = 0
    private var clip: [Float] = []
    private var cursor = 0
    var gain: Float = 0.8

    private(set) var effectsEnabled = true

    // Keep the microphone FIFO and device clocks intact across a toggle.
    mutating func setEffectsEnabled(_ enabled: Bool) {
        effectsEnabled = enabled
        if !enabled {
            clip = []
            cursor = 0
        }
    }

    mutating func trigger(_ samples: [Float]) {
        guard effectsEnabled else { return }
        clip = samples
        cursor = 0
    }

    mutating func push(_ samples: UnsafeBufferPointer<Float>) {
        for sample in samples {
            if count == ring.count { read = (read+1)%ring.count; count -= 1 }
            ring[(read+count)%ring.count] = sample.isFinite ? sample : 0
            count += 1
        }
    }

    mutating func render(_ stereo: UnsafeMutableBufferPointer<Float>) {
        for i in stride(from:0,to:stereo.count-1,by:2) {
            var voice: Float = 0
            if count > 0 {
                voice = ring[read]
                read = (read+1)%ring.count
                count -= 1
            }
            if cursor < clip.count {
                voice += clip[cursor]*gain
                cursor += 1
            }
            let sample = min(1,max(-1,voice))
            stereo[i] = sample
            stereo[i+1] = sample
        }
    }
}

private struct AudioFailure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

private func requireAudio(_ status: OSStatus, _ action: String) throws {
    if status != noErr { throw AudioFailure("\(action)失败（\(status)），请检查音频设备。") }
}

private func soundClip(_ name: String) throws -> [Float] {
    guard let url = Bundle.main.url(forResource:name,withExtension:"MP3") else { throw AudioFailure("缺少音效文件。") }
    let file = try AVAudioFile(forReading:url,commonFormat:.pcmFormatFloat32,interleaved:false)
    guard file.processingFormat.sampleRate == 44100, file.length > 0, file.length < 441000,
          let pcm = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length))
    else { throw AudioFailure("无法读取音效格式。") }
    try file.read(into:pcm)
    guard let data = pcm.floatChannelData, pcm.frameLength > 0 else { throw AudioFailure("音效解码失败。") }
    let other = pcm.format.channelCount > 1 ? 1 : 0
    return (0..<Int(pcm.frameLength)).map { (data[0][$0] + data[other][$0])*0.5 }
}

// The optional local check retains only block RMS levels, never recordings.
struct LoopbackCheck {
    var sent = [Float](), received = [Float]()
    var peak: Float = 0
    var micBlocks = 0
    var cues = [Int]()

    static func rms(_ data: UnsafeBufferPointer<Float>) -> Float {
        var sum: Float = 0
        for sample in data { sum += sample*sample }
        return sqrt(sum/Float(max(1,data.count)))
    }

    func match(_ start: Int, _ stop: Int, minimum: Float = 0.002) -> Bool {
        let end = min(stop,sent.count)
        guard end-start >= 45, (sent[start..<end].max() ?? 0) > minimum else { return false }
        for offset in -50...50 where start+offset >= 0 && end+offset <= received.count {
            var xy: Double = 0, xx: Double = 0, yy: Double = 0, sx: Double = 0, sy: Double = 0
            for i in start..<end {
                let x = Double(sent[i]), y = Double(received[i+offset])
                xy += x*y; xx += x*x; yy += y*y; sx += x; sy += y
            }
            let n = Double(end-start)
            let denom = sqrt(max(0,(xx-sx*sx/n)*(yy-sy*sy/n)))
            if denom > 1e-10 && (xy-sx*sy/n)/denom > 0.70 { return true }
        }
        return false
    }

    var voiceReport: String {
        guard micBlocks > 50, sent.count > 100, received.count > 100 else {
            return "人声检测未完成，请检查麦克风和 BlackHole 2ch。"
        }
        let end = min(sent.count, received.count) - 50
        guard peak > 0.0001 else { return "麦克风电平过低，请在检测时说句话。" }
        guard cues.isEmpty, match(30, end, minimum: 0.0001) else {
            return "麦克风有信号，但未确认 BlackHole 回读。请在检测时说句话。"
        }
        return "人声回读通过 · BlackHole 2ch 收到麦克风信号，未加入音效。"
    }

    var report: String {
        guard cues.count == 2, micBlocks > 50 else { return "检测未完成。请检查麦克风和 BlackHole 2ch。" }
        let voice = peak > 0.0001 ? "有信号" : "电平过低，请说话重试"
        let first = match(cues[0],cues[0]+110) ? "通过" : "未确认"
        let second = match(cues[1],cues[1]+210) ? "通过" : "未确认"
        return "麦克风\(voice) · 瞬移回读\(first) · 替身术回读\(second)。检测已结束。"
    }
}

final class MeetingAudio {
    private let io = DispatchQueue(label:"wang.karik.audio.io",qos:.userInitiated)
    private let setup = DispatchQueue(label:"wang.karik.audio.setup",qos:.userInitiated)
    private var queues = [AudioQueueRef]()
    private var mixer = VoiceMixer()
    private var clips = [Effect:[Float]]()
    private var check = LoopbackCheck()
    private var running = false
    private var checking = false
    private var lastInput = 0.0, lastOutput = 0.0
    private var timer: DispatchSourceTimer?
    private var failure: ((String) -> Void)?
    private var cancelled = false

    private func addQueue(device: SoundDevice, playback: Bool, loopback: Bool = false) throws {
        let channels: UInt32 = playback || loopback ? 2 : 1
        var format = AudioStreamBasicDescription(mSampleRate:44100,mFormatID:kAudioFormatLinearPCM,
            mFormatFlags:kAudioFormatFlagsNativeFloatPacked,mBytesPerPacket:4*channels,mFramesPerPacket:1,
            mBytesPerFrame:4*channels,mChannelsPerFrame:channels,mBitsPerChannel:32,mReserved:0)
        var q: AudioQueueRef?
        if playback {
            try requireAudio(AudioQueueNewOutputWithDispatchQueue(&q,&format,0,io) { [weak self] queue, buffer in
                guard let self, self.running else { return }
                let samples = UnsafeMutableBufferPointer(start:buffer.pointee.mAudioData.assumingMemoryBound(to:Float.self),
                                                         count:VoiceMixer.block*2)
                self.mixer.render(samples)
                if self.checking { self.check.sent.append(LoopbackCheck.rms(UnsafeBufferPointer(samples))) }
                self.lastOutput = ProcessInfo.processInfo.systemUptime
                self.recycle(queue,buffer)
            },"启动混音输出")
        } else {
            try requireAudio(AudioQueueNewInputWithDispatchQueue(&q,&format,0,io) { [weak self] queue, buffer, _, _, _ in
                guard let self, self.running else { return }
                let samples = UnsafeBufferPointer(start:buffer.pointee.mAudioData.assumingMemoryBound(to:Float.self),
                                                   count:Int(buffer.pointee.mAudioDataByteSize)/4)
                if loopback {
                    self.check.received.append(LoopbackCheck.rms(samples))
                } else if !samples.isEmpty {
                    self.lastInput = ProcessInfo.processInfo.systemUptime
                    self.mixer.push(samples)
                    if self.checking {
                        self.check.peak = max(self.check.peak, LoopbackCheck.rms(samples))
                        self.check.micBlocks += 1
                    }
                }
                self.recycle(queue,buffer)
            },"启动音频输入")
        }
        guard let q else { throw AudioFailure("音频队列不可用。") }
        queues.append(q)
        var uid = device.id as CFString
        let size = UInt32(MemoryLayout<CFString>.size)
        try requireAudio(withUnsafePointer(to:&uid) {
            AudioQueueSetProperty(q,kAudioQueueProperty_CurrentDevice,$0,size)
        },"连接 "+device.name)
        var actual: Unmanaged<CFString>?, bytes = size
        try requireAudio(AudioQueueGetProperty(q,kAudioQueueProperty_CurrentDevice,&actual,&bytes),"确认音频设备")
        guard actual?.takeRetainedValue() as String? == device.id else { throw AudioFailure("音频设备不匹配，已停止发送音频。") }
        let capacity = UInt32(VoiceMixer.block)*channels*4
        for _ in 0..<4 {
            var b: AudioQueueBufferRef?
            try requireAudio(AudioQueueAllocateBuffer(q,capacity,&b),"分配音频缓冲区")
            guard let b else { throw AudioFailure("音频缓冲区不可用。") }
            if playback {
                memset(b.pointee.mAudioData,0,Int(capacity))
                b.pointee.mAudioDataByteSize = capacity
            }
            try requireAudio(AudioQueueEnqueueBuffer(q,b,0,nil),"准备音频缓冲区")
        }
    }

    private func recycle(_ q: AudioQueueRef, _ b: AudioQueueBufferRef) {
        if AudioQueueEnqueueBuffer(q,b,0,nil) != noErr { finish("音频设备已停止，已停止发送音频。") }
    }

    private func finish(_ message: String) {
        guard running else { return }
        running = false
        let callback = failure
        stop()
        DispatchQueue.main.async { callback?(message) }
    }

    func setEffectsEnabled(_ enabled: Bool) {
        io.async { self.mixer.setEffectsEnabled(enabled) }
    }

    func play(_ effect: Effect) {
        io.async {
            guard self.running, self.mixer.effectsEnabled, let clip = self.clips[effect] else { return }
            if self.checking { self.check.cues.append(self.check.sent.count) }
            self.mixer.trigger(clip)
        }
    }

    func volume(_ gain: Float) { io.async { self.mixer.gain = min(1,max(0,gain)) } }

    func start(micID: String, test: Bool, gain: Float, ready: @escaping () -> Void,
               ended: @escaping (String) -> Void) {
        setup.async { [self] in
            do {
                let devices = SoundDevice.list()
                guard let mic = devices.first(where:{ $0.id == micID && $0.isMic }),
                      let cable = devices.first(where:{ $0.isCable }) else {
                    throw AudioFailure("请连接麦克风并确认已安装 BlackHole 2ch。")
                }
                guard !SoundDevice.cableIsDefault(cable.id) else {
                    throw AudioFailure("请先将 Mac 的声音输出改为耳机或扬声器，避免回声。")
                }
                let clips: [Effect:[Float]] = [.teleport:try soundClip("teleport"), .smoke:try soundClip("vanish")]
                if test { try self.addQueue(device:cable,playback:false,loopback:true) }
                try self.addQueue(device:mic,playback:false)
                try self.addQueue(device:cable,playback:true)
                let start = self.io.sync { () -> Bool in
                    guard !self.cancelled else { return false }
                    self.mixer.gain = test ? 0.8 : gain
                    self.clips = clips
                    self.failure = ended
                    self.checking = test
                    self.running = true
                    self.lastInput = ProcessInfo.processInfo.systemUptime
                    self.lastOutput = self.lastInput
                    return true
                }
                guard start else { return }
                for q in self.queues { try requireAudio(AudioQueueStart(q,nil),"打开音频设备") }
                self.io.async { [self] in
                    guard self.running else { return }
                    let timer = DispatchSource.makeTimerSource(queue:self.io)
                    timer.schedule(deadline:.now()+1,repeating:1)
                    timer.setEventHandler { [weak self] in
                        guard let self, self.running else { return }
                        let now = ProcessInfo.processInfo.systemUptime
                        if now-min(self.lastInput,self.lastOutput) > 2 || SoundDevice.cableIsDefault(cable.id) {
                            self.finish("音频设备已变化，已停止发送音频。请检查麦克风和扬声器。")
                        }
                    }
                    self.timer = timer
                    timer.resume()
                    if test {
                        let withEffects = self.mixer.effectsEnabled
                        if withEffects {
                            self.io.asyncAfter(deadline:.now()+0.65) { self.play(.teleport) }
                            self.io.asyncAfter(deadline:.now()+2.1) { self.play(.smoke) }
                        }
                        self.io.asyncAfter(deadline:.now()+5) {
                            if self.running { self.finish(withEffects ? self.check.report : self.check.voiceReport) }
                        }
                    }
                    DispatchQueue.main.async { ready() }
                }
            } catch {
                self.stop()
                let message = error.localizedDescription
                DispatchQueue.main.async { ended(message) }
            }
        }
    }

    func stop() {
        io.async {
            self.cancelled = true
            self.running = false
            self.failure = nil
            self.timer?.cancel()
            self.timer = nil
            self.mixer = VoiceMixer()
            self.setup.async {
                for q in self.queues {
                    AudioQueueStop(q,true)
                    AudioQueueDispose(q,true)
                }
                self.queues.removeAll()
            }
        }
    }
}
