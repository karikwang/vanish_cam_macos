import CoreGraphics
import Accelerate
import Foundation
import Vision
import ImageIO

// Only sample the silhouette when a transition starts. No continuous segmentation.
final class Effects {
    private struct Dot {
        let x, y, phase, delay: Double
        let r, g, b: CGFloat
    }
    private var lines = SpeedLines()
    private var dots: [Dot] = []
    private var exposureShift = 0
    private var center = CGPoint(x: 640, y: 345)
    private var span = 390.0
    private static let log: CGImage? = {
        guard let url = Bundle.main.url(forResource: "substitution_log", withExtension: "png") ??
                Bundle.main.url(forResource: "substitution_log", withExtension: "png", subdirectory: "Resources"),
              let file = CGImageSourceCreateWithURL(url as CFURL,nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(file,0,nil)
    }()

    func clear() {
        lines = SpeedLines()
        exposureShift = 0
        if !dots.isEmpty { dots = [] }
    }

    func prepare(_ frame: CVPixelBuffer, background: CVPixelBuffer, mode: Effect, useVision: Bool = true, keepSmokeAnchor: Bool = false) {
        clear()
        // A dissolve needs no person cutout. On return the log stays put.
        let needsOutline = mode != .fade && !(mode == .smoke && keepSmokeAnchor)
        let width = Video.width, height = Video.height
        guard [frame,background].allSatisfy({ CVPixelBufferGetWidth($0) == width &&
            CVPixelBufferGetHeight($0) == height && CVPixelBufferGetPixelFormatType($0) == kCVPixelFormatType_32BGRA })
            else { return }
        var matte: CVPixelBuffer?
        if useVision && needsOutline {
            let request = VNGeneratePersonSegmentationRequest()
            request.qualityLevel = .fast
            request.outputPixelFormat = kCVPixelFormatType_OneComponent8
            if (try? VNImageRequestHandler(cvPixelBuffer: frame,orientation: .up).perform([request])) != nil {
                matte = request.results?.first?.pixelBuffer
            }
        }
        guard CVPixelBufferLockBaseAddress(frame,.readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(frame,.readOnly) }
        guard CVPixelBufferLockBaseAddress(background,.readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(background,.readOnly) }
        guard let src = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self),
              let bg = CVPixelBufferGetBaseAddress(background)?.assumingMemoryBound(to: UInt8.self) else { return }
        let row = CVPixelBufferGetBytesPerRow(frame), bgRow = CVPixelBufferGetBytesPerRow(background)
        exposureShift = Self.sceneShift(src, row, bg, bgRow)
        guard needsOutline else { return }
        if let m = matte, CVPixelBufferLockBaseAddress(m,.readOnly) != kCVReturnSuccess { matte = nil }
        defer { if let m = matte { CVPixelBufferUnlockBaseAddress(m,.readOnly) } }
        let alpha = matte.flatMap { CVPixelBufferGetBaseAddress($0)?.assumingMemoryBound(to: UInt8.self) }
        let mw = matte.map(CVPixelBufferGetWidth) ?? 0, mh = matte.map(CVPixelBufferGetHeight) ?? 0
        let mr = matte.map(CVPixelBufferGetBytesPerRow) ?? 0
        let step = 5, w = width/step, h = height/step
        var bytes = [UInt8](repeating: 0,count: w*h)
        var count = 0, sx = 0, sy = 0
        for pass in 0...1 {
            for j in 0..<h {
                let y = j*step+2
                for i in 0..<w {
                    let x = i*step+2, k = y*row+4*x, b = y*bgRow+4*x
                    if let alpha, pass == 0 {
                        guard alpha[(y*mh/height)*mr + x*mw/width] > 90 else { continue }
                    } else {
                        let delta = abs(Int(src[k])-Int(bg[b])-exposureShift)
                            + abs(Int(src[k+1])-Int(bg[b+1])-exposureShift)
                            + abs(Int(src[k+2])-Int(bg[b+2])-exposureShift)
                        guard delta > 94 else { continue }
                    }
                    bytes[j*w+i] = 255
                    count += 1; sx += x; sy += height-y
                }
            }
            if count > 30 || alpha == nil || pass == 1 { break }
            count = 0; sx = 0; sy = 0; dots = []; bytes = .init(repeating: 0,count: w*h)
        }
        if count > 30 {
            center = CGPoint(x: sx/count, y: sy/count)
            span = min(620,max(230,sqrt(Double(count))*4.2))
            if mode == .smoke { return }
            // Feather a five-pixel grid, then bilinearly upscale it to camera resolution.
            var soft = [UInt8](repeating: 0,count: w*h)
            for j in 1..<(h-1) {
                for i in 1..<(w-1) {
                    let k = j*w+i
                    var sum = 0
                    for offset in [-w,0,w] {
                        sum += Int(bytes[k+offset-1]) + Int(bytes[k+offset])*2 + Int(bytes[k+offset+1])
                    }
                    // [1, 2, 1] across three rows. Opaque interiors must stay opaque.
                    soft[k] = UInt8(sum / 12)
                }
                soft[j*w] = soft[j*w+1]
                soft[j*w+w-1] = soft[j*w+w-2]
            }
            for x in 0..<w { soft[x] = soft[w+x]; soft[(h-1)*w+x] = soft[(h-2)*w+x] }
            var mask = [UInt8](repeating: 0,count: width*height)
            let result = soft.withUnsafeMutableBytes { source in mask.withUnsafeMutableBytes { dest in
                var a = vImage_Buffer(data: source.baseAddress,height: UInt(h),width: UInt(w),rowBytes: w)
                var b = vImage_Buffer(data: dest.baseAddress,height: UInt(height),width: UInt(width),rowBytes: width)
                return vImageScale_Planar8(&a,&b,nil,vImage_Flags(kvImageNoFlags))
            }}
            if result != kvImageNoError { mask = [] }
            // Keep the original soft outline for the 2.3 stroke geometry.
            if mode == .teleport { lines = SpeedLines(mask: mask, width: width, height: height) }
            if mode == .particles && !mask.isEmpty {
                for j in 0..<h {
                    let y = j*step+2
                    for i in 0..<w where bytes[j*w+i] != 0 {
                        let x = i*step+2
                        // Keep full particle coverage. Sample edge dots a few pixels
                        // inside the silhouette so they don't carry background colors.
                        let m = Int(mask[y*width+x])
                        let k: Int
                        if m < 210 {
                            let point = inwardSample(x:x,y:y,m:m,mask:mask)
                            guard point.alpha >= 210 else { continue }
                            k = point.y*row+4*point.x
                        } else { k = y*row+4*x }
                        // A slightly oversized Vision mask can otherwise lift a
                        // whole ring of bright wall pixels into the moving cloud.
                        let b = (k/row)*bgRow + k%row
                        let contrast = max(abs(Int(src[k])-Int(bg[b])-exposureShift),
                                           abs(Int(src[k+1])-Int(bg[b+1])-exposureShift),
                                           abs(Int(src[k+2])-Int(bg[b+2])-exposureShift))
                        guard contrast > 14 else { continue }
                        let noise = Double((x &* 73856093 ^ y &* 19349663) & 1023)/1024
                        let delay = 0.26*(1-Double(x)/1280) + Double(y)/3600 + noise*0.19
                        dots.append(.init(x: Double(x), y: Double(height-y), phase: noise*6.28, delay: delay,
                                          r: CGFloat(src[k+2])/255, g: CGFloat(src[k+1])/255, b: CGFloat(src[k])/255))
                    }
                }
            }
        }
    }

