//
//  MatrixRenderer.swift
//  3D Matrix Code
//
//  Simulation + Metal draw. Streams are advanced on the CPU (a few thousand
//  structs), everything per-glyph happens on the GPU.
//

import Foundation
import Metal
import QuartzCore
import CoreGraphics
import simd

// MARK: - GPU-facing structures (must match Shaders.metal byte for byte)

struct GPUUniforms {
    var proj:       simd_float4x4
    var view:       simd_float4x4
    var codeColor:  SIMD4<Float>
    var highlight:  SIMD4<Float>
    var params0:    SIMD4<Float>   // time, glyphSize, spacing, cycleRate
    var params1:    SIMD4<Float>   // gridCols, gridRows, glyphCount, fogFar
    var params2:    SIMD4<Float>   // exposure, maxTrail, nearFadeA, nearFadeB
}

struct GPUStream {
    var x: Float = 0, y: Float = 0, z: Float = 0
    var seed: Float = 0
    var len: Float = 0
    var intensity: Float = 0
    var cycleBias: Float = 0
    var pad: Float = 0
}

struct CompositeArgs {
    var background: SIMD4<Float>
    var amount:     SIMD4<Float>
}

// MARK: - Small math helpers (hand-rolled to avoid any simd API drift)

struct Quat {
    var x: Float, y: Float, z: Float, w: Float
    static let identity = Quat(x: 0, y: 0, z: 0, w: 1)

    static func fromEuler(pitch: Float, yaw: Float, roll: Float) -> Quat {
        let cr = cos(roll  * 0.5), sr = sin(roll  * 0.5)
        let cp = cos(pitch * 0.5), sp = sin(pitch * 0.5)
        let cy = cos(yaw   * 0.5), sy = sin(yaw   * 0.5)
        return Quat(x: sp * cy * cr - cp * sy * sr,
                    y: cp * sy * cr + sp * cy * sr,
                    z: cp * cy * sr - sp * sy * cr,
                    w: cp * cy * cr + sp * sy * sr)
    }

    static func mul(_ a: Quat, _ b: Quat) -> Quat {
        Quat(x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
             y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
             z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
             w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z)
    }

    static func axisY(_ angle: Float) -> Quat {
        Quat(x: 0, y: sin(angle * 0.5), z: 0, w: cos(angle * 0.5))
    }

    static func axisZ(_ angle: Float) -> Quat {
        Quat(x: 0, y: 0, z: sin(angle * 0.5), w: cos(angle * 0.5))
    }

    static func slerp(_ a: Quat, _ b: Quat, _ t: Float) -> Quat {
        var d = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w
        var bb = b
        if d < 0 { d = -d; bb = Quat(x: -b.x, y: -b.y, z: -b.z, w: -b.w) }
        if d > 0.9995 {
            var r = Quat(x: a.x + (bb.x - a.x) * t,
                         y: a.y + (bb.y - a.y) * t,
                         z: a.z + (bb.z - a.z) * t,
                         w: a.w + (bb.w - a.w) * t)
            let l = sqrt(r.x * r.x + r.y * r.y + r.z * r.z + r.w * r.w)
            if l > 0 { r = Quat(x: r.x / l, y: r.y / l, z: r.z / l, w: r.w / l) }
            return r
        }
        let th = acos(d), st = sin(th)
        let wa = sin((1 - t) * th) / st, wb = sin(t * th) / st
        return Quat(x: a.x * wa + bb.x * wb,
                    y: a.y * wa + bb.y * wb,
                    z: a.z * wa + bb.z * wb,
                    w: a.w * wa + bb.w * wb)
    }

