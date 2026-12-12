import AppKit
import ThozhaCore
import ThozhaAX
/// `savepanel` mode: deterministic save-panel drive through the production AX environment (no model).
func savePanelProbe() async {
    let ax = AXEnvironment()
    let name = "probe-\(Int(Date().timeIntervalSince1970)).txt"
    let steps: [PlanStep] = [.init(action: "menu", target: "Format > Make Plain Text"), .init(action: "press", target: "OK"), .init(action: "key", target: "", text: "cmd+s"),
                             .init(action: "type", target: "", text: name), .init(action: "key", target: "", text: "cmd+shift+g"),
                             .init(action: "type", target: "", text: "~/Desktop/ThozhaAcceptance"), .init(action: "key", target: "", text: "return"),
                             .init(action: "key", target: "", text: "return")]
    var log: [String] = []
    for s in steps {
        guard let o = try? await ax.observe(app: "TextEdit") else { log.append("observe failed"); break }
        if s.action == "menu" && o.menus[s.target] != true { log.append("skip \(s.target)"); continue }
        let el = s.action == "press" ? ObjectiveEngine.resolve(s.target, in: o) : nil
        if s.action == "press" && el == nil { log.append("no \(s.target)"); continue }
        let ok = (try? await ax.perform(s, on: el, in: o)) ?? false
        log.append("\(s.action) \(s.target)\(s.text ?? "") → \(ok)")
        try? await Task.sleep(nanoseconds: 500_000_000)
    }
    try? await Task.sleep(nanoseconds: 800_000_000)
    report["log"] = log
    report["exists"] = FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Desktop/ThozhaAcceptance/\(name)")
}
