import Foundation
import ThozhaCore
import ThozhaAX

// Teach Once driver. Observation runs ONLY while an explicitly started demonstration is active,
// only for the apps the user named, at a bounded 1 Hz cadence, and stops automatically at the
// session limit. Result is a proposed (unreviewed) skill that must be approved before it can run.
extension AppModel {
    @discardableResult
    func startDemonstration(apps: [String]) -> String {
        do { try demonstration.start(apps: apps) } catch {
            return (error as? SkillError).map { "\($0)" } ?? "Couldn't start the demonstration."
        }
        let session = demonstration
        Task.detached(priority: .utility) {
            let env = AXEnvironment()
            var last: Observation?
            while session.isRecording {
                if let front = try? await env.observe(app: nil), !front.ownedByAssistant {
                    if let last { session.observe(before: last, after: front) }
                    last = front
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        return "Demonstration started for \(apps.joined(separator: ", ")). Only those apps are observed; say stop when done."
    }

    func stopDemonstration(name: String) -> String {
        let steps = demonstration.stop()
        do {
            let s = try DemonstrationSession.draft(name: name, steps: steps, into: skills)
            return "Saved “\(s.name)” as a draft with \(s.steps.count) steps and \(s.parameters.count) inputs. Review and approve it in Skills before running."
        } catch {
            return (error as? SkillError).map { "\($0)" } ?? "Nothing usable was demonstrated."
        }
    }
}