    // Both capture and test frames are BGRA. Keep the input locked until scaling is done.
    static func normalize(_ input: CVPixelBuffer, to output: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPixelFormatType(input) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(input,.readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(input,.readOnly) }
        guard CVPixelBufferLockBaseAddress(output,[]) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(output,[]) }
        let w = CVPixelBufferGetWidth(input), h = CVPixelBufferGetHeight(input)
        let dw = CVPixelBufferGetWidth(output), dh = CVPixelBufferGetHeight(output)
        let sw = min(w,h*dw/dh), sh = min(h,w*dh/dw)
        let stride = CVPixelBufferGetBytesPerRow(input)
        guard let src = CVPixelBufferGetBaseAddress(input), let dst = CVPixelBufferGetBaseAddress(output) else { return false }
        var a = vImage_Buffer(data: src.advanced(by: ((h-sh)/2)*stride+4*((w-sw)/2)),
                              height: UInt(sh),width: UInt(sw),rowBytes: stride)
        var b = vImage_Buffer(data: dst,height: UInt(dh),width: UInt(dw),rowBytes: CVPixelBufferGetBytesPerRow(output))
        if sw == dw && sh == dh { return vImageCopyBuffer(&a,&b,4,0) == kvImageNoError }
        return vImageScale_ARGB8888(&a,&b,nil,0) == kvImageNoError
    }

    // Estimate a single exposure offset from a sparse grid. Ignore large
    // changes (typically the subject) and require agreement across the frame.
    private static func sceneShift(_ src: UnsafePointer<UInt8>, _ row: Int,
                                   _ bg: UnsafePointer<UInt8>, _ bgRow: Int) -> Int {
        var bins = [Int](repeating:0,count:129)
        var n = 0
        for y in stride(from:8,to:Video.height,by:16) {
            for x in stride(from:8,to:Video.width,by:16) {
                let k = y*row+x*4, b = y*bgRow+x*4
                let d = (Int(src[k])-Int(bg[b]) + 2*(Int(src[k+1])-Int(bg[b+1]))
                         + Int(src[k+2])-Int(bg[b+2]))/4
                if abs(d) <= 64 { bins[64+d] += 1; n += 1 }
            }
        }
        guard n >= Video.width*Video.height/(16*16*5) else { return 0 }
        var cumulative = 0
        for i in bins.indices {
            cumulative += bins[i]
            if cumulative*2 >= n {
                let support = bins[max(0,i-8)...min(128,i+8)].reduce(0,+)
                return support*2 >= n ? i-64 : 0
            }
        }
        return 0
    }

    private func inwardSample(x: Int, y: Int, m: Int, mask: [UInt8]) -> (x: Int, y: Int, alpha: Int) {
        let w = Video.width, h = Video.height
        var best = m, px = x, py = y
        func sample(_ u: Int, _ v: Int) {
            let a = Int(mask[v*w+u])
            if a > best { best = a; px = u; py = v }
        }
        sample(max(0,x-6),y)
        sample(min(w-1,x+6),y)
        sample(x,max(0,y-6))
        sample(x,min(h-1,y+6))
        return (px,py,best)
    }

    // Suppress a narrow camera sharpening spike only where a dark object
    // meets the plate. Use current neighbors, never the trigger-frame mask.
    @inline(__always)
    private static func ridge(_ p: UnsafePointer<UInt8>, stride: Int, plate: Int) -> Int {
        let white = min(Int(p[0]),Int(p[1]),Int(p[2]))
        guard white > plate+15 else { return 0 }
        func excess(_ step: Int) -> Int {
            let a = Int(p[1-step]), b = Int(p[1+step])
            guard min(a,b) < plate-32 && abs(max(a,b)-plate) < 16 else { return 0 }
            return max(0,white-max(plate,a,b)-6)
        }
        let horizontal = excess(12)
        return horizontal > 0 ? horizontal : excess(3*stride)
    }

    func render(_ live: CVPixelBuffer, background: CVPixelBuffer, mode: Effect, amount t: Double, returning: Bool = false, overlays: Bool = true, to output: CVPixelBuffer) -> Bool {
        guard [live,background,output].allSatisfy({ CVPixelBufferGetWidth($0) == Video.width &&
            CVPixelBufferGetHeight($0) == Video.height && CVPixelBufferGetPixelFormatType($0) == kCVPixelFormatType_32BGRA }),
            CVPixelBufferLockBaseAddress(live,.readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(live,.readOnly) }
        let same = live === background
        if !same && CVPixelBufferLockBaseAddress(background,.readOnly) != kCVReturnSuccess { return false }
        defer { if !same { CVPixelBufferUnlockBaseAddress(background,.readOnly) } }
        guard CVPixelBufferLockBaseAddress(output,[]) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(output,[]) }
        guard let src = CVPixelBufferGetBaseAddress(live),
              let bg = CVPixelBufferGetBaseAddress(background), let dst = CVPixelBufferGetBaseAddress(output) else { return false }
        let row = CVPixelBufferGetBytesPerRow(live), baseRow = CVPixelBufferGetBytesPerRow(background)
        let outRow = CVPixelBufferGetBytesPerRow(output)
        let opacity: Double
        switch mode {
        case .fade: opacity = t
        case .teleport:
            opacity = 1 - SpeedLines.personOpacity(progress: returning ? 1-t : t, returning: returning)
        case .particles: opacity = dots.isEmpty ? t : t*6
        case .smoke: opacity = (t-0.12)*4.2
        }
        // Both inputs are already complete camera images. Using different
        // weights inside/outside a stale matte creates a visible cutout seam
        // even for a perfectly still subject when auto-exposure changes.
        let weight = Int(256 * max(0,min(1,opacity)))
        let liveWeight = 256-weight
        var correction = 0
        if mode == .teleport && exposureShift != 0 {
            // Follow the original person flicker but ease the global exposure
            // once, so a light wall doesn't flash in sync with each stroke.
            let u = returning ? (0.58-t)/0.36 : 1-t/0.38
            let v = min(1,max(0,u))
            let sceneWeight = Int(256*v*v*(3-2*v))
            correction = exposureShift * (sceneWeight-liveWeight)
        }
        let strength = mode == .teleport ? (returning && weight == 0 ? 0 : 256) : min(256,Int(t*2560))
        let shift = exposureShift
        for j in 0..<Video.height {
            let a = src.advanced(by: j*row).assumingMemoryBound(to: UInt8.self)
            let b = bg.advanced(by: j*baseRow).assumingMemoryBound(to: UInt8.self)
            let d = dst.advanced(by: j*outRow).assumingMemoryBound(to: UInt8.self)
            if liveWeight == 0 && correction == 0 { memcpy(d,b,Video.width*4); continue }
            if weight == 0 && strength == 0 && correction == 0 { memcpy(d,a,Video.width*4); continue }
            let checkRow = strength > 0 && j >= 3 && j < Video.height-3
            for i in 0..<Video.width {
                let k = i*4
                var offset = correction
                if checkRow, Int(a[k+1]) > Int(b[k+1])+shift+15, i >= 3, i < Video.width-3 {
                    let plate = max(Int(b[k]),Int(b[k+1]),Int(b[k+2])) + shift
                    let spike = Self.ridge(a+k,stride:row,plate:plate)
                    offset -= (spike*strength*liveWeight) >> 8
                }
                for c in 0...2 {
                    let v = (Int(a[k+c])*liveWeight + Int(b[k+c])*weight + offset) >> 8
                    d[k+c] = UInt8(clamping:v)
                }
                d[k+3] = 255
            }
        }
        if !overlays || mode == .fade || (t == 0 && mode != .teleport) { return true }
        guard let ctx = CGContext(data: dst,width: Video.width,height: Video.height,
            bitsPerComponent: 8,bytesPerRow: outRow,space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
        let x = center.x, y = center.y
        switch mode {
        case .particles:
            ctx.setShouldAntialias(false)
            for dot in dots {
                let p = max(0,(t-dot.delay)/(1-dot.delay))
                let dx = (0.3*p+1.45*p*p)*(325+dot.phase*80)
                let dy = p*(sin(dot.phase+5*p)*40 + 110*cos(dot.phase)+60)
                ctx.setFillColor(red: dot.r,green: dot.g,blue: dot.b,alpha: min(1,t*6)*(1-p*p))
                ctx.fill(CGRect(x: dot.x+dx-2.5,y: dot.y+dy-2.5,width: 5,height: 5))
            }
        case .teleport:
            lines.draw(ctx,amount:t,returning:returning)
        case .smoke:
            if let log = Self.log, t > 0.19 {
                let p = min(1,(t-0.19)/0.76)
                let size = span*0.84
                let location = max(size*0.34, y) - max(0,y-size*0.34)*p*p
                ctx.saveGState()
                ctx.translateBy(x: x,y: location)
                ctx.rotate(by: -0.63*p)
                ctx.setAlpha(min(1,p*6))
                let h = size*Double(log.height)/Double(log.width)
                ctx.draw(log,in: CGRect(x: -size/2,y: -h/2,width: size,height: h))
                ctx.restoreGState()
            }
            let a = min(1,t*5)*max(0,1-t*t*1.8)
            for i in 0..<48 where a > 0 {
                let q = Double(i)*2.4, rad = span*(0.14+0.08*sin(q*3)+0.19*t)
                let radius = (0.2+t)*span*(0.25+0.65*Double(i%8)/8)
                let px = x + cos(q)*radius, py = y + sin(q)*radius + 140*t
                let c = 0.82+sin(q*4)*0.12
                ctx.setFillColor(red: c,green: c+0.02,blue: c+0.03,alpha: 0.8*a)
                ctx.fillEllipse(in: CGRect(x: px-rad,y: py-rad,width: rad*2,height: rad*2))
            }
        case .fade: break
        }
        ctx.flush()
        return true
    }
}

