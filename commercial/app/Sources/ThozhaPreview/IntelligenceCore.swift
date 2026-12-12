import SwiftUI
import SceneKit
import AppKit

/// Original Thozha intelligence core: a graphite glass sphere with a pearl inner
/// light and orbit rings. Every reaction is driven by real state passed in
/// (stage, live audio level, verified connections) — nothing is simulated.
struct CoreState: Equatable {
    var stage: Int = 0            // SetupStage rawValue
    var level: Double = 0         // real mic/playback RMS (0…1, perceptual)
    var connected: Int = 0        // number of genuinely verified providers
    var capabilities: Int = 0     // number of granted permissions
    var error = false
    var reduceMotion = false
}

struct IntelligenceCoreView: NSViewRepresentable {
    var state: CoreState

    final class Coordinator {
        let scene = SCNScene()
        let core = SCNNode(), inner = SCNNode(), halo = SCNNode()
        var rings: [SCNNode] = []
        var light = SCNNode()
        var last = CoreState(stage: -1)
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let v = SCNView(); let c = context.coordinator
        v.scene = c.scene; v.backgroundColor = .clear; v.antialiasingMode = .multisampling4X
        v.allowsCameraControl = false; v.preferredFramesPerSecond = 60; v.rendersContinuously = false
        v.isPlaying = true
        let cam = SCNNode(); cam.camera = SCNCamera(); cam.camera?.fieldOfView = 34
        cam.camera?.wantsHDR = true; cam.camera?.bloomIntensity = 0.9; cam.camera?.bloomThreshold = 0.55; cam.camera?.bloomBlurRadius = 14
        cam.position = SCNVector3(0, 0, 7.2); c.scene.rootNode.addChildNode(cam)

        let glass = SCNMaterial(); glass.lightingModel = .physicallyBased
        glass.diffuse.contents = NSColor(white: 0.02, alpha: 1); glass.metalness.contents = 0.25; glass.roughness.contents = 0.08
        glass.transparency = 0.45; glass.transparencyMode = .dualLayer; glass.blendMode = .alpha
        glass.fresnelExponent = 2.2; glass.writesToDepthBuffer = false
        c.scene.lightingEnvironment.contents = NSColor(white: 0.08, alpha: 1); c.scene.lightingEnvironment.intensity = 0.6
        let sphere = SCNSphere(radius: 1.0); sphere.segmentCount = 96; sphere.materials = [glass]
        c.core.geometry = sphere; c.scene.rootNode.addChildNode(c.core)

        let pearl = SCNMaterial(); pearl.lightingModel = .constant
        pearl.diffuse.contents = NSColor(red: 0.96, green: 0.94, blue: 0.90, alpha: 1)
        pearl.emission.contents = NSColor(red: 0.96, green: 0.94, blue: 0.90, alpha: 1)
        c.inner.geometry = SCNSphere(radius: 0.32); c.inner.geometry?.materials = [pearl]
        c.core.addChildNode(c.inner)

        let haloMat = SCNMaterial(); haloMat.lightingModel = .constant; haloMat.blendMode = .add
        haloMat.diffuse.contents = NSColor(red: 0.62, green: 0.52, blue: 1.0, alpha: 0.05)
        c.halo.geometry = SCNSphere(radius: 1.18); c.halo.geometry?.materials = [haloMat]
        c.halo.opacity = 0.0; c.scene.rootNode.addChildNode(c.halo)

        for i in 0..<3 {
            let m = SCNMaterial(); m.lightingModel = .constant
            m.diffuse.contents = i == 1 ? NSColor(red: 1.0, green: 0.72, blue: 0.30, alpha: 1) : NSColor(red: 0.95, green: 0.94, blue: 0.92, alpha: 1)
            m.emission.contents = m.diffuse.contents
            let torus = SCNTorus(ringRadius: 1.45 + CGFloat(i) * 0.22, pipeRadius: 0.006); torus.ringSegmentCount = 160; torus.materials = [m]
            let n = SCNNode(geometry: torus)
            n.eulerAngles = SCNVector3(CGFloat.pi / 2 + CGFloat(i) * 0.5, CGFloat(i) * 0.7, 0)
            n.opacity = 0; c.scene.rootNode.addChildNode(n); c.rings.append(n)
        }
        let key = SCNNode(); key.light = SCNLight(); key.light?.type = .omni; key.light?.intensity = 420
        key.light?.color = NSColor(red: 0.96, green: 0.94, blue: 0.90, alpha: 1); key.position = SCNVector3(3, 4, 5)
        c.scene.rootNode.addChildNode(key); c.light = key
        let rim = SCNNode(); rim.light = SCNLight(); rim.light?.type = .omni; rim.light?.intensity = 140
        rim.light?.color = NSColor(red: 0.55, green: 0.45, blue: 1.0, alpha: 1); rim.position = SCNVector3(-4, -2, -3)
        c.scene.rootNode.addChildNode(rim)
        let amb = SCNNode(); amb.light = SCNLight(); amb.light?.type = .ambient; amb.light?.intensity = 60
        c.scene.rootNode.addChildNode(amb)
        c.core.scale = SCNVector3(0.01, 0.01, 0.01)
        return v
    }

    func updateNSView(_ v: SCNView, context: Context) {
        let c = context.coordinator; let s = state
        // Pause rendering completely when the window is hidden.
        v.isPlaying = v.window?.isVisible ?? true
        if s.stage != c.last.stage || s.connected != c.last.connected || s.capabilities != c.last.capabilities
            || s.error != c.last.error || s.reduceMotion != c.last.reduceMotion {
            SCNTransaction.begin(); SCNTransaction.animationDuration = s.reduceMotion ? 0 : 0.9
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            let size: CGFloat = s.stage == 9 ? 0.78 : 1.0
            c.core.scale = SCNVector3(size, size, size)
            for (i, r) in c.rings.enumerated() { r.opacity = i < min(3, s.connected + (s.stage >= 1 ? 1 : 0)) ? (i == 1 ? 0.55 : 0.35) : 0 }
            c.halo.opacity = CGFloat(min(0.35, Double(s.capabilities) * 0.08))
            c.light.light?.color = s.error ? NSColor(red: 1, green: 0.45, blue: 0.4, alpha: 1) : NSColor(red: 0.96, green: 0.94, blue: 0.90, alpha: 1)
            SCNTransaction.commit()
            c.core.removeAction(forKey: "spin")
            for (i, r) in c.rings.enumerated() { r.removeAction(forKey: "spin")
                if !s.reduceMotion { r.runAction(.repeatForever(.rotateBy(x: 0, y: 0, z: CGFloat.pi * 2, duration: 18 + Double(i) * 7)), forKey: "spin") } }
            if !s.reduceMotion { c.core.runAction(.repeatForever(.rotateBy(x: 0, y: CGFloat.pi * 2, z: 0, duration: 24)), forKey: "spin") }
            v.rendersContinuously = !s.reduceMotion
        }
        // Real audio level → inner light only (no invented waveform).
        let k = CGFloat(1 + min(1, s.level) * 0.55)
        c.inner.scale = SCNVector3(k, k, k)
        c.last = s
    }
}
