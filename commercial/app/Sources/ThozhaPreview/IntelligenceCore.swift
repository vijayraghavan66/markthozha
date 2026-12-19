import SwiftUI
import SceneKit
import AppKit
import QuartzCore
import Metal

/// Original Thozha intelligence entity (C2.2). A procedurally deformed obsidian
/// body (GPU geometry shader on a dense sphere), physically based liquid-metal
/// material lit by a generated studio environment, an iridescent violet/amber
/// fresnel rim, and a sparse pearl particle field. Every reaction is driven by
/// real state: setup stage, real mic/playback RMS, verified provider count and
/// granted permissions. Nothing is simulated.
struct CoreState: Equatable {
    var stage: Int = 0            // SetupStage rawValue
    var level: Double = 0         // real mic/playback RMS (0…1, perceptual)
    var connected: Int = 0        // number of genuinely verified providers
    var capabilities: Int = 0     // number of granted permissions
    var error = false
    var reduceMotion = false
    var setupProgress: Double = 0 // fraction of actual verified, required checks
    var reveal: Double = 1        // cinematic reveal; never presented as loading progress
    var hardwareReady = false     // CoreAudio hardware presence, read-only
}

/// Real frame pacing measured from SceneKit's render loop (not estimated).
final class FrameStats: @unchecked Sendable {
    static let shared = FrameStats()
    private let lock = NSLock()
    private var last: TimeInterval = 0
    private var deltas: [Double] = []
    func tick(_ t: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        if last > 0 { let d = (t - last) * 1000; if d > 0, d < 500 { deltas.append(d); if deltas.count > 1200 { deltas.removeFirst(deltas.count - 1200) } } }
        last = t
    }
    func reset() { lock.lock(); deltas = []; last = 0; lock.unlock() }
    /// (frames, median ms, p95 ms, p99 ms)
    func summary() -> (Int, Double, Double, Double) {
        lock.lock(); let d = deltas.sorted(); lock.unlock()
        guard !d.isEmpty else { return (0, 0, 0, 0) }
        func q(_ p: Double) -> Double { d[min(d.count - 1, Int(Double(d.count - 1) * p))] }
        return (d.count, q(0.5), q(0.95), q(0.99))
    }
}

private let geometryShader = """
#pragma arguments
float uMorph;
float uLevel;
float uForm;
#pragma body
float t = scn_frame.time;
float3 p = _geometry.position.xyz;
float a = sin(p.x * 2.3 + t * 0.41) * sin(p.y * 2.1 + t * 0.33) * sin(p.z * 2.6 + t * 0.37);
float b = sin(p.x * 5.7 - t * 0.9 + p.z * 3.1) * sin(p.y * 4.9 + t * 0.7);
float c = sin((p.x + p.y + p.z) * 9.0 + t * 2.4);
float d = a * (0.10 + 0.14 * uMorph) + b * 0.035 * (1.0 + uMorph) + c * 0.05 * uLevel;
float form = mix(0.55, 1.0, uForm);
_geometry.position.xyz = p * form + _geometry.normal * d * form;
"""

private let surfaceShader = """
#pragma arguments
float uGlow;
float uWarm;
#pragma body
float f = pow(1.0 - saturate(dot(_surface.normal, _surface.view)), 2.6);
float3 violet = float3(0.52, 0.42, 1.0);
float3 amber = float3(1.0, 0.70, 0.32);
float3 rim = mix(violet, amber, saturate(uWarm * f));
_surface.emission.rgb += rim * f * uGlow;
"""