// Port of render_goku_teleport. Coordinates are top-down, like the source mask.
struct SpeedLines {
    struct Stroke {
        let x, y1, y2, width: Int
        let light: Bool
        let alpha: Double
    }
    private struct Column {
        var top = 0, bottom = 0, count = 0
    }
    private var columns = [Column]()
    private var left = 0, boxWidth = 0, imageHeight = 0

    // NumPy's seeded sequence, generated offline by Tools/generate_strokes.py.
    private static let maxLines = 170
    private static let draws: [Double] = {
        guard let url = Bundle.main.url(forResource: "teleport", withExtension: "bin"),
              let data = try? Data(contentsOf: url),
              data.count == 32 * maxLines * 4 * MemoryLayout<Double>.stride else { return [] }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Double.self)) }
    }()

    init() {}
    init(mask: [UInt8], width: Int, height: Int) {
        guard width > 0, height > 0, mask.count == width*height else { return }
        var x0 = width, x1 = -1, y0 = height, y1 = -1
        for y in 0..<height {
            for x in 0..<width where mask[y*width+x] >= 64 {
                x0 = min(x0,x); x1 = max(x1,x)
                y0 = min(y0,y); y1 = max(y1,y)
            }
        }
        guard x1-x0 >= 7, y1-y0 >= 7 else { return }
        left = x0
        boxWidth = x1-x0+1
        imageHeight = height
        columns = Array(repeating: Column(), count: width)
        for y in y0...y1 {
            for x in x0...x1 where mask[y*width+x] > 51 {
                if columns[x].count == 0 { columns[x].top = y }
                columns[x].bottom = y
                columns[x].count += 1
            }
        }
        for x in x0...x1 where columns[x].count < 4 {
            columns[x].top = y0 + (y1-y0+1)/10
            columns[x].bottom = y0 + (y1-y0+1)*9/10
        }
    }

    static func personOpacity(progress p: Double, returning: Bool) -> Double {
        let even = Int(p*32) % 2 == 0
        if returning {
            if p < 0.42 { return 0 }
            if p < 0.78 { return even ? 0.95 : 0.30 }
            return 1
        }
        return p < 0.38 ? (even ? 0.92 : 0.25) * (1 - p/0.38*0.45) : 0
    }

    func strokes(amount: Double, returning: Bool) -> [Stroke] {
        let p = returning ? 1-amount : amount
        guard p >= 0, p < 1, boxWidth > 0, !Self.draws.isEmpty else { return [] }
        let peak = returning ? 0.42 : 0.38
        let intensity = p <= peak ? max(0.15,p/peak) : 1-(p-peak)/(1-peak)
        guard intensity > 0.02 else { return [] }
        let spread = returning ? 0.35+0.65*min(1,p/peak) : 1-max(0,(p-peak)*0.85)
        let cx = Double(left) + Double(boxWidth)*0.5
        let halfWidth = Double(boxWidth)*0.52*spread
        // Undo roundoff from 1 - (1 - progress) at exact tick boundaries.
        let tick = min(31,Int(p*Effect.teleport.duration*60 + 1e-9))
        let count = min(Self.maxLines, max(14,Int(Double(boxWidth)/7.5*intensity)))
        var strokes = [Stroke]()
        strokes.reserveCapacity(count)
        for i in 0..<count {
            let k = (tick*Self.maxLines+i)*4
            let relative = min(1,max(-1,Self.draws[k]))
            let x = max(left,min(left+boxWidth-1,Int(cx+relative*halfWidth)))
            let col = columns[x]
            let span = Double(max(12,col.bottom-col.top))
            let length = Int(span*Self.draws[k+1]*(0.45+0.55*intensity))
            let low = Double(col.top)-span*0.08
            let high = max(Double(col.top),Double(col.bottom-length)+span*0.08)
            let start = Int(low+(high-low)*Self.draws[k+2])
            let y1 = max(0,start), y2 = min(imageHeight-1,start+length)
            guard y2 > y1+2 else { continue }
            let light = i%3 == 0
            let width = Self.draws[k+3] < (light ? 0.70 : 0.55) ? 1 : 2
            strokes.append(Stroke(x:x,y1:y1,y2:y2,width:width,light:light,alpha:intensity*0.92))
        }
        return strokes
    }

    func draw(_ ctx: CGContext, amount: Double, returning: Bool) {
        let segments = strokes(amount:amount,returning:returning)
        guard let first = segments.first else { return }
        // Blend the complete overlay once, including intersections.
        ctx.saveGState()
        ctx.setAlpha(first.alpha)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setLineCap(.round)
        for s in segments {
            if s.light { ctx.setStrokeColor(red:1,green:252/255,blue:245/255,alpha:1) }
            else { ctx.setStrokeColor(red:24/255,green:20/255,blue:18/255,alpha:1) }
            // Match the raster footprint of OpenCV LINE_AA at thickness 1 and 2.
            ctx.setLineWidth(s.width == 1 ? 1.3 : 3)
            ctx.move(to:CGPoint(x:Double(s.x)+0.5,y:Double(imageHeight-s.y1)-0.5))
            ctx.addLine(to:CGPoint(x:Double(s.x)+0.5,y:Double(imageHeight-s.y2)-0.5))
            ctx.strokePath()
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}
