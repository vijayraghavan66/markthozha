import SwiftUI
import ThozhaCore

struct SkillRunSheet: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    let skill: Skill
    @State private var values: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(skill.name).font(T.title)
            Text("Run the reviewed workflow in \(skill.app). Normal action confirmations still apply.").font(T.caption)
            ForEach(Array(Set(skill.parameters)).sorted(), id: \.self) { parameter in
                TextField(parameter, text: Binding(get: { values[parameter] ?? "" }, set: { values[parameter] = $0 }))
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Run workflow") {
                    m.runSkill(skill, args: values, conversation: m.currentID); dismiss()
                }.buttonStyle(PearlButton(prominent: true))
                    .disabled(skill.parameters.contains { values[$0, default: ""].isEmpty })
            }
        }.padding(22).frame(width: 460)
    }
}

struct SkillEditSheet: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    let skill: Skill
    @State private var name: String
    @State private var steps: [PlanStep]
    @State private var error: String?
    init(skill: Skill) {
        self.skill = skill
        _name = State(initialValue: skill.name); _steps = State(initialValue: skill.steps)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review workflow · \(skill.app)").font(T.title)
            Text("Use {parameter} in typed text to request a value at run time. Optional evidence must be a fact Thozha can observe after the step. A changed workflow requires approval again.").font(T.caption)
            TextField("Workflow name", text: $name)
            ScrollView {
                VStack(alignment: .leading) {
                    ForEach(steps.indices, id: \.self) { index in
                        if steps.indices.contains(index) { stepEditor(index) }
                    }
                }
            }.frame(minHeight: 200, maxHeight: 420)
            if let error { Text(error).foregroundStyle(T.danger) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save as draft") {
                    do { try m.skills.saveDraft(skill, name: name, steps: steps); m.refresh(); dismiss() }
                    catch let SkillError.invalidImport(reason) { error = reason }
                    catch let problem as PlanProblem { error = problem.description }
                    catch { self.error = error.localizedDescription }
                }.buttonStyle(PearlButton(prominent: true))
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width: 660)
    }

    private func stepEditor(_ index: Int) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Text("\(index + 1). \(steps[index].action)")
                TextField("Semantic target", text: $steps[index].target)
            }
            if steps[index].action == "type" {
                TextField("Typed text or {parameter}", text: Binding(get: { steps[index].text ?? "" }, set: { steps[index].text = $0 }))
            }
            TextField("Expected observation (optional)", text: Binding(get: { steps[index].expect ?? "" }, set: { steps[index].expect = $0.isEmpty ? nil : $0 }))
        }.padding(.vertical, 4)
    }
}
