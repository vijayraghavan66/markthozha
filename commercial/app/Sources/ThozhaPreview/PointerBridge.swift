import Foundation
import ThozhaCore

/// Drives the bundled native ThozhaPointer overlay (commercial/pointer) over its
/// JSON-lines protocol. The pointer is presentation only: commands return
/// immediately and never gate execution.
final class PointerBridge: @unchecked Sendable {
    static let shared = PointerBridge()
    private var proc: Process?
    private var input: FileHandle?
    private let l = NSLock()
    private var presentationGeneration: UInt64 = 0
    private var event: [String: Any] = [:]
    var lastEvent: [String: Any] { l.withLock { event } }
    private var stdoutBuffer = Data()

    var binary: URL? {
        let b = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ThozhaPointer")
        return FileManager.default.isExecutableFile(atPath: b.path) ? b : nil
    }
    var available: Bool { binary != nil }

    private func ensure() -> Bool {
        l.lock(); defer { l.unlock() }
        if let p = proc, p.isRunning { return true }
        guard let bin = binary else { return false }
        let p = Process(); p.executableURL = bin
        let inp = Pipe(), out = Pipe(), err = Pipe()
        p.standardInput = inp; p.standardOutput = out; p.standardError = err
        err.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            NSLog("Thozha Pointer: %@", String(decoding: data, as: UTF8.self))
        }
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            guard let self else { return }
            self.l.withLock {
                guard (self.proc?.standardOutput as? Pipe)?.fileHandleForReading === h else { return }
                self.stdoutBuffer.append(data)
                while let newline = self.stdoutBuffer.firstIndex(of: 10) {
                    let line = Data(self.stdoutBuffer[..<newline])
                    self.stdoutBuffer.removeSubrange(...newline)
                    if let decoded = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                        self.event = decoded
                    }
                }
                if self.stdoutBuffer.count > 64 * 1024 { self.stdoutBuffer.removeAll() }
            }
        }
        do { try p.run() } catch { NSLog("Thozha Pointer failed to start: %@", error.localizedDescription); return false }
        stdoutBuffer.removeAll(); event.removeAll()
        proc = p; input = inp.fileHandleForWriting
        var saved: [String: Any] = ["cmd": "config"]
        PointerPreferences().rendererPayload.forEach { saved[$0.key] = $0.value }
        if saved.count > 1, let data = try? JSONSerialization.data(withJSONObject: saved) {
            do { try input?.write(contentsOf: data + Data("\n".utf8)) }
            catch { p.terminate(); proc = nil; input = nil; return false }
        }
        return true
    }

    func send(_ cmd: [String: Any], onlyFor generation: UInt64? = nil) {
        if PointerMode.requiresEnabledOverlay(for: cmd["cmd"] as? String), !enabled { return }
        guard let d = try? JSONSerialization.data(withJSONObject: cmd) else { return }
        // A delayed hide must not launch a helper that has already exited.
        let startsHelper = cmd["cmd"] as? String != "hide"
        if startsHelper && !ensure() { return }
        // Throwing write: if the overlay died, a legacy write() raises an ObjC exception (crash).
        l.lock(); defer { l.unlock() }
        if let generation, generation != presentationGeneration { return }
        guard proc?.isRunning == true else { return }
        do { try input?.write(contentsOf: d + Data("\n".utf8)) } catch { proc?.terminate(); proc = nil; input = nil }
    }

    /// Frame is AX global top-left coordinates [x, y, w, h].
    func point(at frame: [Double], mode: PointerMode, title: String = "", text: String = "") {
        guard frame.count == 4, frame.allSatisfy(\.isFinite), frame[2] > 0, frame[3] > 0 else { return }
        beginPresentation()
        send(["cmd": "highlight", "x": frame[0], "y": frame[1], "w": frame[2], "h": frame[3], "radius": 7])
        send(["cmd": "move", "x": frame[0] + frame[2] / 2, "y": frame[1] + frame[3] / 2, "mode": mode.motionMode])
        if !text.isEmpty { send(["cmd": "guide", "title": title, "text": text, "kind": mode.helperKind]) }
    }
    /// User preference (Settings › Pointer). Defaults on.
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "pointerEnabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "pointerEnabled"); if !newValue { hide() } }
    }
    func click(at frame: [Double]) {
        guard frame.count == 4, frame.allSatisfy(\.isFinite), frame[2] > 0, frame[3] > 0 else { return }
        send(["cmd": "click", "x": frame[0] + frame[2] / 2, "y": frame[1] + frame[3] / 2])
    }
    func beginPresentation() { l.lock(); presentationGeneration &+= 1; l.unlock() }
    /// A timer from an older presentation must not hide a newer pointer.
    func hideAfter(_ seconds: TimeInterval) {
        l.lock(); let generation = presentationGeneration; l.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self else { return }
            self.send(["cmd": "hide"], onlyFor: generation)
        }
    }
    func clear() { send(["cmd": "clear"]) }
    func hide() { send(["cmd": "hide"]) }
    func configure(_ kv: [String: Any]) {
        var preferences = PointerPreferences()
        preferences.apply(kv)
        var command = preferences.rendererPayload
        command["cmd"] = "config"
        send(command)
    }
    @discardableResult
    func stop() -> Bool {
        l.lock()
        let process = proc, writer = input
        proc = nil; input = nil
        l.unlock()
        try? writer?.close()
        guard let process else { return true }
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        return !process.isRunning
    }
}

/// Chooses an honest on-screen anchor for a step from the *same* observation the engine used.
enum PointerTargeting {
    static func frame(for step: PlanStep, element: UIElement?, in obs: Observation) -> [Double]? {
        func ok(_ f: [Double]) -> Bool { f.count == 4 && f[2] > 0 && f[3] > 0 }
        if let e = element, ok(e.frame) { return e.frame }
        let els = obs.elements.filter { ok($0.frame) }
        switch step.action {
        case "type":
            return els.first { $0.role == "textarea" || $0.role == "textfield" }?.frame
        case "key":
            // Where keystrokes land: a focused text input, else the app's value display.
            return els.first { $0.role == "textarea" || $0.role == "textfield" }?.frame
                ?? els.first { $0.role == "statictext" }?.frame
        default:
            return nil   // menu items have no stable on-screen frame until opened: panel only
        }
    }
    static func caption(_ s: PlanStep) -> String {
        switch s.action {
        case "press": "Pressing “\(s.target)”"
        case "menu": "Choosing \(s.target)"
        case "type": "Typing “\(String((s.text ?? "").prefix(40)))”"
        case "key": "Entering \(String((s.text ?? s.target).prefix(30)))"
        default: s.action
        }
    }
}