/// Studio environment generated at runtime (original, no bundled asset):
/// near-black with two soft pearl softboxes and one faint warm strip, so the
/// obsidian surface shows genuine moving reflections.
private func studioEnvironment() -> NSImage {
    let w = 1024, h = 512
    let img = NSImage(size: NSSize(width: w, height: h))
    img.lockFocus()
    NSColor(white: 0.012, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: w, height: h).fill()
    func box(_ r: NSRect, _ c: NSColor) {
        let g = NSGradient(colors: [c, c.withAlphaComponent(0)])!
        g.draw(in: NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2), relativeCenterPosition: .zero)
    }
    box(NSRect(x: 120, y: 330, width: 300, height: 90), NSColor(red: 0.96, green: 0.94, blue: 0.90, alpha: 0.95))
    box(NSRect(x: 620, y: 280, width: 180, height: 160), NSColor(red: 0.9, green: 0.9, blue: 0.95, alpha: 0.55))
    box(NSRect(x: 380, y: 120, width: 420, height: 26), NSColor(red: 1.0, green: 0.72, blue: 0.35, alpha: 0.35))
    box(NSRect(x: 0, y: 60, width: 260, height: 40), NSColor(red: 0.55, green: 0.45, blue: 1.0, alpha: 0.25))
    img.unlockFocus()
    return img
}

struct IntelligenceCoreView: NSViewRepresentable {
    var state: CoreState

    final class Coordinator: NSObject, SCNSceneRendererDelegate {
        let scene = SCNScene()
        let body = SCNNode(), cameraRig = SCNNode(), camera = SCNNode()
        let particles = SCNParticleSystem()
        let particleNode = SCNNode()
        let reactorRings: [SCNNode] = (0..<3).map { _ in SCNNode() }
        var material = SCNMaterial()
        var last = CoreState(stage: -1)
        var level: CGFloat = 0
        func renderer(_ r: SCNSceneRenderer, updateAtTime time: TimeInterval) { FrameStats.shared.tick(CACurrentMediaTime()) }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let v = SCNView(); let c = context.coordinator
        let lowPower = MTLCreateSystemDefaultDevice()?.isLowPower ?? false
        v.scene = c.scene; v.backgroundColor = .clear; v.antialiasingMode = lowPower ? .none : .multisampling4X
        v.allowsCameraControl = false; v.preferredFramesPerSecond = 60; v.rendersContinuously = true
        v.delegate = c; v.isPlaying = true

        c.scene.lightingEnvironment.contents = studioEnvironment(); c.scene.lightingEnvironment.intensity = 2.4
        c.scene.background.contents = NSColor.clear

        let cam = SCNCamera(); cam.fieldOfView = 30; cam.wantsHDR = true
        cam.bloomIntensity = 0.7; cam.bloomThreshold = 0.6; cam.bloomBlurRadius = 18
        cam.wantsExposureAdaptation = false; cam.exposureOffset = -0.2
        cam.vignettingIntensity = 0.6; cam.vignettingPower = 0.9
        c.camera.camera = cam; c.camera.position = SCNVector3(0, 0, 7.4)
        c.cameraRig.addChildNode(c.camera); c.scene.rootNode.addChildNode(c.cameraRig)

        let m = SCNMaterial(); m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(white: 0.015, alpha: 1)
        m.metalness.contents = 1.0; m.roughness.contents = 0.07
        m.clearCoat.contents = 1.0; m.clearCoatRoughness.contents = 0.02   // glassy lacquer layer
        m.shaderModifiers = [.geometry: geometryShader, .surface: surfaceShader]
        m.setValue(0.0, forKey: "uMorph"); m.setValue(0.0, forKey: "uLevel"); m.setValue(0.0, forKey: "uForm")
        m.setValue(0.35, forKey: "uGlow"); m.setValue(0.0, forKey: "uWarm")
        c.material = m
        let sphere = SCNSphere(radius: 1.0); sphere.segmentCount = lowPower ? 128 : 192; sphere.isGeodesic = false; sphere.materials = [m]
        c.body.geometry = sphere; c.scene.rootNode.addChildNode(c.body)

