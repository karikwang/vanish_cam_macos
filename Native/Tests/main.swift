import Darwin
import Foundation
import CoreMedia
import CoreVideo

setbuf(stdout, nil)
var t = Trigger()
precondition(!t.update(seen: true, at: 0))
precondition(t.update(seen: true, at: 0.4))
precondition(!t.update(seen: true, at: 1.2))
precondition(!t.update(seen: false, at: 1.3))
precondition(!t.update(seen: true, at: 1.5))
precondition(!t.update(seen: true, at: 2))
precondition(!t.update(seen: false, at: 2.2))
precondition(!t.update(seen: false, at: 2.6))
precondition(!t.update(seen: true, at: 2.7))
precondition(t.update(seen: true, at: 3.1))
var fade = Fade()
precondition(fade.amount(at: 0.0) == 0)
fade.toggle(at: 1)
let level = fade.amount(at: 1.32)
precondition(level > 0.45 && level < 0.55)
fade.toggle(at: 1.32)
precondition(fade.amount(at: 1.32) == level)
precondition(fade.amount(at: 2) == 0)
fade.toggle(at: 3)
precondition(fade.amount(at: 4) == 1)
let pool = FramePool(shared: false)
var samples: [CMSampleBuffer] = []
for i in 0..<300 {
    let time = CMTime(value: Int64(i), timescale: 30)
    guard let frame = pool.next() else { fatalError("pool exhausted") }
    let sample = try Video.sample(frame, at: time)
    precondition(sample.presentationTimeStamp == time)
    precondition(sample.imageBuffer === frame)
    precondition(sample.duration == Video.duration)
    samples.append(sample)
    if samples.count == 6 {
        precondition(pool.next() == nil)
        samples.removeFirst()
    }
}
print("PASS: trigger, sustained hold, release, interrupted fades, 300 video samples, bounded pool")

import CoreGraphics
import Vision

var gate = Trigger(hold: 1)
for time in [0.0,0.3,0.6,0.99] { precondition(!gate.update(seen: true,at: time)) }
precondition(gate.update(seen: true,at: 1))
precondition(!gate.update(seen: true,at: 1.4))
precondition(!gate.update(seen: false,at: 1.5))
precondition(!gate.update(seen: false,at: 1.9))
for time in [2.0,2.3,2.7] { precondition(!gate.update(seen: true,at: time)) }
precondition(gate.update(seen: true,at: 3.05))
let v: Hand = [.wrist: .init(x: 0.5,y: 0.2), .middleMCP: .init(x: 0.5,y: 0.4),
               .indexTip: .init(x: 0.42,y: 0.7), .indexPIP: .init(x: 0.45,y: 0.5),
               .middleTip: .init(x: 0.58,y: 0.7), .middlePIP: .init(x: 0.55,y: 0.5),
               .ringTip: .init(x: 0.5,y: 0.38), .ringPIP: .init(x: 0.5,y: 0.43),
               .littleTip: .init(x: 0.6,y: 0.38), .littlePIP: .init(x: 0.6,y: 0.43)]
var together = v
together[.indexTip] = CGPoint(x: 0.49,y: 0.7)
together[.middleTip] = CGPoint(x: 0.51,y: 0.7)
let face = CGRect(x: 0.4,y: 0.44,width: 0.2,height: 0.3)
precondition(Pose.matches(.fade,hands: [v],face: nil))
precondition(Pose.matches(.particles,hands: [v],face: nil))
precondition(!Pose.matches(.particles,hands: [together],face: nil))
precondition(Pose.matches(.teleport,hands: [together],face: face))
precondition(!Pose.matches(.teleport,hands: [together],face: nil))
precondition(!Pose.matches(.teleport,hands: [together],face: face.offsetBy(dx: 0.55,dy: 0)))
precondition(Pose.matches(.smoke,hands: [v,together],face: nil))
precondition(!Pose.matches(.smoke,hands: [v],face: nil))
print("PASS: gesture geometry, forehead 1s gate, release and rearm")

