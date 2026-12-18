import AVFoundation
import Speech
import SwiftUI
import ThozhaCore

/// On-device meeting transcription. Uses `requiresOnDeviceRecognition` only — never Apple's
/// servers — and refuses to open the microphone while voice already owns it.
@MainActor
final class MeetingRecorder: ObservableObject {
    static let shared = MeetingRecorder()
    @Published private(set) var listening = false
    @Published private(set) var partial = ""
    @Published private(set) var level: Float = 0
    @Published var problem: String?
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var meetingID: String?
    private weak var store: MeetingStore?

    func start(meeting: String, store: MeetingStore, micInUse: Bool) async {
        guard !listening else { return }
        problem = nil
        if micInUse { problem = "Turn voice off first — the microphone is already in use."; return }
        let auth = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        guard auth == .authorized else { problem = "Allow Speech Recognition in System Settings to transcribe meetings."; return }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { problem = "Allow microphone access in System Settings."; return }
        guard let r = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              r.supportsOnDeviceRecognition else {
            problem = "On-device transcription isn't available for this language. Download it in System Settings › Keyboard › Dictation."; return
        }
        meetingID = meeting; self.store = store
        begin(r)
    }

    private func begin(_ r: SFSpeechRecognizer) {
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = true
        request = req
        let input = engine.inputNode, format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self, weak req] buf, _ in
            req?.append(buf)
            let lvl = MeetingRecorder.rms(buf)
            Task { @MainActor in self?.level = lvl }
        }
        do { engine.prepare(); try engine.start() } catch {
            input.removeTap(onBus: 0); problem = "Microphone could not start: \(error.localizedDescription)"; return
        }
        listening = true
        task = r.recognitionTask(with: req) { [weak self] result, error in
            Task { @MainActor in self?.handle(result, error, r) }
        }
    }

    private func handle(_ result: SFSpeechRecognitionResult?, _ error: Error?, _ r: SFSpeechRecognizer) {
        if let result {
            partial = result.bestTranscription.formattedString
            if result.isFinal { commit(); restart(r) }
        } else if error != nil, listening {
            commit(); restart(r)   // recognizer sessions end after ~1 min; continue seamlessly
        }
    }

    private func commit() {
        let text = partial; partial = ""
        guard let id = meetingID, let store, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do { try store.append(id, text: text) } catch { stop() }
    }

    private func restart(_ r: SFSpeechRecognizer) {
        guard listening else { return }
        teardown(); begin(r)
    }

    private func teardown() {
        task?.cancel(); task = nil
        request?.endAudio(); request = nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
    }

    nonisolated static func rms(_ b: AVAudioPCMBuffer) -> Float {
        guard let ch = b.floatChannelData?[0], b.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(b.frameLength) { sum += ch[i] * ch[i] }
        return (sum / Float(b.frameLength)).squareRoot()
    }

    func stop() {
        if listening { commit() }
        teardown(); listening = false; level = 0; meetingID = nil
    }
}