        // Machined concentric gyroscopic rings, built from live SceneKit geometry.
        let ringSpecs: [(CGFloat, CGFloat, CGFloat, NSColor)] = [
            (1.42, 0.018, 0.14, NSColor(red: 0.78, green: 0.67, blue: 0.48, alpha: 1)),
            (1.62, 0.012, -0.22, NSColor(white: 0.82, alpha: 1)),
            (1.82, 0.009, 0.31, NSColor(red: 0.72, green: 0.58, blue: 0.34, alpha: 1)),
        ]
        for (i, spec) in ringSpecs.enumerated() {
            let torus = SCNTorus(ringRadius: spec.0, pipeRadius: spec.1)
            torus.ringSegmentCount = 160; torus.pipeSegmentCount = 8
            let metal = SCNMaterial(); metal.lightingModel = .physicallyBased
            metal.diffuse.contents = spec.3; metal.metalness.contents = 0.94
            metal.roughness.contents = i == 0 ? 0.18 : 0.28
            metal.emission.contents = spec.3.withAlphaComponent(0.045)
            torus.materials = [metal]
            let node = c.reactorRings[i]; node.geometry = torus
            node.eulerAngles = SCNVector3(CGFloat.pi / 2 + spec.2, spec.2, spec.2)
            node.scale = SCNVector3(0.01, 0.01, 0.01)
            c.scene.rootNode.addChildNode(node)
            let direction: CGFloat = i.isMultiple(of: 2) ? 1 : -1
            node.runAction(.repeatForever(.rotateBy(x: 0.10, y: direction * CGFloat.pi * 2,
                                                    z: 0.08, duration: Double(34 + i * 13))),
                           forKey: "reactor-spin-\(i)")
        }

        let key = SCNNode(); key.light = SCNLight(); key.light?.type = .directional; key.light?.intensity = 260
        key.light?.color = NSColor(red: 0.96, green: 0.94, blue: 0.90, alpha: 1); key.eulerAngles = SCNVector3(-0.6, 0.5, 0)
        c.scene.rootNode.addChildNode(key)
        // Studio rig: narrow pearl strip highlights (sharp speculars read as obsidian/liquid
        // metal) and a cool back rim to separate the silhouette from the black.
        for (pos, intensity, color) in [(SCNVector3(-3.2, 2.6, 3.0), 900.0, NSColor(white: 1, alpha: 1)),
                                        (SCNVector3(3.4, -1.2, 2.2), 380.0, NSColor(red: 1, green: 0.78, blue: 0.5, alpha: 1)),
                                        (SCNVector3(0.4, 1.8, -3.6), 700.0, NSColor(red: 0.72, green: 0.66, blue: 1, alpha: 1))] {
            let n = SCNNode(); let l = SCNLight(); l.type = .spot; l.intensity = intensity; l.color = color
            l.spotInnerAngle = 6; l.spotOuterAngle = 22
            n.light = l; n.position = pos; n.look(at: SCNVector3Zero); c.scene.rootNode.addChildNode(n)
        }