func renderTests() {
    let frames = FramePool(shared: false)
    let live = frames.next()!, bg = frames.next()!, result = frames.next()!
    for frame in [live,bg] {
        precondition(CVPixelBufferLockBaseAddress(frame,[]) == kCVReturnSuccess)
        let row = CVPixelBufferGetBytesPerRow(frame)
        for y in 0..<Video.height {
            let d = CVPixelBufferGetBaseAddress(frame)!.advanced(by: y*row).assumingMemoryBound(to: UInt32.self)
            for x in 0..<Video.width {
                d[x] = frame === live && (450..<830).contains(x) && (150..<640).contains(y) ? 0xffffffff : 0xff000000
            }
        }
        CVPixelBufferUnlockBaseAddress(frame,[])
    }
    func count(_ image: CVPixelBuffer) -> Int {
        precondition(CVPixelBufferLockBaseAddress(image,.readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
        var total = 0
        for y in 0..<Video.height {
            let p = CVPixelBufferGetBaseAddress(image)!.advanced(by: y*CVPixelBufferGetBytesPerRow(image)).assumingMemoryBound(to: UInt8.self)
            for x in 0..<Video.width { total += Int(p[x*4+2]) }
        }
        return total
    }
    let reference = count(live)
    precondition(reference == 380*490*255)
    precondition(Effects.normalize(live,to: result) && count(result) == reference)
    let fx = Effects()
    var checks = Set<Int>()
    for mode in Effect.allCases {
        fx.prepare(live,background: bg,mode: mode,useVision: false)
        for progress in [0.0,0.35,0.7,1.0] {
            autoreleasepool {
                precondition(fx.render(live,background: bg,mode: mode,amount: progress,to: result))
                let value = count(result)
                print(mode.rawValue,progress,value)
                if progress == 0 && mode == .teleport {
                    precondition(Double(value)/Double(reference) > 0.87 && Double(value)/Double(reference) < 0.95)
                } else if progress == 0 { precondition(abs(reference-value) < 1000) }
                else if progress == 1 { precondition(mode == .smoke ? value > 10000 : value < 1000) }
                else if progress == 0.35 { precondition(value != reference && value > 0); checks.insert(value) }
            }
        }
    }
    precondition(checks.count == 4)
    fx.prepare(live,background:bg,mode:.teleport,useVision:false)
    for amount in [1.0,0.58,0.0] {
        precondition(fx.render(live,background:bg,mode:.teleport,amount:amount,returning:true,to:result))
        let value = count(result)
        if amount == 0 { precondition(value == reference) }
        else { precondition(value > 0 && value < reference) }
    }
    print("PASS: four distinct transitions and final frame checks")
}
renderTests()

func testCardIDs() {
    let frames = FramePool(shared: false)
    let buffer = frames.next()!
    for id in 0...255 {
        precondition(TestCard.paint(buffer,id: id))
        precondition(TestCard.read(buffer) == id)
    }
    precondition(CVPixelBufferLockBaseAddress(buffer,[]) == kCVReturnSuccess)
    memset(CVPixelBufferGetBaseAddress(buffer)!,0,CVPixelBufferGetBytesPerRow(buffer)*CVPixelBufferGetHeight(buffer))
    CVPixelBufferUnlockBaseAddress(buffer,[])
    precondition(TestCard.read(buffer) == nil)
    print("PASS: 256 unique card IDs, blank-frame rejection")
}
testCardIDs()

import AVFoundation
import CryptoKit

func testTeleport() {
    var fade = Fade()
    fade.toggle(at:0,duration:Effect.teleport.duration,linear:true)
    precondition(abs(fade.amount(at:0.13)-0.25) < 1e-8)
    fade.toggle(at:1,duration:Effect.teleport.duration,linear:true)
    precondition(abs(fade.amount(at:1.13)-0.75) < 1e-8)
    precondition(SpeedLines.personOpacity(progress:0,returning:false) == 0.92)
    precondition(SpeedLines.personOpacity(progress:0.38,returning:false) == 0)
    precondition(SpeedLines.personOpacity(progress:0.41,returning:true) == 0)
    precondition(SpeedLines.personOpacity(progress:0.42,returning:true) == 0.30)
    precondition(SpeedLines.personOpacity(progress:0.5,returning:true) == 0.95)
    precondition(SpeedLines.personOpacity(progress:0.78,returning:true) == 1)
    let w = Video.width, h = Video.height
    var mask = [UInt8](repeating: 0,count:w*h)
    for y in 150..<640 {
        for x in 450..<830 { mask[y*w+x] = 255 }
    }
    let lines = SpeedLines(mask:mask,width:w,height:h)
    for returning in [false,true] {
        let peak = lines.strokes(amount:returning ? 0.58 : 0.38,returning:returning)
        precondition(peak.count == 50 && abs(peak[0].alpha - 0.92) < 1e-8)
        precondition(peak.map { $0.y2-$0.y1 }.max() == (returning ? 378 : 371))
        precondition(lines.strokes(amount:returning ? 0 : 1,returning:returning).isEmpty)
        // Reference: goku_effect.py cv2.line calls for each 30 FPS sample, same mask.
        var records = ""
        for i in 0..<16 {
            let p = Double(i)/30/0.52
            for s in lines.strokes(amount:returning ? 1-p : p,returning:returning) {
                records += "\(s.x),\(s.y1),\(s.y2),\(s.width),\(s.light ? 1 : 0)\n"
            }
        }
        let hash = SHA256.hash(data:Data(records.utf8)).map { String(format:"%02x",$0) }.joined()
        print("Teleport geometry", returning, hash)
        precondition(hash == (returning ? "d56b53f900148c98c7759502525c59383aebb81399e65cc01b1c03c1539ea6f4" :
            "1f3e3e523e88af6b6168d72e78e6638ff447668ff5a5a8eedf5b5a6c4257bfa8"))
    }
    print("PASS: reference teleport strokes, timing and flicker in both directions")
}
testTeleport()

for name in ["teleport","vanish"] {
    let url = Bundle.main.url(forResource:name,withExtension:"MP3")!
    let player = try AVAudioPlayer(contentsOf:url)
    precondition(player.duration > 1)
    let data = try Data(contentsOf:url)
    let digest = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
    precondition(digest == (name == "teleport" ? "826f6cc61915a67c8ffeb341c55ceb63f3c6950c919ebad3f34f409eff99d9c4" : "dd1e45175a70524743ffade3f7f7880e255d235c8b268a4eddb9d513a07f3890"))
    print("PASS: original audio bytes and duration", name, player.duration)
    // A headless process may have no Core Audio output device or MP3 codec.
    player.volume = 0
    guard player.prepareToPlay() else {
        print("SKIP: no playback device for", name)
        continue
    }
    let file = try AVAudioFile(forReading:url)
    let pcm = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length))!
    try file.read(into:pcm)
    let samples = UnsafeBufferPointer(start:pcm.floatChannelData![0],count:Int(pcm.frameLength))
    precondition(samples.contains { abs($0) > 0.01 })
    print("PASS: decoded",name,player.duration,"seconds")
}
var rates = FrameMeter(at:0)
for i in 1...60 {
    rates.preview += 1
    if i%3 == 0 { rates.gesture += 1 }
    if i%2 == 0 { rates.sent += 1 }
}
precondition(rates.read(at:1.99) == nil)
let r = rates.read(at:2)!
precondition(r.preview == 30 && r.gesture == 10 && r.sent == 15)
precondition(rates.read(at:4)!.preview == 0)
print("PASS: frame meter isolates workflow stages and resets")
func testIndependentOutput() throws {
    let previewPool = FramePool(shared:false), sendPool = FramePool(shared:false)
    for i in 0..<600 {
        try autoreleasepool {
            let input = previewPool.next()!
            precondition(TestCard.paint(input,id:i))
            let t = CMTime(value:Int64(i),timescale:30)
            let display = try Video.sample(input,at:t)
            let transfer = try Video.outputSample(input,at:t,pool:sendPool)!
            precondition(display !== transfer && display.imageBuffer !== transfer.imageBuffer)
            CMSetAttachment(display,key:"displayOnly" as CFString,value:kCFBooleanTrue,attachmentMode:kCMAttachmentMode_ShouldPropagate)
            precondition(CMGetAttachment(transfer,key:"displayOnly" as CFString,attachmentModeOut:nil) == nil)
            precondition(TestCard.paint(input,id:i+1))
            precondition(TestCard.read(transfer.imageBuffer!) == (i & 255))
            precondition(transfer.presentationTimeStamp == display.presentationTimeStamp)
        }
    }
    print("PASS: 600 independent frames, pixel and metadata isolation")
}
try testIndependentOutput()

