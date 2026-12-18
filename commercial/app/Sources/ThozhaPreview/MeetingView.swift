import AVFoundation
import EventKit
import ScreenCaptureKit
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
        do { try store.append(id, text: text, speaker: system.listening ? MeetingAudioSource.microphone.speakerLabel : nil) } catch { stop() }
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
        system.stop()
        teardown(); listening = false; level = 0; meetingID = nil
    }

    /// Remote participants' audio, captured from system output via ScreenCaptureKit
    /// (needs Screen Recording permission) and transcribed on device as "Others".
    let system = SystemAudioTranscriber()

    func startSystemAudio() async {
        guard listening, let id = meetingID, let store else { return }
        await system.start(meeting: id, store: store)
        if let p = system.problem { problem = p }
    }
}

@MainActor
final class SystemAudioTranscriber: NSObject, ObservableObject, SCStreamOutput, SCStreamDelegate {
    @Published private(set) var listening = false
    @Published private(set) var level: Float = 0
    @Published var problem: String?
    private var stream: SCStream?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var partial = ""
    private var meetingID: String?
    private weak var store: MeetingStore?
    private let queue = DispatchQueue(label: "thozha.meeting.systemaudio")

    func start(meeting: String, store: MeetingStore) async {
        guard !listening else { return }
        problem = nil
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            problem = "To hear other participants, allow Screen Recording for Thozha in System Settings, then turn on “Include call audio” again."
            return
        }
        guard let r = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              r.supportsOnDeviceRecognition else { problem = "On-device transcription isn't available for this language."; return }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first else { problem = "No display available for audio capture."; return }
            let cfg = SCStreamConfiguration()
            cfg.capturesAudio = true
            cfg.excludesCurrentProcessAudio = true   // never transcribe Thozha's own speech
            cfg.sampleRate = 16_000
            cfg.channelCount = 1
            cfg.width = 2; cfg.height = 2            // video is unused; keep it minimal
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            let s = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: cfg, delegate: self)
            try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            meetingID = meeting; self.store = store; recognizer = r
            beginRecognition()
            try await s.startCapture()
            stream = s; listening = true
        } catch {
            teardownRecognition()
            problem = "Call audio could not start: \(error.localizedDescription)"
        }
    }

    private func beginRecognition() {
        guard let r = recognizer else { return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = true
        request = req
        task = r.recognitionTask(with: req) { [weak self] result, error in
            Task { @MainActor in self?.handle(result, error) }
        }
    }

    private func handle(_ result: SFSpeechRecognitionResult?, _ error: Error?) {
        if let result {
            partial = result.bestTranscription.formattedString
            if result.isFinal { commit(); restartRecognition() }
        } else if error != nil, listening { commit(); restartRecognition() }
    }

    private func commit() {
        let text = partial; partial = ""
        guard let id = meetingID, let store, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        try? store.append(id, text: text, speaker: MeetingAudioSource.system.speakerLabel)
    }

    private func restartRecognition() { guard listening else { return }; teardownRecognition(); beginRecognition() }
    private func teardownRecognition() { task?.cancel(); task = nil; request?.endAudio(); request = nil }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, let pcm = Self.pcm(sb) else { return }
        let lvl = MeetingRecorder.rms(pcm)
        Task { @MainActor in self.request?.append(pcm); self.level = lvl }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            self.commit(); self.listening = false; self.teardownRecognition(); self.stream = nil
            self.problem = "Call audio stopped: \(error.localizedDescription)"
        }
    }

    nonisolated static func pcm(_ sb: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let desc = sb.formatDescription, let asbd = desc.audioStreamBasicDescription,
              let fmt = AVAudioFormat(standardFormatWithSampleRate: asbd.mSampleRate, channels: max(1, asbd.mChannelsPerFrame)) else { return nil }
        let frames = AVAudioFrameCount(sb.numSamples)
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames) else { return nil }
        buf.frameLength = frames
        let st = CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(frames), into: buf.mutableAudioBufferList)
        return st == noErr ? buf : nil
    }

    func stop() {
        guard listening || stream != nil else { return }
        commit()
        let s = stream; stream = nil; listening = false; level = 0
        teardownRecognition(); meetingID = nil
        Task { try? await s?.stopCapture() }
    }
}

/// Reads today's calendar to title meetings, prefill attendees and surface call links.
/// Read-only; access is requested only when the user taps “Use calendar”.
@MainActor
final class MeetingCalendar: ObservableObject {
    static let shared = MeetingCalendar()
    private let store = EKEventStore()
    @Published private(set) var current: MeetingCalendarEvent?
    @Published var problem: String?

    var authorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func connect() async {
        problem = nil
        if !authorized {
            let ok = (try? await store.requestFullAccessToEvents()) ?? false
            guard ok else { problem = "Allow Calendars access in System Settings › Privacy & Security to use your schedule."; return }
        }
        refresh()
    }

