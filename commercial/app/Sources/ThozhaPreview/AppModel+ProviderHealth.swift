import SwiftUI
import ThozhaCore
import ThozhaAX

/// Provider discovery, independent capability health and truthful planner-unavailable results.
extension AppModel {
    /// Discovers usable Gemini models (free metadata call) and the local Ollama runtime, then
    /// refreshes capability health. Safe to call repeatedly; never performs inference.
    func refreshProviderHealth() async {
        let health = CapabilityHealth.shared
        if operatingMode != .offline {
            if let key = secrets.get("gemini"), !key.isEmpty {
                switch await GeminiModelCatalog.shared.discover(key: key) {
                case .success:
                    let planning = GeminiModelCatalog.shared.planningModels
                    if planning.isEmpty {
                        health.failure(.planning, kind: .modelUnavailable, provider: "Gemini",
                                       detail: "This API key lists no text-planning Gemini models.")
                    } else if !geminiInferenceAllowed {
                        health.degraded(.planning, provider: "Gemini", model: planning.first,
                                        detail: "Models discovered; confirm the Free tier in Setup to enable planning.")
                    } else if health.status(.planning).state != .available {
                        let configured = GeminiProvider.defaultModel
                        let note = GeminiModelCatalog.shared.isKnownUnavailable(configured)
                            ? "Configured model \(configured) isn't available; using \(planning[0])." : "Ready."
                        health.degraded(.planning, provider: "Gemini", model: planning.first, detail: note + " Not yet confirmed by a request.")
                    }
                case .failure(let kind):
                    health.failure(.planning, kind: kind, provider: "Gemini")
                }
            } else {
                health.failure(.planning, kind: .missingCredentials, provider: "Gemini")
            }
        }
        // Optional OpenAI fallback: only counted after a real authenticated check (models list, no charge).
        if credentialIsPresent("openai") {
            if verified["key.openai"] != "ok" { _ = await validateStoredKey("openai") }
            if verified["key.openai"] == "ok", health.status(.planning).state == .unavailable {
                health.degraded(.planning, provider: "OpenAI", model: nil,
                                detail: "Gemini planning unavailable; OpenAI key verified and used as the fallback planner.")
            }
        }
        await Beta2Runtime.shared.probeLocal(self)
        if let local = LocalRuntimeProbe.effectiveModel(selected: config.localReasoningModel, status: Beta2Runtime.shared.localStatus) {
            // Keep a confirmed inference result for the same model; otherwise it is only "installed".
            let s = health.status(.localModel)
            if !(s.state == .available && s.model == local) {
                health.degraded(.localModel, provider: "Ollama", model: local, detail: "Installed on this Mac; used when cloud planning is unavailable.")
            }
        } else {
            health.failure(.localModel, kind: .notConfigured, provider: "Ollama",
                           detail: Beta2Runtime.shared.localStatus?.detail ?? "Ollama isn't running.")
        }
        health.success(.execution, provider: "On-device", model: nil,
                       detail: AXEnvironment.trusted ? "Accessibility granted." : "Accessibility permission required.")
        if !AXEnvironment.trusted { health.failure(.execution, kind: .accessDenied, provider: "macOS", detail: "Accessibility permission is required.") }
        refresh()
    }

    /// Non-nil when no planner can run right now. The voice model receives the real failure
    /// so it cannot promise execution.
    func planningUnavailableResult() -> [String: Any]? {
        let localReady = LocalRuntimeProbe.effectiveModel(selected: config.localReasoningModel, status: Beta2Runtime.shared.localStatus) != nil
        let planning = CapabilityHealth.shared.status(.planning)
        let cloudUsable = geminiInferenceAllowed && planning.state != .unavailable
        // A validated OpenAI key is a real fallback planner; an unvalidated one is not counted.
        let openAIReady = verified["key.openai"] == "ok" && credentialIsPresent("openai")
        guard !cloudUsable, !localReady, !openAIReady else { return nil }
        let reason = planning.failure?.userMessage ?? (geminiInferenceAllowed ? "Task planning is unavailable." : "Gemini planning isn't enabled.")
        let msg = "I can't run that task right now. \(reason) No local model is installed as a fallback."
        return ["status": "unavailable", "available": false, "capability": "planning",
                "failure": planning.failure?.rawValue ?? "not_configured", "user_message": msg,
                "note": "Execution did NOT start. Tell the user exactly this, briefly: \(msg) Do not promise or imply the action will happen."]
    }

