import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins
import ThozhaCore

/// macOS adapter for the shared-core Android companion (pairing, approvals, task status/cancel).
/// All protocol, crypto and replay logic lives in the Rust core; this only starts it, mirrors task
/// state, and routes phone approvals/cancels into the same paths as the on-screen controls.
@MainActor
final class CompanionBridge: ObservableObject {
    static let shared = CompanionBridge()
    @Published var devices: [[String: Any]] = []
    @Published var qrImage: NSImage?
    @Published var error: String?
    private var timer: Timer?
    private var watching: Set<String> = []

    func start(_ m: AppModel) {
        guard timer == nil else { return }
        let dir = AppPaths.default().file("companion").path
        let r = SharedCore.call(["op": "compStart", "dir": dir, "port": 47615])
        if r["ok"] as? Bool != true { error = r["error"] as? String; return }
        SharedCore.call(["op": "taskLoad", "path": AppPaths.default().file("core-tasks.json").path])
        refreshDevices()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick(m) } }
    }

    func refreshDevices() { devices = (SharedCore.call(["op": "compDevices"])["devices"] as? [[String: Any]]) ?? [] }
    var hasDevices: Bool { !devices.isEmpty }

    func makeInvite() {
        let host = ProcessInfo.processInfo.hostName
        let r = SharedCore.call(["op": "compInvite", "host": host])
        guard let qr = r["qr"] as? String else { error = r["error"] as? String; return }
        let f = CIFilter.qrCodeGenerator(); f.message = Data(qr.utf8); f.correctionLevel = "M"
        if let out = f.outputImage?.transformed(by: .init(scaleX: 8, y: 8)) {
            let rep = NSCIImageRep(ciImage: out); let img = NSImage(size: rep.size); img.addRepresentation(rep); qrImage = img
        }
    }
    func revoke(_ id: String) { SharedCore.call(["op": "compRevoke", "id": id]); refreshDevices() }

    private func tick(_ m: AppModel) {
        let rows = m.tasks.all.filter { !$0.state.isTerminal || $0.id == m.tasks.all.last?.id }.suffix(12).map {
            ["id": $0.id, "title": String($0.objective.prefix(120)), "status": $0.state.rawValue, "progress": 0.0, "detail": Beta2Runtime.shared.progress[$0.id] ?? ""] as [String: Any]
        }
        SharedCore.call(["op": "compPublish", "tasks": rows])
        for id in (SharedCore.call(["op": "compCancels"])["ids"] as? [String]) ?? [] { Beta2Runtime.shared.cancel(id) }
        if let p = Beta2Runtime.shared.pendingApproval, !watching.contains(p.task), hasDevices { watch(p.task, p.why, m) }
        if devices.count != ((SharedCore.call(["op": "compDevices"])["devices"] as? [Any])?.count ?? 0) { refreshDevices() }
    }

    /// Mirrors a pending approval to the phone; the first decision wins, expiry fails closed.
    private func watch(_ task: String, _ why: String, _ m: AppModel) {
        watching.insert(task)
        let id = SharedCore.call(["op": "compRequest", "summary": why, "ttlMs": 300_000])["id"] as? String ?? ""
        Task { @MainActor in
            defer { watching.remove(task) }
            while Beta2Runtime.shared.pendingApproval?.task == task {
                switch SharedCore.call(["op": "compState", "id": id])["state"] as? String {
                case "approved": Beta2Runtime.shared.approvePending(m); return
                case "rejected": Beta2Runtime.shared.denyPending(m); return
                case "expired", "unknown": return
                default: try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
    }
}

struct CompanionPanel: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var c = CompanionBridge.shared
    var body: some View {
        Heading(kicker: "ANDROID", title: "Phone companion", sub: "Approve consequential actions, watch progress and cancel tasks from your phone. Traffic is end-to-end encrypted; invitations expire after 5 minutes.")
        Button("Show pairing QR") { c.makeInvite() }.buttonStyle(PearlButton())
        if let img = c.qrImage { Image(nsImage: img).interpolation(.none).resizable().frame(width: 220, height: 220) }
        if let e = c.error { Text(e).font(T.caption).foregroundStyle(T.muted) }
        ForEach(Array(c.devices.enumerated()), id: \.offset) { _, d in
            HStack { Text(d["name"] as? String ?? "Device").font(T.body); Spacer()
                Button("Revoke") { c.revoke(d["id"] as? String ?? "") }.buttonStyle(.link) }
        }
    }
}