        // Sparse pearl particle field: particle density reflects granted capabilities.
        let p = c.particles
        p.birthRate = 0; p.particleLifeSpan = 6; p.particleLifeSpanVariation = 2
        p.particleSize = 0.012; p.particleSizeVariation = 0.008
        p.particleColor = NSColor(red: 0.96, green: 0.94, blue: 0.90, alpha: 0.9)
        p.particleImage = { // soft round dot, generated (no asset)
            let i = NSImage(size: NSSize(width: 32, height: 32)); i.lockFocus()
            NSGradient(colors: [.white, NSColor.white.withAlphaComponent(0)])!.draw(in: NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: 32, height: 32)), relativeCenterPosition: .zero)
            i.unlockFocus(); return i }()
        p.emitterShape = SCNSphere(radius: 2.1); p.birthLocation = .surface
        p.particleVelocity = 0.05; p.particleVelocityVariation = 0.04
        p.blendMode = .additive; p.isLightingEnabled = false
        p.particleColorVariation = SCNVector4(0, 0, 0, 0.4)
        p.propertyControllers = [.opacity: SCNParticlePropertyController(animation: {
            let a = CAKeyframeAnimation(); a.values = [0, 0.9, 0]; a.keyTimes = [0, 0.5, 1]; return a }())]
        c.particleNode.addParticleSystem(p); c.scene.rootNode.addChildNode(c.particleNode)
        return v
    }

    func updateNSView(_ v: SCNView, context: Context) {
        let c = context.coordinator; let s = state
        let visible = v.window?.isVisible ?? true
        v.isPlaying = visible; v.rendersContinuously = visible && !s.reduceMotion
        let refresh = v.window?.screen?.maximumFramesPerSecond ?? 60
        v.preferredFramesPerSecond = s.reduceMotion ? 60 : (refresh >= 120 ? 120 : 60)
        for ring in c.reactorRings { ring.isPaused = s.reduceMotion }

        if s != c.last && (s.stage != c.last.stage || s.connected != c.last.connected || s.capabilities != c.last.capabilities
                           || s.error != c.last.error || s.reduceMotion != c.last.reduceMotion
                           || s.setupProgress != c.last.setupProgress || s.reveal != c.last.reveal
                           || s.hardwareReady != c.last.hardwareReady) {
            let dur = s.reduceMotion ? 0 : 1.4
            // Form: the entity condenses from a small seed (welcome) into its full self as setup progresses.
            let form = min(1.0, 0.25 + Double(s.stage) * 0.09)
            let morph = s.stage >= 9 ? 0.15 : (s.stage == 0 ? 0.9 : 0.45)
            let warm = max(Double(min(2, s.connected)) / 2.0, s.hardwareReady ? 0.16 : 0)
            animate(c.material, "uForm", to: form, duration: dur)
            animate(c.material, "uMorph", to: s.reduceMotion ? 0 : morph, duration: dur)
            animate(c.material, "uWarm", to: warm, duration: dur)
            animate(c.material, "uGlow", to: s.error ? 0.9 : (0.25 + 0.18 * Double(s.connected)), duration: dur)
            let reveal = min(1.0, max(0.0, s.reveal))
            let progress = min(1.0, max(0.0, s.setupProgress))
            let scaleValue: Double = 0.78 + reveal * 0.22 + progress * 0.04
            let ringScale = CGFloat(scaleValue)
            for (i, ring) in c.reactorRings.enumerated() {
                let scale = ringScale + CGFloat(i) * 0.035
                SCNTransaction.begin(); SCNTransaction.animationDuration = dur
                ring.scale = SCNVector3(scale, scale, scale)
                ring.opacity = s.reduceMotion ? 0.68 : 0.55 + min(0.32, s.setupProgress * 0.32)
                SCNTransaction.commit()
            }
            c.particles.birthRate = s.reduceMotion ? 0 : CGFloat(3 + s.capabilities * 6 + Int(s.setupProgress * 12))
            // Camera framing per stage: slow, purposeful orbit moves (not continuous spin).
            let angles: [(CGFloat, CGFloat, CGFloat)] = [
                (0, 0, 8.6), (0.10, -0.25, 7.6), (-0.06, 0.28, 7.0), (0.12, 0.42, 7.2), (-0.10, -0.40, 7.4),
                (0.05, -0.15, 7.0), (-0.14, 0.18, 7.8), (0.08, 0.32, 7.2), (0, -0.10, 7.0), (0, 0, 6.6)]
            let a = angles[max(0, min(angles.count - 1, s.stage))]
            SCNTransaction.begin(); SCNTransaction.animationDuration = dur
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
            c.cameraRig.eulerAngles = SCNVector3(a.0, a.1, 0); c.camera.position = SCNVector3(0, 0, a.2)
            SCNTransaction.commit()
            c.body.removeAction(forKey: "drift")
            if !s.reduceMotion { c.body.runAction(.repeatForever(.rotateBy(x: 0, y: CGFloat.pi * 2, z: 0, duration: 60)), forKey: "drift") }
        }
        // Real audio level → surface deformation (smoothed attack/decay, no invented waveform).
        let target = CGFloat(min(1, max(0, s.level)))
        c.level += (target - c.level) * (target > c.level ? 0.6 : 0.18)
        c.material.setValue(Double(c.level), forKey: "uLevel")
        c.last = s
    }

    private func animate(_ m: SCNMaterial, _ key: String, to value: Double, duration: Double) {
        if duration <= 0 { m.setValue(value, forKey: key); return }
        let from = (m.value(forKey: key) as? Double) ?? (m.value(forKey: key) as? NSNumber)?.doubleValue ?? value
        let anim = CABasicAnimation(keyPath: key); anim.fromValue = from; anim.toValue = value; anim.duration = duration
        anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
        m.setValue(value, forKey: key); m.addAnimation(anim, forKey: key)
    }
}