func testCameraChanges() {
    let mac = "built-in", phone = "continuity", usb = "external"
    func select(_ current: String, _ available: [String]) -> String {
        CameraDiscovery.selectedID(current,available:available,saved:phone)
    }
    precondition(select("",[]) == "")
    precondition(select("",[mac,phone]) == phone)
    precondition(select(mac,[phone,mac]) == mac)
    precondition(select(phone,[mac,phone,usb]) == phone)
    precondition(select(phone,[mac,usb]) == mac)
    precondition(select(mac,[mac,usb,phone]) == mac)
    precondition(select(mac,[]) == "")
    precondition(select("",[usb]) == usb)
    precondition(!CameraDiscovery.accepts(id: Video.obsID.uuidString, name: "other"))
    precondition(!CameraDiscovery.accepts(id: Video.deviceID.uuidString, name: "other"))
    precondition(!CameraDiscovery.accepts(id: "other", name: Destination.obs.rawValue))
    precondition(!CameraDiscovery.accepts(id: "other", name: Destination.native.rawValue))
    precondition(CameraDiscovery.accepts(id: phone, name: "iPhone"))
    if #available(macOS 14.0, *) {
        precondition(CameraDiscovery.deviceTypes.contains(.continuityCamera))
        precondition(CameraDiscovery.deviceTypes.contains(.external))
    }
    precondition(CameraDiscovery.deviceTypes.contains(.builtInWideAngleCamera))
    let discovery = CameraDiscovery()
    discovery.observe {}
    let ids = discovery.inputs.map(\.uniqueID)
    precondition(ids.count == Set(ids).count)
    discovery.invalidate()
    print("PASS: device discovery, input selection, arrival/removal simulations, virtual output exclusion")
}
testCameraChanges()