    var matrix: simd_float4x4 {
        simd_float4x4(columns: (
            SIMD4<Float>(1 - 2 * (y*y + z*z), 2 * (x*y + z*w),     2 * (x*z - y*w),     0),
            SIMD4<Float>(2 * (x*y - z*w),     1 - 2 * (x*x + z*z), 2 * (y*z + x*w),     0),
            SIMD4<Float>(2 * (x*z + y*w),     2 * (y*z - x*w),     1 - 2 * (x*x + y*y), 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
    }
}

/// Metal clip space wants z in [0, 1], unlike OpenGL's [-1, 1]. Using an
/// OpenGL-style matrix here would silently clip away half the scene.
func metalPerspective(fovyRadians: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
    let f  = 1 / tan(fovyRadians * 0.5)
    let zr = far / (near - far)
    return simd_float4x4(columns: (
        SIMD4<Float>(f / max(aspect, 0.0001), 0, 0,  0),
        SIMD4<Float>(0, f, 0,  0),
        SIMD4<Float>(0, 0, zr, -1),
        SIMD4<Float>(0, 0, zr * near, 0)
    ))
}

// MARK: - Bullet time

/// Time nearly stops for the code while the camera keeps moving — and arcs,
/// hard. The contrast between the two clocks is the whole effect, so the
/// simulation runs on a dilated dt while the camera runs on real dt and picks
/// up an extra yaw/roll sweep on top of the usual slow tumble.
struct BulletTime {
    var scale: Float = 1     // multiplier on the simulation clock
    var yaw:   Float = 0
    var roll:  Float = 0
    var dolly: Float = 0     // extra forward velocity
    var gain:  Float = 1     // exposure lift through the freeze

    static let idle = BulletTime()
}

private func clamp01(_ x: Float) -> Float { min(max(x, 0), 1) }
private func smoothstep01(_ x: Float) -> Float { let c = clamp01(x); return c * c * (3 - 2 * c) }
private func smootherstep01(_ x: Float) -> Float {
    let c = clamp01(x); return c * c * c * (c * (c * 6 - 15) + 10)
}

/// Fast drop into the freeze, long hold, slower release back to speed.
private func dilationEnvelope(_ x: Float) -> Float {
    let inT: Float = 0.09, outT: Float = 0.30
    if x < inT      { return smoothstep01(x / inT) }
    if x > 1 - outT { return smoothstep01((1 - x) / outT) }
    return 1
}

// MARK: - Simulation state

private struct Stream {
    var x: Float = 0, y: Float = 0, z: Float = 0
    var seed: Float = 0
    var len: Float = 0
    var speed: Float = 1
    var intensity: Float = 1
    var cycleBias: Float = 0
    var swayAmp: Float = 0
    var swayFreq: Float = 0.2
    var swayPhase: Float = 0
}

// MARK: - Renderer

final class MatrixRenderer {

    private let device: MTLDevice
    private let queue: MTLCommandQueue

    private var glyphPipeline: MTLRenderPipelineState!
    private var brightPipeline: MTLRenderPipelineState!
    private var blurPipeline: MTLRenderPipelineState!
    private var compositePipeline: MTLRenderPipelineState!

    private var atlas: MTLTexture!
    private var sceneTexture: MTLTexture?
    private var bloomA: MTLTexture?
    private var bloomB: MTLTexture?

    private static let bufferCount = 3
    private var streamBuffers: [MTLBuffer] = []
    private var uniformBuffers: [MTLBuffer] = []
    private var frameIndex = 0
    private let inFlight = DispatchSemaphore(value: MatrixRenderer.bufferCount)

    private var streams: [Stream] = []
    private var maxStreams = 0
    private var maxTrail = 32

    private var rotQ = Quat.identity
    private var rotTarget = Quat.identity
    private var rotT: Float = 1
    private var rotDur: Float = 1
    private var rotToUpright = false

    private var fwdVel: Float = 0
    private var fwdTarget: Float = 0
    private var fwdTimer: Float = 0

    private var btActive = false
    private var btTimer: Float = Float.random(in: 18...35)
    private var btT: Float = 0
    private var btDur: Float = 5.5
    private var btYawAmt: Float = 0
    private var btRollAmt: Float = 0
    private var lastBT = BulletTime.idle

    private var time: Double = 0
    private var lastStamp: CFTimeInterval = 0

    // Self-tuning render budget. 1.0 = the user's full requested density;
    // eased down when sustained frame time runs long (thermal throttling,
    // a low-power Mac driving a 5K/6K display, several displays at once in
    // the live-wallpaper app) and eased back up as headroom returns. Never
    // exceeds what the user asked for in Settings.
    private(set) var qualityScale: Float = 1.0
    private var qualityEMA: Float = 0
    private var qualityHoldTimer: Float = 0
    private let qualityTargetFrame: Float = 1.0 / 60.0

    private var width: Float = 1920
    private var height: Float = 1080

    var settings = Settings()
    let isPreview: Bool

    private var cachedCode: (Float, Float, Float) = (0.13, 1.0, 0.37)
    private var cachedHead: (Float, Float, Float) = (0.85, 1.0, 0.89)
    private var cachedBG:   (Float, Float, Float) = (0, 0, 0)

    private let zNearRecycle: Float = -6
    private let zFar: Float = -160
    private let margin: Float = 1.08

    // ------------------------------------------------------------ setup

    init?(device: MTLDevice, isPreview: Bool) {
        self.device = device
        self.isPreview = isPreview
        guard let q = device.makeCommandQueue() else { return nil }
        self.queue = q

        guard buildPipelines() else { return nil }
        guard let a = GlyphAtlas.makeTexture(device: device, commandQueue: q) else { return nil }
        self.atlas = a

        // Room for the largest density the settings sheet allows.
        maxStreams = 3200
        maxTrail = 48
        for _ in 0..<MatrixRenderer.bufferCount {
            guard let sb = device.makeBuffer(length: MemoryLayout<GPUStream>.stride * maxStreams,
                                             options: .storageModeShared),
                  let ub = device.makeBuffer(length: MemoryLayout<GPUUniforms>.stride,
                                             options: .storageModeShared)
            else { return nil }
            streamBuffers.append(sb)
            uniformBuffers.append(ub)
        }

        reloadSettings()
    }

    /// Two ways in, so the build never depends on having Xcode installed:
    ///
    ///  1. A precompiled `default.metallib`, if `build.sh` found Xcode's
    ///     offline `metal` compiler (Command Line Tools alone don't ship it).
    ///  2. Otherwise compile `Shaders.metal` from the bundle at launch. The
    ///     Metal shader compiler is part of macOS itself, so this needs no
    ///     developer tools at all. It costs a few hundred milliseconds once,
    ///     which nobody notices on a screen saver.
    private func makeLibrary() -> MTLLibrary? {
        // Bundle(for:) resolves to wherever THIS class's own code lives, so
        // this works unmodified whether MatrixRenderer is loaded inside the
        // .saver bundle or linked directly into the live-wallpaper app.
        let bundle = Bundle(for: MatrixRenderer.self)

        if bundle.url(forResource: "default", withExtension: "metallib") != nil,
           let lib = try? device.makeDefaultLibrary(bundle: bundle) {
            return lib
        }

        guard let url = bundle.url(forResource: "Shaders", withExtension: "metal"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            NSLog("3D Matrix Code: no default.metallib and no Shaders.metal in the bundle")
            return nil
        }

        do {
            return try device.makeLibrary(source: source, options: MTLCompileOptions())
        } catch {
            NSLog("3D Matrix Code: runtime shader compile failed — %@",
                  error.localizedDescription)
            return nil
        }
    }

    private func buildPipelines() -> Bool {
        guard let library = makeLibrary() else { return false }

        func make(_ vertexName: String, _ fragmentName: String,
                  pixelFormat: MTLPixelFormat, blending: Bool) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction   = library.makeFunction(name: vertexName)
            d.fragmentFunction = library.makeFunction(name: fragmentName)
            d.colorAttachments[0].pixelFormat = pixelFormat
            if blending {
                d.colorAttachments[0].isBlendingEnabled = true
                d.colorAttachments[0].rgbBlendOperation = .add
                d.colorAttachments[0].alphaBlendOperation = .add
                d.colorAttachments[0].sourceRGBBlendFactor = .one
                d.colorAttachments[0].destinationRGBBlendFactor = .one
                d.colorAttachments[0].sourceAlphaBlendFactor = .one
                d.colorAttachments[0].destinationAlphaBlendFactor = .one
            }
            return try? device.makeRenderPipelineState(descriptor: d)
        }

        glyphPipeline     = make("glyph_vertex", "glyph_fragment", pixelFormat: .rgba16Float, blending: true)
        brightPipeline    = make("post_vertex",  "bright_fragment", pixelFormat: .rgba16Float, blending: false)
        blurPipeline      = make("post_vertex",  "blur_fragment", pixelFormat: .rgba16Float, blending: false)
        compositePipeline = make("post_vertex",  "composite_fragment", pixelFormat: .bgra8Unorm, blending: false)

        if glyphPipeline == nil || brightPipeline == nil
            || blurPipeline == nil || compositePipeline == nil {
            NSLog("3D Matrix Code: failed to build one or more render pipelines")
            return false
        }
        return true
    }

    // ------------------------------------------------------- simulation

    func reloadSettings() {
        settings = Settings.load()
        // Cache the sRGB conversions: doing them per-frame would put three
        // NSColor round-trips on the render path 60 times a second.
        cachedCode = settings.codeColor.rgbTriple
        cachedHead = settings.headColor.rgbTriple
        cachedBG   = settings.bgColor.rgbTriple
        rebuildStreams()
    }

    private var densityForMode: Int {
        // The System Settings preview is a thumbnail — a full field there is
        // wasted work and looks like mush.
        let base = Int(settings.density.rounded())
        if isPreview { return max(120, base / 4) }
        return min(Int(Float(base) * qualityScale), maxStreams)
    }

    /// Called once a frame with the just-measured frame time. Runs a slow
    /// exponential average rather than reacting to single-frame spikes (a
    /// dropped frame from window-server churn shouldn't itself trigger a
    /// density cut), then re-evaluates the quality tier on a ~1.5s hold so
    /// a change has time to actually move the average before the next one.
    private func updateQualityScale(dt: Float) {
        guard !isPreview else { return }
        qualityEMA = qualityEMA == 0 ? dt : qualityEMA * 0.92 + dt * 0.08
        qualityHoldTimer += dt
        guard qualityHoldTimer > 1.5 else { return }
        qualityHoldTimer = 0

        let over = qualityEMA / qualityTargetFrame
        var newScale = qualityScale
        if over > 1.30 {
            newScale = max(0.30, qualityScale - 0.15)
        } else if over < 0.85 {
            newScale = min(1.0, qualityScale + 0.08)
        }
        guard newScale != qualityScale else { return }
        qualityScale = newScale
        rebuildStreams()
    }

    /// Rolling the field swings its wide horizontal extent into the vertical
    /// axis: a 16:9 screen rolled 64 degrees needs 2.04x the vertical reach it
    /// needs upright, and an ultrawide needs 2.59x. Sizing the spawn region to
    /// the screen rectangle therefore leaves black bands at the top and bottom
    /// the moment the code tilts — worse the wider the display. The
    /// circumscribed radius covers every possible roll angle.
    private func extent(at z: Float) -> (Float, Float) {
        let th = tan(Float(settings.fov) * .pi / 360) * abs(z)
        let a = th * (width / max(height, 1))
        let b = th
        if settings.rotations || settings.bulletTime {
            let r = (a * a + b * b).squareRoot() * margin
            return (r, r)
        }
        return (a * 1.15, b * 1.15)
    }

    private func rand(_ a: Float, _ b: Float) -> Float {
        a + Float.random(in: 0...1) * (b - a)
    }

    private func makeStream(atFar: Bool) -> Stream {
        let z = atFar ? rand(zFar, zFar * 0.55) : rand(zFar, zNearRecycle)
        let (ew, eh) = extent(at: z)
        var s = Stream()
        s.x = rand(-ew, ew)
        s.y = rand(-eh, eh)
        s.z = z
        s.seed = Float(Int.random(in: 0..<1_048_576))
        s.len = Float(max(4, Int(Float(maxTrail) * rand(0.45, 1.0))))
        s.speed = rand(0.55, 1.55)
        s.intensity = rand(0.55, 1.0)
        s.cycleBias = rand(-0.8, 2.2)
        s.swayAmp = rand(0, 5)
        s.swayFreq = rand(0.08, 0.42)
        s.swayPhase = rand(0, 2 * .pi)
        return s
    }

    private func rebuildStreams() {
        maxTrail = max(8, min(48, Int(settings.trail.rounded())))
        let n = densityForMode
        if streams.count < n {
            for _ in streams.count..<n { streams.append(makeStream(atFar: false)) }
        } else if streams.count > n {
            streams.removeLast(streams.count - n)
        }
        for i in streams.indices {
            streams[i].len = min(streams[i].len, Float(maxTrail))
        }
    }

    private func reseed(_ s: inout Stream, at z: Float) {
        let (ew, eh) = extent(at: z)
        s.z = z
        s.x = rand(-ew, ew)
        s.y = rand(-eh, eh)
        s.len = Float(max(4, Int(Float(maxTrail) * rand(0.45, 1.0))))
        s.seed = Float(Int.random(in: 0..<1_048_576))
    }

    private func updateBulletTime(_ dt: Float) -> BulletTime {
        guard settings.bulletTime else { btActive = false; return .idle }

        if !btActive {
            btTimer -= dt
            if btTimer > 0 { return .idle }
            btActive = true
            btT = 0
            btDur = rand(4.5, 7.0)
            let dir: Float = Float.random(in: 0...1) < 0.5 ? -1 : 1
            btYawAmt = dir * rand(1.0, 2.2)
            btRollAmt = rand(-0.55, 0.55)
            return .idle
        }

        btT += dt / btDur
        if btT >= 1 {
            btActive = false
            btTimer = max(12, Float(settings.bulletFreq) * rand(0.6, 1.4))
            return .idle
        }

        let env   = dilationEnvelope(btT)
        let sweep = smootherstep01(btT)
        return BulletTime(scale: 1 + (0.045 - 1) * env,
                          yaw:   btYawAmt * sweep,
                          roll:  btRollAmt * sweep,
                          dolly: sin(.pi * btT) * 16,
                          gain:  1 + 0.18 * env)
    }

    private func advance(dt: Float) {
        // Two clocks: the code runs on dilated time, the camera on real time.
        let bt = updateBulletTime(dt)
        lastBT = bt
        let simDt = dt * bt.scale
        time += Double(simDt)

        // --- world rotation -------------------------------------------
        if settings.rotations {
            rotT += dt / max(rotDur, 0.001)
            if rotT >= 1 {
                rotQ = rotTarget
                // Alternate tilt / upright so the field keeps passing back
                // through level, the way the Reloaded trailer tumbles.
                rotToUpright.toggle()
                rotTarget = rotToUpright
                    ? .identity
                    : Quat.fromEuler(pitch: rand(-0.22, 0.22) * Float(settings.rotAmount),
                                     yaw:   rand(-0.22, 0.22) * Float(settings.rotAmount),
                                     roll:  rand(-.pi, .pi)   * Float(settings.rotAmount))
                rotDur = rotToUpright ? rand(7, 13) : rand(8, 16)
                rotT = 0
            }
        }

        // --- forward / back travel ------------------------------------
        if settings.moveFwd {
            if settings.randomFwd {
                fwdTimer -= dt
                if fwdTimer <= 0 {
                    let mag = abs(Float(settings.fwdSpeed))
                    fwdTarget = rand(-1, 1) * (mag > 0.01 ? mag : 12)
                    fwdTimer = rand(4, 11)
                }
            } else {
                fwdTarget = Float(settings.fwdSpeed)
            }
        } else {
            fwdTarget = 0
        }
        fwdVel += (fwdTarget - fwdVel) * min(1, dt * 0.7)

        // --- streams ---------------------------------------------------
        let spacing = Float(settings.glyphSize) * 1.06
        let fall = Float(settings.fallSpeed)

        for i in streams.indices {
            streams[i].y -= fall * streams[i].speed * simDt      // code: dilated clock
            streams[i].z += (fwdVel + bt.dolly) * dt             // camera: real clock

            let (ew, eh) = extent(at: streams[i].z)

            if streams[i].z > zNearRecycle {
                reseed(&streams[i], at: zFar + rand(0, 25))
            } else if streams[i].z < zFar {
                reseed(&streams[i], at: zNearRecycle - rand(0, 25))
            } else if abs(streams[i].x) > ew * 1.6 || streams[i].y > eh * 2.2 {
                // Drifted out of the frustum as it approached — send it back
                // to whichever end the camera is travelling away from.
                reseed(&streams[i], at: fwdVel >= 0 ? zFar + rand(0, 30)
                                                    : zNearRecycle - rand(0, 30))
            } else if streams[i].y < -eh - streams[i].len * spacing {
                streams[i].y = eh * rand(1.02, 1.22)
                streams[i].x = rand(-ew, ew)
                streams[i].len = Float(max(4, Int(Float(maxTrail) * rand(0.45, 1.0))))
                streams[i].seed = Float(Int.random(in: 0..<1_048_576))
            }
        }
    }

    // ------------------------------------------------------------ draw

    func resize(width: Float, height: Float) {
        guard width > 0, height > 0 else { return }
        if abs(width - self.width) < 0.5 && abs(height - self.height) < 0.5
            && sceneTexture != nil { return }
        self.width = width
        self.height = height
        makeTargets(Int(width), Int(height))
    }

    private func makeTargets(_ w: Int, _ h: Int) {
        guard w > 0, h > 0 else { return }
        func target(_ tw: Int, _ th: Int, _ fmt: MTLPixelFormat) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: fmt, width: max(tw, 1), height: max(th, 1), mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        sceneTexture = target(w, h, .rgba16Float)
        bloomA = target(w / 2, h / 2, .rgba16Float)
        bloomB = target(w / 2, h / 2, .rgba16Float)
    }

    func draw(in drawable: CAMetalDrawable, drawableSize: CGSize) {
        resize(width: Float(drawableSize.width), height: Float(drawableSize.height))
        guard let scene = sceneTexture, let bA = bloomA, let bB = bloomB else { return }

        let now = CACurrentMediaTime()
        var dt: Float = lastStamp == 0 ? 1.0 / 60.0 : Float(now - lastStamp)
        lastStamp = now
        if dt > 0.1 { dt = 0.1 }          // don't lurch after a stall
        if dt <= 0  { dt = 1.0 / 60.0 }
        updateQualityScale(dt: dt)
        advance(dt: dt)

        inFlight.wait()
        frameIndex = (frameIndex + 1) % MatrixRenderer.bufferCount
        let sBuf = streamBuffers[frameIndex]
        let uBuf = uniformBuffers[frameIndex]

        // --- upload stream state ---
        let n = streams.count
        let sp = sBuf.contents().bindMemory(to: GPUStream.self, capacity: maxStreams)
        for i in 0..<n {
            let s = streams[i]
            let sway: Float = settings.sway
                ? Float(sin(time * Double(s.swayFreq) * 2.0 + Double(s.swayPhase))) * s.swayAmp
                : 0
            sp[i] = GPUStream(x: s.x + sway, y: s.y, z: s.z, seed: s.seed,
                              len: s.len, intensity: s.intensity,
                              cycleBias: s.cycleBias, pad: 0)
        }

        // --- uniforms ---
        let smooth = settings.rotations ? (rotT * rotT * (3 - 2 * rotT)) : 0
        var q = settings.rotations
            ? Quat.slerp(rotQ, rotTarget, min(max(smooth, 0), 1))
            : Quat.identity

        // The bullet-time orbit rides on top of the slow tumble.
        if lastBT.yaw != 0 || lastBT.roll != 0 {
            q = Quat.mul(Quat.mul(Quat.axisY(lastBT.yaw), Quat.axisZ(lastBT.roll)), q)
        }
        let proj = metalPerspective(fovyRadians: Float(settings.fov) * .pi / 180,
                                    aspect: width / max(height, 1),
                                    near: 0.5, far: 400)
        let code = cachedCode
        let head = cachedHead
        let bg   = cachedBG
        let spacing = Float(settings.glyphSize) * 1.06

        var u = GPUUniforms(
            proj: proj,
            view: q.matrix,
            codeColor: SIMD4<Float>(code.0, code.1, code.2, 1),
            highlight: SIMD4<Float>(head.0, head.1, head.2, 1),
            // Wrapped: the shader clock only drives glyph cycling, via
            // `step = floor(time * rate + ...)` in Shaders.metal. float32 stays
            // exact for integers up to 2^24 (~16.78M); with rate capped at
            // cycleRate(14) + cycleBias(2.2) ≈ 16.2, that's ~12 days of runtime
            // before `step` would lose precision. Wrap well inside that margin —
            // every wrap re-randomizes every glyph's character and flicker at
            // once (same shared clock, same hash), which reads as a visible
            // full-screen "reset", so the period needs to comfortably outlast
            // any real viewing session, not just avoid precision loss.
            params0: SIMD4<Float>(Float(time.truncatingRemainder(dividingBy: 604_800)),
                                  Float(settings.glyphSize), spacing,
                                  Float(settings.cycleRate)),
            params1: SIMD4<Float>(Float(GlyphAtlas.columns), Float(GlyphAtlas.rows),
                                  Float(GlyphAtlas.glyphs.count), Float(settings.fogDist)),
            params2: SIMD4<Float>(Float(settings.exposure) * lastBT.gain,
                                  Float(maxTrail), 7.0, 21.0)
        )
        memcpy(uBuf.contents(), &u, MemoryLayout<GPUUniforms>.size)

        guard let cb = queue.makeCommandBuffer() else { inFlight.signal(); return }
        let sem = inFlight
        cb.addCompletedHandler { _ in sem.signal() }

        // --- pass 1: glyphs, additively blended (no depth sort needed) ---
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = scene
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        if let e = cb.makeRenderCommandEncoder(descriptor: rp) {
            e.setRenderPipelineState(glyphPipeline)
            e.setVertexBuffer(uBuf, offset: 0, index: 0)
            e.setVertexBuffer(sBuf, offset: 0, index: 1)
            e.setFragmentBuffer(uBuf, offset: 0, index: 0)
            e.setFragmentTexture(atlas, index: 0)
            if n > 0 {
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                 instanceCount: n * maxTrail)
            }
            e.endEncoding()
        }

        // --- pass 2: bloom ---
        // Bloom's two-pass separable blur is the single most expensive part
        // of the frame relative to what it buys visually, so it's the first
        // thing the quality scaler gives up, below the density cuts.
        let wantBloom = settings.bloom > 0.001 && !isPreview && qualityScale > 0.45
        func post(_ pipeline: MTLRenderPipelineState, into target: MTLTexture,
                  textures: [MTLTexture], bytes: UnsafeRawPointer?, length: Int) {
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = target
            d.colorAttachments[0].loadAction = .clear
            d.colorAttachments[0].storeAction = .store
            d.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
            guard let e = cb.makeRenderCommandEncoder(descriptor: d) else { return }
            e.setRenderPipelineState(pipeline)
            for (i, t) in textures.enumerated() { e.setFragmentTexture(t, index: i) }
            if let b = bytes, length > 0 { e.setFragmentBytes(b, length: length, index: 0) }
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }

        if wantBloom {
            var threshold: Float = 0.30
            post(brightPipeline, into: bA, textures: [scene], bytes: &threshold,
                 length: MemoryLayout<Float>.size)
            let tw = Float(max(bA.width, 1)), th = Float(max(bA.height, 1))
            for _ in 0..<2 {
                var dirH = SIMD2<Float>(1 / tw, 0)
                post(blurPipeline, into: bB, textures: [bA], bytes: &dirH,
                     length: MemoryLayout<SIMD2<Float>>.size)
                var dirV = SIMD2<Float>(0, 1 / th)
                post(blurPipeline, into: bA, textures: [bB], bytes: &dirV,
                     length: MemoryLayout<SIMD2<Float>>.size)
            }
        }

        // --- pass 3: composite to the drawable ---
        let fp = MTLRenderPassDescriptor()
        fp.colorAttachments[0].texture = drawable.texture
        fp.colorAttachments[0].loadAction = .clear
        fp.colorAttachments[0].storeAction = .store
        fp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        if let e = cb.makeRenderCommandEncoder(descriptor: fp) {
            e.setRenderPipelineState(compositePipeline)
            e.setFragmentTexture(scene, index: 0)
            e.setFragmentTexture(bA, index: 1)
            var args = CompositeArgs(
                background: SIMD4<Float>(bg.0, bg.1, bg.2, 1),
                amount: SIMD4<Float>(wantBloom ? Float(settings.bloom) : 0, 0, 0, 0))
            e.setFragmentBytes(&args, length: MemoryLayout<CompositeArgs>.size, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }

        cb.present(drawable)
        cb.commit()
    }
}