    /// Records a finished loop's provider failure so the next request routes around it.
    func recordPlannerOutcome(_ text: String, failed: Bool) {
        if failed, text.localizedCaseInsensitiveContains("planner unavailable") || text.localizedCaseInsensitiveContains("verifier unavailable") {
            CapabilityHealth.shared.failure(.planning, kind: ProviderFailureKind.classify(text: text), provider: "Shared core",
                                            detail: String(Redactor.redact(text).prefix(160)))
        }
    }
}

/// Offline model setup shared by onboarding and Settings: hardware-aware recommendation,
/// explicitly authorized download with progress/cancel, and a real inference check.
struct LocalModelSetupView: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var rt = Beta2Runtime.shared
    @State private var pullTask: Task<Void, Never>?
    @State private var pulling: String?
    @State private var progress: Double?
    @State private var status = ""
    @State private var confirm: LocalModelAdvisor.Recommendation?
    @State private var verifying = false

    private var ramGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }
    private var appleSilicon: Bool {
        #if arch(arm64)
        true
        #else
        false
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Offline model (optional)").font(T.body)
            if let s = rt.localStatus, s.reachable {
                let recs = LocalModelAdvisor.recommend(physicalMemoryGB: ramGB, appleSilicon: appleSilicon, installed: s.models)
                Text(String(format: "This Mac: %.0f GB memory%@. Suggested:", ramGB, appleSilicon ? ", Apple Silicon" : ""))
                    .font(T.caption).foregroundStyle(T.muted)
                ForEach(recs, id: \.model) { r in
                    HStack {
                        Text("\(r.model) — \(r.reason)").font(T.caption)
                        Spacer()
                        if !r.reason.hasPrefix("Installed") {
                            Button("Download…") { confirm = r }.disabled(pulling != nil)
                        }
                    }
                }
                if let pulling {
                    HStack {
                        if let progress { ProgressView(value: progress).frame(width: 200) } else { ProgressView().controlSize(.small) }
                        Text("\(pulling): \(status)").font(T.caption).foregroundStyle(T.muted)
                        Button("Cancel") { pullTask?.cancel() }
                    }
                }
                if let model = LocalRuntimeProbe.effectiveModel(selected: m.config.localReasoningModel, status: s) {
                    Button(verifying ? "Testing…" : "Test \(model)") {
                        verifying = true
                        Task {
                            let r = await LocalModelManager().verifyInference(model: model)
                            if r.ready { CapabilityHealth.shared.success(.localModel, provider: "Ollama", model: model, detail: r.detail) }
                            else { CapabilityHealth.shared.failure(.localModel, kind: .serverError, provider: "Ollama", detail: r.detail) }
                            status = r.detail; verifying = false; m.refresh()
                        }
                    }.disabled(verifying)
                }
                if pulling == nil, !status.isEmpty { Text(status).font(T.caption).foregroundStyle(T.muted) }
            } else {
                Text(rt.localStatus?.detail ?? "Ollama not detected. Install it from ollama.com to use Thozha offline; you can skip this.")
                    .font(T.caption).foregroundStyle(T.muted)
                Button("Detect Ollama") { Task { await m.refreshProviderHealth() } }
            }
        }
        .alert("Download \(confirm?.model ?? "")?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button("Download") { if let c = confirm { start(c.model) }; confirm = nil }
            Button("Cancel", role: .cancel) { confirm = nil }
        } message: {
            Text(String(format: "About %.1f GB will be downloaded by Ollama from its model library. Nothing downloads without this confirmation.", confirm?.approxGB ?? 0))
        }
    }

    private func start(_ model: String) {
        pulling = model; progress = nil; status = "starting"
        pullTask = Task {
            do {
                try await LocalModelManager().pull(model: model) { f, s in
                    Task { @MainActor in progress = f; status = s }
                }
                status = "Downloaded. Testing…"
                await m.refreshProviderHealth()
                let r = await LocalModelManager().verifyInference(model: model)
                status = r.detail
                if r.ready { m.configure { $0.localReasoningModel = model }
                    CapabilityHealth.shared.success(.localModel, provider: "Ollama", model: model, detail: r.detail) }
            } catch is CancellationError {
                status = "Download cancelled."
            } catch {
                status = Task.isCancelled ? "Download cancelled." : "Download failed: \(String(describing: error).prefix(120))"
            }
            pulling = nil; m.refresh()
        }
    }
}

