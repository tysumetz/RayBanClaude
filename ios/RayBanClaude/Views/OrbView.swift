import MetalKit
import SwiftUI
import UIKit

/// What J.A.R.V.I.S. is doing – the orb shows it
enum OrbMood: Equatable {
    case idle, listening, thinking, searching, speaking, offline
}

/// The living orb. Rendered on the graphics chip, reacts to the real microphone and voice level.
struct OrbView: UIViewRepresentable {
    let mood: OrbMood
    /// Changes after every finished answer → short cyan ripple
    let completed: Int
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeCoordinator() -> OrbRenderer { OrbRenderer() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.isOpaque = false
        view.backgroundColor = .clear
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.isUserInteractionEnabled = false
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.update(mood: mood, completed: completed, dark: colorScheme == .dark, reduceMotion: reduceMotion)
        // Calm when nothing happens, smooth when you talk to each other
        let busy = mood != .idle && mood != .offline
        let saving = ProcessInfo.processInfo.isLowPowerModeEnabled || reduceMotion
        view.preferredFramesPerSecond = saving ? 20 : (busy ? 60 : 30)
    }

    static func dismantleUIView(_ view: MTKView, coordinator: OrbRenderer) {
        view.isPaused = true
        view.delegate = nil
    }
}

@MainActor
final class OrbRenderer: NSObject, MTKViewDelegate {
    /// Same order as in the shader
    private struct Uniforms {
        var time: Float = 0
        var drift: Float = 0
        var level: Float = 0
        var swirl: Float = 0
        var sweep: Float = 0
        var pulse: Float = 0
        var muted: Float = 0
        var dark: Float = 0
    }

    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var texture: MTLTexture?
    private var uniforms = Uniforms()
    private var mood = OrbMood.idle
    private var completed = 0
    private var reduceMotion = false
    private var lastFrame = CACurrentMediaTime()
    private weak var fallback: UIImageView?

    func attach(to view: MTKView) {
        guard let device = MTLCreateSystemDefaultDevice() else { return showStillImage(in: view) }
        view.device = device
        do {
            let library = try device.makeLibrary(source: OrbShader.source, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "orbVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "orbFragment")
            descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            print("[Orb] Shader failed: \(error)")
            return showStillImage(in: view)
        }
        queue = device.makeCommandQueue()
        texture = Self.makeTexture(device: device)
        guard queue != nil, texture != nil else { return showStillImage(in: view) }
        view.delegate = self
    }

    /// Without graphics support the orb is at least visible
    private func showStillImage(in view: MTKView) {
        view.isPaused = true
        let image = UIImageView(image: UIImage(named: "Orb"))
        image.contentMode = .scaleAspectFit
        image.frame = view.bounds
        image.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(image)
        fallback = image
    }

    func update(mood: OrbMood, completed: Int, dark: Bool, reduceMotion: Bool) {
        self.mood = mood
        self.reduceMotion = reduceMotion
        uniforms.dark = dark ? 1 : 0
        if completed != self.completed {
            self.completed = completed
            uniforms.pulse = 1
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        advance()
        guard let pipeline, let texture, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = queue?.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    private func advance() {
        let now = CACurrentMediaTime()
        let step = Float(min(now - lastFrame, 0.1))
        lastFrame = now

        var level: Float = 0
        switch mood {
        case .listening:
            level = AudioLevels.shared.microphoneLevel
        case .speaking:
            AudioDataPlayer.shared.updateLevel()
            level = AudioLevels.shared.voiceLevel
        default:
            break
        }
        // Loud quickly, quiet softly
        uniforms.level += (level - uniforms.level) * min(1, step * (level > uniforms.level ? 16 : 6))
        ease(&uniforms.swirl, to: mood == .thinking ? 1 : (mood == .searching ? 0.25 : 0), step: step, speed: 2.5)
        ease(&uniforms.sweep, to: mood == .searching ? 1 : 0, step: step, speed: 3)
        ease(&uniforms.muted, to: mood == .offline ? 1 : 0, step: step, speed: 2)
        uniforms.pulse = max(0, uniforms.pulse - step / 1.1)
        if reduceMotion {
            uniforms.swirl = 0
            uniforms.sweep *= 0.5
            uniforms.pulse = min(uniforms.pulse, 0.3)
        }
        let speed: Float = reduceMotion ? 0.08 : (mood == .offline ? 0.35 : 1 + uniforms.swirl * 0.9 + uniforms.level * 1.2)
        uniforms.time += step * (reduceMotion ? 0.1 : 1)
        uniforms.drift += step * speed
    }

    private func ease(_ value: inout Float, to target: Float, step: Float, speed: Float) {
        value += (target - value) * min(1, step * speed)
    }

    /// Picture → texture with premultiplied transparency
    private static func makeTexture(device: MTLDevice) -> MTLTexture? {
        guard let image = UIImage(named: "Orb")?.cgImage else { return nil }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 4)
        return texture
    }
}