    func refresh(now: Date = Date()) {
        guard authorized else { current = nil; return }
        let pred = store.predicateForEvents(withStart: now.addingTimeInterval(-6 * 3600), end: now.addingTimeInterval(3600), calendars: nil)
        let events = store.events(matching: pred).filter { !$0.isAllDay }.map {
            MeetingCalendarEvent(title: $0.title ?? "Meeting", start: $0.startDate, end: $0.endDate,
                                 attendees: ($0.attendees ?? []).compactMap { $0.name }, location: $0.location, notes: $0.notes)
        }
        current = MeetingCalendarMatcher.current(events, now: now)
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
    @State private var includeCallAudio = false
    @ObservedObject private var cal = MeetingCalendar.shared

    var body: some View {
        let meetings = m.meetings.all
        let current = selected.flatMap { m.meetings.get($0) } ?? meetings.first
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(title: "Meetings", subtitle: "Transcribed on this Mac only. Decisions and action items are found locally; nothing is shared or delegated until you approve it.")
            if !rec.listening { calendarCard }
            startCard
            if let p = rec.problem ?? cal.problem { Text(p).font(T.caption).foregroundStyle(T.amber) }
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
        .onAppear { cal.refresh() }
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
                if rec.system.listening {
                    Label("Call audio", systemImage: "speaker.wave.2.fill").font(T.caption).foregroundStyle(T.ok)
                        .opacity(0.5 + Double(min(rec.system.level * 10, 0.5)))
                }
                Spacer()
                Button("End meeting") { endActive() }.keyboardShortcut(.escape, modifiers: [])
            } else {
                TextField("Meeting title", text: $title).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Everyone here knows this meeting is being transcribed", isOn: $consent).font(T.caption)
                    Toggle("Include call audio (other participants)", isOn: $includeCallAudio).font(T.caption)
                        .help("Transcribes what you hear from Zoom, Meet, Teams and other apps. Needs Screen Recording permission.")
                }
                Spacer()
                Button("Start") { startNew() }.disabled(!consent).buttonStyle(.borderedProminent)
            }
        }
        .padding(12).background(T.graphite, in: RoundedRectangle(cornerRadius: T.radius))
    }

    @ViewBuilder private var calendarCard: some View {
        if let e = cal.current {
            HStack(spacing: 10) {
                Image(systemName: "calendar").foregroundStyle(T.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.title).font(T.body)
                    Text(e.start.formatted(date: .omitted, time: .shortened) + "–" + e.end.formatted(date: .omitted, time: .shortened)
                         + (e.attendees.isEmpty ? "" : " · \(e.attendees.count) attendees")).font(T.caption).foregroundStyle(T.muted)
                }
                Spacer()
                if let link = MeetingCalendarMatcher.joinLink(e) {
                    Button("Join call") { NSWorkspace.shared.open(link) }
                        .help("Opens the call in its own app. You join as yourself.")
                }
                Button("Use for notes") { title = e.title }
            }.padding(10).background(T.graphite.opacity(0.6), in: RoundedRectangle(cornerRadius: T.radius))
        } else if !cal.authorized {
            HStack {
                Text("Connect your calendar to name meetings and list attendees automatically.").font(T.caption).foregroundStyle(T.muted)
                Spacer()
                Button("Use calendar") { Task { await cal.connect() } }.font(T.caption)
            }
        }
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
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let sp = s.speaker {
                            Text(sp).font(T.caption).foregroundStyle(sp == "Me" ? T.ok : T.amber).frame(width: 48, alignment: .leading)
                        }
                        Text(s.text).font(T.body).foregroundStyle(T.pearl.opacity(0.85)).textSelection(.enabled)
                    }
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
        let event = cal.current.flatMap { $0.title == title ? $0 : nil }
        let sources: [MeetingAudioSource] = includeCallAudio ? [.microphone, .system] : [.microphone]
        guard let mt = try? m.meetings.start(title: title, consentAffirmed: consent, attendees: event?.attendees ?? [], sources: sources) else {
            rec.problem = "Another meeting is already being transcribed."; return
        }
        selected = mt.id; title = ""; consent = false
        Task { await rec.start(meeting: mt.id, store: m.meetings, micInUse: m.voiceOn || OfflineVoice.shared.listening)
            if !rec.listening { try? m.meetings.setState(mt.id, .paused) }
            else if sources.contains(.system) { await rec.startSystemAudio() }
            tick &+= 1 }
    }

    private func resume(_ mt: MeetingRecord) {
        do { try m.meetings.setState(mt.id, .recording) } catch { rec.problem = "Another meeting is already being transcribed."; return }
        Task { await rec.start(meeting: mt.id, store: m.meetings, micInUse: m.voiceOn || OfflineVoice.shared.listening)
            if !rec.listening { try? m.meetings.setState(mt.id, .paused) }
            else if mt.sources?.contains(.system) == true { await rec.startSystemAudio() }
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