/// Settings › Intelligence: which capabilities work right now, and why not.
struct ProviderHealthPanel: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var rt = Beta2Runtime.shared
    @State private var checking = false

    var body: some View {
        let statuses = m.revision >= 0 ? CapabilityHealth.shared.all : [:]
        Heading(kicker: "PROVIDERS", title: "Capability health", sub: "Each capability is tracked separately, so working voice never hides a broken planner.")
        GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(ProviderCapability.allCases, id: \.self) { cap in
                    let s = statuses[cap] ?? CapabilityStatus()
                    HStack(alignment: .top, spacing: 8) {
                        Circle().fill(color(s.state)).frame(width: 8, height: 8).padding(.top, 5)
                            .accessibilityLabel(s.state.rawValue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(cap.displayName) — \(label(s.state))").font(T.body)
                            Text([s.provider, s.model].compactMap { $0 }.joined(separator: " · ") + (s.provider == nil ? "" : " — ") + s.detail)
                                .font(T.caption).foregroundStyle(T.muted)
                        }
                    }
                }
                let models = GeminiModelCatalog.shared.planningModels
                if !models.isEmpty {
                    Text("Discovered Gemini planning models: \(models.prefix(5).joined(separator: ", "))").font(T.caption).foregroundStyle(T.muted)
                }
                if let s = rt.localStatus, s.reachable, !LocalRuntimeProbe.chatModels(s.models).isEmpty {
                    Picker("Offline model", selection: Binding(
                        get: { LocalRuntimeProbe.effectiveModel(selected: m.config.localReasoningModel, status: s) ?? "" },
                        set: { v in
                            let previous = LocalRuntimeProbe.effectiveModel(selected: m.config.localReasoningModel, status: s)
                            m.configure { $0.localReasoningModel = v.isEmpty ? nil : v }
                            Task {
                                if let previous, previous != v { await LocalModelManager().unload(model: previous) }  // free memory
                                await m.refreshProviderHealth()
                            }
                        })) {
                        ForEach(LocalRuntimeProbe.chatModels(s.models), id: \.self) { Text($0).tag($0) }
                    }.frame(width: 360)
                }
                LocalModelSetupView()
                Button(checking ? "Checking…" : "Check providers") {
                    checking = true
                    Task { await m.refreshProviderHealth(); checking = false }
                }.buttonStyle(PearlButton()).disabled(checking)
            }
        }
    }

    private func color(_ s: CapabilityStatus.State) -> Color {
        switch s { case .available: .green; case .degraded: .yellow; case .unavailable: .red; case .unknown: .gray }
    }
    private func label(_ s: CapabilityStatus.State) -> String {
        switch s { case .available: "working"; case .degraded: "ready (unconfirmed)"; case .unavailable: "unavailable"; case .unknown: "not checked" }
    }
}
