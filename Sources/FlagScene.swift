import AppKit
import Metal
import simd

/// Draws the cloth and the sky on the GPU: a shadow pass from the sun,
/// then the picture with 4x antialiasing.
final class FlagScene {
    static let pixelFormat = MTLPixelFormat.bgra8Unorm_srgb
    private static let depthFormat = MTLPixelFormat.depth32Float
    private static let samples = 4
    private static let shadowSize = 2048
    private static let detail = 4 // drawn quads per simulated one, each way
    private static let framesInFlight = 3

    private struct Uniforms {
        var view: simd_float4x4
        var light: simd_float4x4
        var eye: SIMD4<Float>
        var sun: SIMD4<Float>
        var target: SIMD4<Float> // width, height, time, dark
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let sky: MTLRenderPipelineState
    private let cloth: MTLRenderPipelineState
    private let clothShadow: MTLRenderPipelineState
    private let depthOn: MTLDepthStencilState
    private let depthOff: MTLDepthStencilState
    private let flag: MTLTexture
    private let shadow: MTLTexture
    private let indices: MTLBuffer
    private let points: [MTLBuffer]
    private let free = DispatchSemaphore(value: framesInFlight)
    private var frame = 0
    private var colour: MTLTexture?
    private var depth: MTLTexture?

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do {
            // Compiled at run time, so the build needs no Metal toolchain.
            let library = try device.makeLibrary(source: Self.shader, options: nil)
            func pipeline(_ vertex: String, _ fragment: String?) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: vertex)
                d.depthAttachmentPixelFormat = Self.depthFormat
                if let fragment {
                    d.fragmentFunction = library.makeFunction(name: fragment)
                    d.colorAttachments[0].pixelFormat = Self.pixelFormat
                    d.rasterSampleCount = Self.samples
                }
                return try device.makeRenderPipelineState(descriptor: d)
            }
            sky = try pipeline("skyCorner", "skyColour")
            cloth = try pipeline("clothPoint", "clothColour")
            clothShadow = try pipeline("clothShadow", nil)
        } catch {
            NSLog("Zenda: cannot set up Metal: %@", String(describing: error))
            return nil
        }

        let test = MTLDepthStencilDescriptor()
        test.depthCompareFunction = .less
        test.isDepthWriteEnabled = true
        let shadowMap = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.depthFormat, width: Self.shadowSize,
                                                                 height: Self.shadowSize, mipmapped: false)
        shadowMap.usage = [.renderTarget, .shaderRead]
        shadowMap.storageMode = .private

        // The finer grid the cloth is drawn with; the vertex shader smooths between simulated points.
        let wide = (Cloth.columns - 1) * Self.detail + 1, tall = (Cloth.rows - 1) * Self.detail + 1
        var list: [UInt32] = []
        list.reserveCapacity((wide - 1) * (tall - 1) * 6)
        for row in 0..<(tall - 1) {
            for column in 0..<(wide - 1) {
                let a = UInt32(row * wide + column), c = a + UInt32(wide)
                list += [a, c, a + 1, a + 1, c, c + 1]
            }
        }
        let buffers = (0..<Self.framesInFlight).compactMap { _ in
            device.makeBuffer(length: Cloth.count * MemoryLayout<SIMD3<Float>>.stride, options: .storageModeShared)
        }
        guard let on = device.makeDepthStencilState(descriptor: test),
              let off = device.makeDepthStencilState(descriptor: MTLDepthStencilDescriptor()),
              let shadow = device.makeTexture(descriptor: shadowMap),
              let indices = device.makeBuffer(bytes: list, length: list.count * 4, options: .storageModeShared),
              let flag = Self.texture(FlagRenderer(flagHeight: FlagSpec.width, scale: 1).drawFlat(), device, queue),
              buffers.count == Self.framesInFlight else { return nil }
        depthOn = on
        depthOff = off
        self.shadow = shadow
        self.indices = indices
        self.flag = flag
        points = buffers
    }

    /// Uploaded by hand: MTKTextureLoader ignored its sRGB option for this image,
    /// which washed the flag's colours out.
    private static func texture(_ image: CGImage, _ device: MTLDevice, _ queue: MTLCommandQueue) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: image.width,
                                                                  height: image.height, mipmapped: true)
        guard let texture = device.makeTexture(descriptor: descriptor), let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data), let buffer = queue.makeCommandBuffer(),
              let blit = buffer.makeBlitCommandEncoder() else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0,
                        withBytes: bytes, bytesPerRow: image.bytesPerRow)
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        buffer.commit()
        return texture
    }

    /// Draws one frame. `finish` adds what comes after it, such as presenting the drawable.
    @discardableResult
    func draw(_ shape: Cloth, to target: MTLTexture, time: Double, dark: Bool,
              finish: (MTLCommandBuffer) -> Void) -> MTLCommandBuffer? {
        free.wait()
        guard let buffer = queue.makeCommandBuffer() else { free.signal(); return nil }
        buffer.addCompletedHandler { [free] _ in free.signal() }
        frame = (frame + 1) % Self.framesInFlight
        let positions = points[frame]
        memcpy(positions.contents(), shape.positions, positions.length)

        let centre = SIMD3<Float>(1.42, 1.03, 0)
        // Seen from the lower left, but through a shifted lens instead of a turned
        // camera: the picture stays parallel to the flag, so its tied edge is
        // exactly upright on screen and the bands leave it exactly level.
        let aside = SIMD3<Float>(-0.75, -0.75, 6)
        let eye = centre + aside
        let sun = normalize(SIMD3<Float>(-0.50, 0.62, 0.80))
        let aspect = Float(target.width) / Float(target.height)
        let sunView = Self.look(from: SIMD3(1.4, 0.9, 0) + sun * 5, at: SIMD3(1.4, 0.9, 0))
        var uniforms = Uniforms(
            view: Self.perspective(halfHeight: 0.25, aspect: aspect, shift: SIMD2(-aside.x, -aside.y) / aside.z, near: 1, far: 20)
                * Self.look(from: eye, at: eye - SIMD3(0, 0, 1)),
            light: Self.orthographic(half: 2.4, near: 0.5, far: 10) * sunView,
            eye: SIMD4(eye, 1), sun: SIMD4(sun, 0),
            target: SIMD4(Float(target.width), Float(target.height), Float(time), dark ? 1 : 0))

        func encode(_ pass: MTLRenderPassDescriptor, _ body: (MTLRenderCommandEncoder) -> Void) {
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            encoder.setVertexBuffer(positions, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            body(encoder)
            encoder.endEncoding()
        }
        func drawCloth(_ encoder: MTLRenderCommandEncoder) {
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: indices.length / 4, indexType: .uint32,
                                          indexBuffer: indices, indexBufferOffset: 0)
        }

        let shade = MTLRenderPassDescriptor()
        shade.depthAttachment.texture = shadow
        shade.depthAttachment.loadAction = .clear
        shade.depthAttachment.storeAction = .store
        encode(shade) {
            $0.setDepthStencilState(depthOn)
            $0.setDepthBias(1, slopeScale: 2, clamp: 0.01)
            $0.setRenderPipelineState(clothShadow)
            drawCloth($0)
        }

        makeTargets(target.width, target.height)
        let picture = MTLRenderPassDescriptor()
        picture.colorAttachments[0].texture = colour
        picture.colorAttachments[0].resolveTexture = target
        picture.colorAttachments[0].loadAction = .dontCare
        picture.colorAttachments[0].storeAction = .multisampleResolve
        picture.depthAttachment.texture = depth
        picture.depthAttachment.loadAction = .clear
        picture.depthAttachment.storeAction = .dontCare
        encode(picture) {
            $0.setFragmentTexture(flag, index: 0)
            $0.setFragmentTexture(shadow, index: 1)
            $0.setDepthStencilState(depthOff)
            $0.setRenderPipelineState(sky)
            $0.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            $0.setDepthStencilState(depthOn)
            $0.setRenderPipelineState(cloth)
            drawCloth($0)
        }
        finish(buffer)
        buffer.commit()
        return buffer
    }

    private func makeTargets(_ width: Int, _ height: Int) {
        guard colour?.width != width || colour?.height != height else { return }
        func target(_ format: MTLPixelFormat) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.textureType = .type2DMultisample
            d.sampleCount = Self.samples
            d.usage = .renderTarget
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        colour = target(Self.pixelFormat)
        depth = target(Self.depthFormat)
    }

    /// One frame as an image, for `--preview-window`.
    func snapshot(_ shape: Cloth, width: Int, height: Int, time: Double, dark: Bool) -> CGImage? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: width, height: height, mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = .private
        let rowBytes = width * 4
        guard let target = device.makeTexture(descriptor: d),
              let pixels = device.makeBuffer(length: rowBytes * height, options: .storageModeShared) else { return nil }
        let buffer = draw(shape, to: target, time: time, dark: dark) {
            let blit = $0.makeBlitCommandEncoder()
            blit?.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                       sourceSize: MTLSize(width: width, height: height, depth: 1), to: pixels,
                       destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * height)
            blit?.endEncoding()
        }
        buffer?.waitUntilCompleted()
        return CGContext(data: pixels.contents(), width: width, height: height, bitsPerComponent: 8, bytesPerRow: rowBytes,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                         bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage()
    }

    // MARK: Cameras

    private static func look(from eye: SIMD3<Float>, at centre: SIMD3<Float>) -> simd_float4x4 {
        let z = normalize(eye - centre), x = normalize(cross(SIMD3(0, 1, 0), z)), y = cross(z, x)
        return simd_float4x4(SIMD4(x.x, y.x, z.x, 0), SIMD4(x.y, y.y, z.y, 0), SIMD4(x.z, y.z, z.z, 0),
                             SIMD4(-dot(x, eye), -dot(y, eye), -dot(z, eye), 1))
    }

    private static func perspective(halfHeight: Float, aspect: Float, shift: SIMD2<Float>, near: Float, far: Float) -> simd_float4x4 {
        simd_float4x4(SIMD4(1 / (halfHeight * aspect), 0, 0, 0), SIMD4(0, 1 / halfHeight, 0, 0),
                      SIMD4(shift.x / (halfHeight * aspect), shift.y / halfHeight, far / (near - far), -1), SIMD4(0, 0, near * far / (near - far), 0))
    }

    private static func orthographic(half: Float, near: Float, far: Float) -> simd_float4x4 {
        simd_float4x4(SIMD4(1 / half, 0, 0, 0), SIMD4(0, 1 / half, 0, 0),
                      SIMD4(0, 0, 1 / (near - far), 0), SIMD4(0, 0, near / (near - far), 1))
    }

    // MARK: Shaders

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    constant int columns = \(Cloth.columns);
    constant int rows = \(Cloth.rows);
    constant int detail = \(detail);

    struct Uniforms { float4x4 view; float4x4 light; float4 eye; float4 sun; float4 target; };

    static float hash(float2 p) {
        p = fract(p * float2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }
    static float noise(float2 p) {
        float2 i = floor(p), f = fract(p);
        f = f * f * f * (f * (f * 6 - 15) + 10);
        return mix(mix(hash(i), hash(i + float2(1, 0)), f.x),
                   mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
    }
    static float billows(float2 p) {
        float sum = 0, part = 0.5;
        for (int i = 0; i < 6; i++) { sum += part * noise(p); p = float2x2(1.6, 1.2, -1.2, 1.6) * p + 3.7; part *= 0.5; }
        return sum;
    }

    // Sky

    vertex float4 skyCorner(uint id [[vertex_id]]) {
        return float4(float2((id << 1) & 2, id & 2) * 2.0 - 1.0, 1, 1);
    }
    fragment float4 skyColour(float4 at [[position]], constant Uniforms &u [[buffer(1)]]) {
        float2 uv = at.xy / u.target.xy;
        float2 p = float2(uv.x * u.target.x / u.target.y, uv.y * 1.7) * 1.5 + float2(-u.target.z * 0.012, 0);
        float bend = billows(p * 0.8 + 11.0);
        float cloud = smoothstep(0.47, 0.82, billows(p + bend * 0.9));
        float lit = billows(p + bend * 0.9 + float2(-0.10, -0.16));
        float3 day = mix(float3(0.075, 0.22, 0.52), float3(0.36, 0.57, 0.80), pow(uv.y, 0.9));
        float3 white = mix(float3(0.80, 0.84, 0.90), float3(0.50, 0.57, 0.67), smoothstep(0.35, 0.75, lit));
        float3 night = mix(float3(0.004, 0.008, 0.022), float3(0.018, 0.032, 0.065), uv.y);
        float3 colour = mix(mix(day, white, cloud * 0.75), mix(night, float3(0.035, 0.045, 0.07), cloud * 0.6), u.target.w);
        colour *= 1.0 + (hash(at.xy) - 0.5) * 0.02; // hides banding in the gradient
        return float4(colour, 1);
    }

    // Cloth

    struct Point { float3 place; float3 normal; float2 uv; };

    static void curve(float t, thread float4 &w, thread float4 &d) { // Catmull-Rom weights and slopes
        float t2 = t * t, t3 = t2 * t;
        w = 0.5 * float4(-t3 + 2 * t2 - t, 3 * t3 - 5 * t2 + 2, -3 * t3 + 4 * t2 + t, t3 - t2);
        d = 0.5 * float4(-3 * t2 + 4 * t - 1, 9 * t2 - 10 * t, -9 * t2 + 8 * t + 1, 3 * t2 - 2 * t);
    }
    static float3 simulated(device const float3 *points, int column, int row) {
        // Past an edge the cloth is continued in a straight line.
        int c = clamp(column, 0, columns - 1), r = clamp(row, 0, rows - 1);
        float3 p = points[r * columns + c];
        if (c != column) p = 2 * p - points[r * columns + clamp(2 * c - column, 0, columns - 1)];
        if (r != row) p += points[r * columns + c] - points[clamp(2 * r - row, 0, rows - 1) * columns + c];
        return p;
    }
    static Point smoothed(device const float3 *points, uint id) {
        int wide = (columns - 1) * detail + 1;
        int2 fine = int2(id % wide, id / wide);
        int2 cell = min(fine / detail, int2(columns, rows) - 2);
        float2 t = float2(fine - cell * detail) / detail;
        float4 wx, dx, wy, dy;
        curve(t.x, wx, dx);
        curve(t.y, wy, dy);
        float3 place = 0, along = 0, down = 0;
        for (int j = 0; j < 4; j++) for (int i = 0; i < 4; i++) {
            float3 p = simulated(points, cell.x + i - 1, cell.y + j - 1);
            place += p * wx[i] * wy[j];
            along += p * dx[i] * wy[j];
            down += p * wx[i] * dy[j];
        }
        return { place, normalize(cross(down, along)), float2(fine) / float2((columns - 1) * detail, (rows - 1) * detail) };
    }

    struct ClothVertex { float4 at [[position]]; float3 place; float3 normal; float2 uv; };

    vertex ClothVertex clothPoint(uint id [[vertex_id]], device const float3 *points [[buffer(0)]],
                                  constant Uniforms &u [[buffer(1)]]) {
        Point p = smoothed(points, id);
        return { u.view * float4(p.place, 1), p.place, p.normal, p.uv };
    }
    vertex float4 clothShadow(uint id [[vertex_id]], device const float3 *points [[buffer(0)]],
                              constant Uniforms &u [[buffer(1)]]) {
        return u.light * float4(smoothed(points, id).place, 1);
    }

    static float sunlight(float3 place, float3 normal, constant Uniforms &u, depth2d<float> shadow) {
        constexpr sampler s(filter::linear, address::clamp_to_edge, compare_func::less_equal);
        float4 at = u.light * float4(place + normal * 0.012, 1);
        float2 uv = at.xy * float2(0.5, -0.5) + 0.5;
        float sum = 0;
        for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++)
            sum += shadow.sample_compare(s, uv + float2(x, y) * 1.3 / 2048.0, at.z - 0.0012);
        return sum / 25;
    }

    fragment float4 clothColour(ClothVertex in [[stage_in]], constant Uniforms &u [[buffer(1)]],
                                texture2d<float> flag [[texture(0)]], depth2d<float> shadow [[texture(1)]]) {
        constexpr sampler s(filter::linear, mip_filter::linear, max_anisotropy(16), address::clamp_to_edge);
        float3 dye = flag.sample(s, in.uv).rgb;
        float3 look = normalize(u.eye.xyz - in.place);
        float3 n = normalize(in.normal);
        if (dot(n, look) < 0) n = -n;

        // Small puckers the simulated grid is too coarse for.
        float2 metres = in.uv * float2(3, 2);
        float2 q = metres * float2(5, 9) + float2(metres.y * 2.5, 0);
        float here = noise(q) + 0.5 * noise(q * 2.3);
        float2 slope = float2(noise(q + float2(0.05, 0)) + 0.5 * noise((q + float2(0.05, 0)) * 2.3) - here,
                              noise(q + float2(0, 0.05)) + 0.5 * noise((q + float2(0, 0.05)) * 2.3) - here) / 0.05;
        n = normalize(n + float3(-slope.x, slope.y, 0) * 0.035);

        float facing = dot(n, u.sun.xyz);
        float open = sunlight(in.place, facing > 0 ? n : -n, u, shadow);
        // Hems are folded over and sewn: twice as thick, so less light comes through.
        float2 edge = min(metres, float2(3, 2) - metres);
        float rim = min(edge.x, edge.y);
        float hem = 1 - smoothstep(0.026, 0.030, rim);
        float seam = smoothstep(0.004, 0.0, abs(rim - 0.028));

        float direct = max(facing, 0.0) * open * 1.06;
        float through = max(-facing, 0.0) * mix(0.50, 0.28, hem) * open;
        float sky = mix(0.17, 0.33, n.y * 0.5 + 0.5);
        float light = direct + through + sky;
        light = light < 0.85 ? light : 0.85 + 0.2 * (1 - exp(-(light - 0.85) / 0.2)); // rolls off, so white keeps its folds

        // The weave, faded out where the threads are finer than the pixels.
        float2 threads = metres * 170;
        float2 size = fwidth(threads);
        float seen = saturate(1.2 - 2.2 * max(size.x, size.y));
        float weave = sin(threads.x * 6.2832) * sin(threads.y * 6.2832);
        light *= (1 + 0.07 * weave * seen) * (1 - 0.16 * seam) * (1 - 0.03 * hem);

        // The light scales the dye and adds nothing to it, so shade never shifts a hue.
        // 0.953 is what flat cloth gets: that shows exactly the specified colours.
        float3 colour = dye * light / 0.953;
        return float4(colour, 1);
    }
    """
}