struct MeetingView: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject private var rec = MeetingRecorder.shared
    @State private var title = ""
    @State private var consent = false
    @State private var selected: String?
    @State private var tick = 0
    @State private var confirmDeleteAll = false

    var body: some View {
        let meetings = m.meetings.all
        let current = selected.flatMap { m.meetings.get($0) } ?? meetings.first
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(title: "Meetings", subtitle: "Transcribed on this Mac only. Decisions and action items are found locally; nothing is shared or delegated until you approve it.")
            startCard
            if let p = rec.problem { Text(p).font(T.caption).foregroundStyle(T.amber) }
            if meetings.isEmpty {
                EmptyState(icon: "person.2.wave.2", title: "No meetings yet", detail: "Start one above after telling everyone it will be transcribed.")
            } else {
                HStack(alignment: .top, spacing: 14) {
                    List(meetings, selection: $selected) { mt in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mt.title).font(T.body)
                            Text(mt.started.formatted(date: .abbreviated, time: .shortened) + (mt.state == .recording ? " · live" : ""))
                                .font(T.caption).foregroundStyle(mt.state == .recording ? T.amber : T.muted)
                        }.tag(mt.id)
                    }.frame(width: 220).scrollContentBackground(.hidden)
                    if let current { detail(current) }
                }
                HStack { Spacer(); Button("Delete all meetings…", role: .destructive) { confirmDeleteAll = true }.font(T.caption) }
            }
        }
        .padding(20)
        .id(tick)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in if rec.listening { tick &+= 1 } }
        .confirmationDialog("Delete every meeting transcript?", isPresented: $confirmDeleteAll) {
            Button("Delete all", role: .destructive) { rec.stop(); m.meetings.deleteAll(); selected = nil; tick &+= 1 }
        }
    }

    private var startCard: some View {
        HStack(spacing: 12) {
            if rec.listening {
                Circle().fill(T.danger).frame(width: 10, height: 10)
                    .scaleEffect(1 + CGFloat(min(rec.level * 8, 0.8)))
                    .accessibilityLabel("Recording")
                Text(rec.partial.isEmpty ? "Listening…" : rec.partial).font(T.body).lineLimit(1).foregroundStyle(T.muted)
                Spacer()
                Button("End meeting") { endActive() }.keyboardShortcut(.escape, modifiers: [])
            } else {
                TextField("Meeting title", text: $title).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                Toggle("Everyone here knows this meeting is being transcribed", isOn: $consent).font(T.caption)
                Spacer()
                Button("Start") { startNew() }.disabled(!consent).buttonStyle(.borderedProminent)
            }
        }
        .padding(12).background(T.graphite, in: RoundedRectangle(cornerRadius: T.radius))
    }

    private func detail(_ mt: MeetingRecord) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(MeetingExtractor.summary(mt)).font(T.body).textSelection(.enabled)
                if !mt.decisions.isEmpty {
                    SectionHeader(text: "Decisions")
                    ForEach(mt.decisions, id: \.self) { Text("• " + $0).font(T.body) }
                }
                if !mt.actionItems.isEmpty {
                    SectionHeader(text: "Action items")
                    ForEach(mt.actionItems) { item in actionRow(mt, item) }
                }
                SectionHeader(text: "Transcript")
                ForEach(Array(mt.segments.enumerated()), id: \.offset) { _, s in
                    Text(s.text).font(T.body).foregroundStyle(T.pearl.opacity(0.85)).textSelection(.enabled)
                }
                HStack {
                    if mt.state == .paused && !rec.listening { Button("Resume transcription") { resume(mt) } }
                    if mt.state != .recording {
                        Button(mt.savedToMemory ? "Saved to memory" : "Save summary to memory (local only)") {
                            _ = m.meetings.saveToMemory(mt.id, memory: m.memory); tick &+= 1
                        }.disabled(mt.savedToMemory)
                    }
                    Spacer()
                    Button("Delete", role: .destructive) { if mt.state == .recording { rec.stop() }; m.meetings.delete(mt.id); selected = nil; tick &+= 1 }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func actionRow(_ mt: MeetingRecord, _ item: MeetingActionItem) -> some View {
        HStack {
            Text((item.owner.map { "\($0): " } ?? "") + item.text).font(T.body)
                .strikethrough(item.status == .dismissed).foregroundStyle(item.status == .dismissed ? T.muted : T.pearl)
            Spacer()
            switch item.status {
            case .proposed:
                Button("Approve") { try? m.meetings.setItem(mt.id, item: item.id, status: .approved); tick &+= 1 }
                Button("Dismiss") { try? m.meetings.setItem(mt.id, item: item.id, status: .dismissed); tick &+= 1 }
            case .approved:
                Button("Hand to Thozha") { m.delegateMeetingItem(meeting: mt.id, item: item); tick &+= 1 }.buttonStyle(.borderedProminent)
            case .delegated: Text("Sent to assistant").font(T.caption).foregroundStyle(T.ok)
            case .dismissed: EmptyView()
            }
        }.font(T.caption)
    }

    private func startNew() {
        guard let mt = try? m.meetings.start(title: title, consentAffirmed: consent) else {
            rec.problem = "Another meeting is already being transcribed."; return
        }
        selected = mt.id; title = ""; consent = false
        Task { await rec.start(meeting: mt.id, store: m.meetings, micInUse: m.voiceOn || OfflineVoice.shared.listening)
            if !rec.listening { try? m.meetings.setState(mt.id, .paused) }
            tick &+= 1 }
    }

    private func resume(_ mt: MeetingRecord) {
        do { try m.meetings.setState(mt.id, .recording) } catch { rec.problem = "Another meeting is already being transcribed."; return }
        Task { await rec.start(meeting: mt.id, store: m.meetings, micInUse: m.voiceOn || OfflineVoice.shared.listening)
            if !rec.listening { try? m.meetings.setState(mt.id, .paused) }
            tick &+= 1 }
    }

    private func endActive() {
        let id = m.meetings.active?.id
        rec.stop()
        if let id { try? m.meetings.setState(id, .ended) }
        tick &+= 1
    }
}

extension AppModel {
    /// Hands an approved action item to the normal assistant path, where every existing
    /// routing, approval and verification rule applies. Unapproved items are refused.
    func delegateMeetingItem(meeting: String, item: MeetingActionItem) {
        guard item.status == .approved, !busy else { return }
        let ask = "From my meeting: " + item.text
        do { try meetings.setItem(meeting, item: item.id, status: .delegated) } catch { return }
        draft = ask
        send()
    }
}
