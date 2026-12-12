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
    private(set) var lastEvent: [String: Any] = [:]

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
        let inp = Pipe(), out = Pipe()
        p.standardInput = inp; p.standardOutput = out; p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            for line in String(decoding: h.availableData, as: UTF8.self).split(separator: "\n") {
                if let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] {
                    self?.l.lock(); self?.lastEvent = o; self?.l.unlock()
                }
            }
        }
        do { try p.run() } catch { return false }
        proc = p; input = inp.fileHandleForWriting
        return true
    }

    func send(_ cmd: [String: Any]) {
        guard ensure(), let d = try? JSONSerialization.data(withJSONObject: cmd) else { return }
        l.lock(); input?.write(d + Data("\n".utf8)); l.unlock()
    }

    /// Frame is AX global top-left coordinates [x, y, w, h].
    func point(at frame: [Double], mode: String, title: String = "", text: String = "") {
        guard frame.count == 4, frame[2] > 0 else { return }
        send(["cmd": "highlight", "x": frame[0], "y": frame[1], "w": frame[2], "h": frame[3], "radius": 7])
        send(["cmd": "move", "x": frame[0] + frame[2] / 2, "y": frame[1] + frame[3] / 2, "mode": mode])
        if !text.isEmpty { send(["cmd": "guide", "title": title, "text": text, "kind": mode == "execute" ? "execute" : "guide"]) }
    }
    func click() { send(["cmd": "click"]) }
    func clear() { send(["cmd": "clear"]) }
    func hide() { send(["cmd": "hide"]) }
    func configure(_ kv: [String: Any]) { var c = kv; c["cmd"] = "config"; send(c) }
    func stop() { l.lock(); proc?.terminate(); proc = nil; l.unlock() }
}
