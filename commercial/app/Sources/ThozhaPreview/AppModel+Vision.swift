import AppKit
import ThozhaCore

extension AppModel {
    /// A Gemini key is required to interpret pixels; no silent fallback to another vendor.
    var visionAvailable: Bool { secrets.get("gemini")?.isEmpty == false }

    /// Authorized one-off capture + Gemini vision. Recorded honestly in the conversation's
    /// task list; the image itself is never persisted.
    func lookAtScreen(_ question: String, conversation: String) async -> [String: Any] {
        let caps = ScreenVision.capabilities(visionAvailable: visionAvailable)
        guard caps.screenRecording else {
            return ["status": "unavailable", "error": "Screen Recording permission is off for Thozha Preview, so I can't see the screen. You can turn it on in System Settings › Privacy & Security › Screen Recording."]
        }
        guard caps.visionAvailable else {
            return ["status": "unavailable", "error": "I can capture the screen, but no Gemini key is configured to interpret it."]
        }
        guard let t = createDurableTask(objective: "Look at screen: \(question.prefix(80))", role: "vision", conversation: conversation) else {
            return ["status": "unavailable", "error": "Task storage is unavailable; no screen was captured or sent."]
        }
        guard markTaskRunningDurably(t, conversation: conversation) else {
            return ["status": "unavailable", "error": "Task state could not be saved; no screen was captured or sent."]
        }
        refresh()
        let started = Date()
        do {
            let scope = ScreenVision.scope(for: question)
            let (jpeg, excluded) = try await ScreenVision.captureJPEG(scope: scope)
            // Visible disclosure: the user always sees when screen pixels were sent externally.
            let note = "Screen capture sent to Gemini (\(scope.rawValue)\(excluded.isEmpty ? "" : "; excluded: \(excluded.joined(separator: ", "))"); not stored)."
            conversations.append(Message(role: .system, text: note), to: conversation)
            lastExternalDisclosure = note
            let r = try await GeminiProvider(secrets: secrets).describe(image: jpeg, question: ProviderBoundary.scrub(question))
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            let text = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw ProviderError.malformed }
            tasks.setState(t.id, .done, result: "Described the screen (\(scope.rawValue), \(jpeg.count / 1024) KB capture, discarded) · \(ms) ms")
            refresh()
            return ["status": "ok", "description": text, "capture_scope": scope.rawValue, "frontmost_app": caps.frontmostApp ?? "", "ms": ms]
        } catch {
            tasks.setState(t.id, .failed, result: "\(error)"); refresh()
            return ["status": "failed", "error": "I couldn't look at the screen: \(error)"]
        }
    }
}