func testEdgeBlending() {
    let frames = FramePool(shared:false)
    let live = frames.next()!, bg = frames.next()!, result = frames.next()!
    func paint(_ frame: CVPixelBuffer, plate: Int, person: Int, halo: Bool) {
        precondition(CVPixelBufferLockBaseAddress(frame,[]) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(frame,[]) }
        let row = CVPixelBufferGetBytesPerRow(frame)
        for y in 0..<Video.height {
            let p = CVPixelBufferGetBaseAddress(frame)!.advanced(by:y*row).assumingMemoryBound(to:UInt32.self)
            for x in 0..<Video.width {
                let inside = frame === live && (450..<830).contains(x) && (150..<640).contains(y)
                let v = inside ? (halo && x == 450 ? 245 : person) : plate
                p[x] = 0xff000000 | UInt32(v)*0x010101
            }
        }
    }
    func median(_ x: Int) -> Int {
        precondition(CVPixelBufferLockBaseAddress(result,.readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(result,.readOnly) }
        let row = CVPixelBufferGetBytesPerRow(result)
        let values = (165..<625).map { y in
            Int(CVPixelBufferGetBaseAddress(result)!.load(fromByteOffset:y*row+4*x+1,as:UInt8.self))
        }
        return values.sorted()[values.count/2]
    }
    for (plate,person,halo) in [(225,32,false),(110,32,true),(48,228,false)] {
        paint(bg,plate:plate,person:person,halo:halo)
        paint(live,plate:plate,person:person,halo:halo)
        let fx = Effects()
        for mode in Effect.allCases {
            fx.prepare(live,background:bg,mode:mode,useVision:false)
            for returning in [false,true] {
                let amount: Double
                switch mode {
                case .teleport: amount = returning ? 0.50 : 0.13
                case .fade: amount = 0.5
                case .particles, .smoke: amount = 0.10
                }
                precondition(fx.render(live,background:bg,mode:mode,amount:amount,returning:returning,to:result))
                let edge = median(450), inner = median(465), outer = median(446)
                print("edge",plate,mode.rawValue,returning,edge,inner,outer)
                if halo { precondition(edge <= plate+15) }
                else { precondition(abs(edge-inner) <= 12) }
                precondition(abs(outer-plate) <= 8)
            }
        }
    }
    print("PASS: silhouette edges at both contrast polarities and a bright fringe, both directions")
}
testEdgeBlending()

func movingTests() {
    let pool = FramePool(shared:false)
    let plate = pool.next()!, frame = pool.next()!, output = pool.next()!
    // A curved dark outline, thin wisps and an antialiased edge. 24 levels of exposure
    // change between the empty scene and the camera with a subject in it.
    var xs = [Int]()
    for y in 0..<720 {
        let bend = Int(19.0 * cos(Double(y) / 45.0))
        xs.append(460 + bend - (y%9 == 1 ? 10 : 0))
    }
    func paint(_ image: CVPixelBuffer, offset: Int, pad: Int = 0) {
        precondition(CVPixelBufferLockBaseAddress(image,[]) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(image,[]) }
        for y in 0..<720 {
            let p = CVPixelBufferGetBaseAddress(image)!.advanced(by:y*CVPixelBufferGetBytesPerRow(image)).assumingMemoryBound(to:UInt32.self)
            p.update(repeating:image === plate ? 0xffc0c0c0 : 0xffd8d8d8,count:1280)
            if image === plate { continue }
            let x = xs[y]+offset
            (p+x-pad).update(repeating:0xff303030,count:365+2*pad)
            p[x-1-pad] = 0xff848484
            if y%7 < 3 { p[x-6-pad] = 0xff404040 }
        }
    }
    paint(plate,offset:0)
    for overlays in [false,true] {
        for mode in [Effect.fade, .teleport, .smoke, .particles] {
            let effect = Effects()
            // An outline extending 10 pixels beyond the subject, then a small shift.
            paint(frame,offset:0,pad:10)
            effect.prepare(frame,background:plate,mode:mode,useVision:false)
            var frames = 0
            var worst = 0, lastWall = 0
            for returning in [false,true] {
                let n = Int(ceil(mode.duration*30))
                for i in 0...n {
                    let progress = min(1,Double(i)/30/mode.duration)
                    let shift = (mode == .teleport && !returning) ? 0 : Int(30*sin(progress*5))
                    paint(frame,offset:shift)
                    let t = mode == .teleport ? progress : progress*progress*(3-2*progress)
                    let amount = returning ? 1-t : t
                    precondition(effect.render(frame,background:plate,mode:mode,amount:amount,returning:returning,overlays:overlays,to:output))
                    precondition(CVPixelBufferLockBaseAddress(output,.readOnly) == kCVReturnSuccess)
                    var excesses = [Int]()
                    let wall = Int(CVPixelBufferGetBaseAddress(output)!.load(fromByteOffset:0,as:UInt8.self))
                    if !overlays {
                        precondition((192...216).contains(wall))
                        if i > 0 { precondition(returning ? wall >= lastWall : wall <= lastWall) }
                        lastWall = wall
                    }
                    for y in stride(from:20,to:700,by:3) {
                        let x = xs[y]+shift
                        let p = CVPixelBufferGetBaseAddress(output)!.advanced(by:y*CVPixelBufferGetBytesPerRow(output)).assumingMemoryBound(to:UInt8.self)
                        let excess = max(0,Int(p[(x-3)*4])-wall)
                        excesses.append(excess)
                        if !overlays {
                            for dx in [-30,-15,-7,-5,-3,-2] { precondition(Int(p[(x+dx)*4]) == wall) }
                            if y%7 < 3 {
                                let hair = Int(p[(x-6)*4]), core = Int(p[(x+90)*4])
                                precondition(hair >= core && hair <= wall)
                            }
                        }
                        if !overlays { precondition(p[(x+1)*4] == p[(x+90)*4]) }
                    }
                    worst = max(worst,excesses.sorted()[excesses.count/2])
                    CVPixelBufferUnlockBaseAddress(output,.readOnly)
                    frames += 1
                }
            }
            // Only the smoke cloud intentionally illuminates a wide area.
            precondition(worst <= (overlays && mode == .smoke ? 24 : 0))
            print("PASS: moving contour",mode.rawValue,frames,"overlays",overlays,"max median excess",worst)
        }
    }
}
movingTests()

func testMeetingMix() {
    var mixer = VoiceMixer()
    func feed(_ voice:[Float]) { voice.withUnsafeBufferPointer { mixer.push($0) } }
    func render(_ n:Int) -> [Float] {
        var out = [Float](repeating:.nan,count:n*2)
        out.withUnsafeMutableBufferPointer { mixer.render($0) }
        for i in stride(from:0,to:out.count,by:2) {
            precondition(out[i] == out[i+1] && abs(out[i]) <= 1)
        }
        return stride(from:0,to:out.count,by:2).map { out[$0] }
    }
    mixer.gain = 0.5
    // Turning effects off must preserve every pending microphone sample.
    feed([0.125,0.25,-0.25,0.375,-0.125,0.5])
    mixer.trigger([0.5,0.5,0.5,0.5])
    precondition(render(1) == [0.375])
    mixer.setEffectsEnabled(false)
    precondition(render(1) == [0.25])
    mixer.trigger([1,1,1,1])
    precondition(render(2) == [-0.25,0.375])
    mixer.setEffectsEnabled(true)
    precondition(render(1) == [-0.125])
    mixer.trigger([-0.5])
    precondition(render(1) == [0.25] && mixer.count == 0 && mixer.gain == 0.5)
    for i in 0..<1000 {
        let enabled = i%2 == 0
        feed([0.125,-0.125])
        mixer.setEffectsEnabled(enabled)
        mixer.trigger([0.5,0.5,0.5])
        precondition(render(2) == (enabled ? [0.375,0.125] : [0.125,-0.125]))
    }
    mixer.setEffectsEnabled(true)
    print("PASS: voice survives 1000 effect switches, interrupted clips never resume, gain preserved")
    feed([0.25,0.25,-0.25,0.99,-0.99])
    mixer.trigger([0.5,-0.5,0.25,0.7,-0.7])
    precondition(render(5) == [0.5,0,-0.125,1,-1])
    mixer.trigger([0.5,0.375,0.75])
    precondition(render(1) == [0.25])
    mixer.trigger([-0.25,0.5])
    precondition(render(3) == [-0.125,0.25,0])
    mixer.gain = 0
    mixer.trigger([1,1,1,1])
    feed([0.25,-0.125,.nan])
    precondition(render(4) == [0.25,-0.125,0,0])
    feed(Array(repeating:0.125,count:8820))
    precondition(mixer.count == 4410)
    feed([0.5])
    precondition(render(4410).last == 0.5)
    precondition(render(8) == Array(repeating:Float(0),count:8))
    var clip = [Float](repeating:0.1,count:44100)
    clip[0] = 0.2
    var out = [Float](repeating:0,count:882)
    mixer.gain = 1
    let voice = [Float](repeating:0.25,count:441)
    for i in 0..<60000 {
        if i%50 == 0 { mixer.trigger(clip) }
        feed(voice)
        out.withUnsafeMutableBufferPointer { mixer.render($0) }
        precondition(abs(out[0]-(i%50 == 0 ? 0.45 : 0.35)) < 0.0001 && mixer.count == 0)
        precondition(out[0] == out[1] && out[881] == 0.35)
    }
    var check = LoopbackCheck()
    check.sent = (0..<500).map { Float(($0*317)%29)/30 }
    check.received = [Float](repeating:0,count:500)
    precondition(!check.match(60,170))
    check.received = Array(repeating:0,count:9)+check.sent
    precondition(check.match(60,170) && check.match(210,420))
    check.micBlocks = 500
    check.peak = 0.3
    precondition(check.voiceReport.contains("人声回读通过"))
    check.received = [Float](repeating:0,count:500)
    precondition(!check.voiceReport.contains("人声回读通过"))
    let cable = SoundDevice(id:"test",name:"BlackHole 2ch",transport:kAudioDeviceTransportTypeVirtual,input:true,output:true)
    precondition(cable.isCable && !cable.isMic)
    print("PASS: mix, gain, clipping, restart, silence, FIFO limits, 60000 simulated blocks, 1200 triggers, correlation and feedback guard")
}
testMeetingMix()

#if TESTING
import QuartzCore
private final class MockOBS: FrameOutput {
    var sent = 0
    var stalled = false
    func send(_ image: CVPixelBuffer, at time: CMTime) throws -> Bool {
        if stalled { throw OutputError.stalled }
        sent += 1
        return true
    }
}

func testAutoSetup() {
    let camera = Capture()
    let frames = FramePool(shared: false)
    let input = frames.next()!
    precondition(TestCard.paint(input, id: 1))
    let sink = MockOBS()
    var attempts = 0
    camera.simulateStart {
        attempts += 1
        if attempts == 1 { throw OutputError.missing(.obs) }
        return sink
    }
    func frame(_ t: Double) { camera.simulateFrame(input, at: t) }
    frame(CACurrentMediaTime())
    camera.calibrate()
    let t = CACurrentMediaTime()
    frame(t+3)
    precondition(!camera.testState.ready && !camera.testState.gestures && attempts == 0 && sink.sent == 0)
    frame(t+6)
    precondition(camera.testState.ready && camera.testState.gestures && attempts == 1)
    precondition(camera.testState.outputIssue != nil && camera.testState.destination == .preview)
    frame(t+10)
    precondition(attempts == 1 && sink.sent == 0)
    frame(t+11.1)
    precondition(camera.testState.destination == .obs && attempts == 2 && sink.sent == 1)
    precondition(camera.testState.outputIssue == nil)
    sink.stalled = true
    frame(t+12)
    precondition(camera.testState.destination == .preview && camera.testState.gestures)
    sink.stalled = false
    frame(t+16)
    precondition(attempts == 2 && sink.sent == 1)
    frame(t+17.1)
    precondition(attempts == 3 && sink.sent == 2)
    camera.setGestures(false)
    camera.changeMode(.teleport)
    precondition(!camera.testState.gestures)
    camera.calibrate()
    let next = CACurrentMediaTime()
    frame(next+2)
    precondition(camera.testState.destination == .preview && sink.sent == 2)
    frame(next+6)
    precondition(!camera.testState.gestures && attempts == 4 && sink.sent == 3)
    camera.setGestures(true)
    camera.toggleVisibility()
    precondition(camera.testState.hidden && camera.testState.gestures)
    camera.stop()
    precondition(!camera.testState.running && !camera.testState.gestures && camera.testState.destination == .preview)
    camera.simulateStart { sink }
    camera.calibrate()
    frame(CACurrentMediaTime()+6)
    precondition(camera.testState.gestures && sink.sent == 4 && !camera.testState.hidden)
    camera.stop()
    print("PASS: automatic gestures, OBS startup after countdown, retry, stalled sink, recalibration, keyboard toggle and restart")
}
testAutoSetup()
#endif

func testCameraStartup() {
    var launch = CameraStartup.initial
    precondition(launch.begin(selection:"mac"))
    precondition(launch.busy && !launch.begin(selection:"mac"))
    precondition(launch.authorized(true,current:"mac") && launch == .opening)
    precondition(!launch.deviceArrived("phone") && !launch.begin(selection:"mac",manual:true))
    launch = .idle
    precondition(!launch.begin(selection:"mac"))
    precondition(!launch.deviceArrived("phone") && !launch.begin(selection:"phone",permissionRestored:true))
    precondition(launch.begin(selection:"phone",manual:true))
    precondition(!launch.authorized(false,current:"phone") && launch == .denied)
    precondition(!launch.begin(selection:"phone") && !launch.deviceArrived("mac"))
    precondition(launch.begin(selection:"phone",permissionRestored:true))
    precondition(launch.authorized(true,current:"phone"))
    var delayed = CameraStartup.initial
    precondition(delayed.begin(selection:""))
    precondition(!delayed.authorized(true,current:"") && delayed == .awaitingDevice)
    precondition(!delayed.deviceArrived("") && delayed.deviceArrived("usb"))
    precondition(!delayed.deviceArrived("usb"))
    var unplugged = CameraStartup.initial
    precondition(unplugged.begin(selection:"phone"))
    precondition(!unplugged.authorized(true,current:"mac") && unplugged == .idle)
    precondition(!unplugged.deviceArrived("phone"))
    var pending = CameraStartup.initial
    precondition(pending.begin(selection:""))
    pending = .idle
    precondition(!pending.authorized(true,current:"mac") && !pending.deviceArrived("mac"))
    print("PASS: launch once, delayed discovery, pause, manual resume, permission recovery, disconnect and cancellation")
}
testCameraStartup()
