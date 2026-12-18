import SwiftUI
import ThozhaCore

struct MemoryReview: Identifiable {
    let id = UUID()
    var kind: MemoryItem.Kind
    var text: String
    var conversation: String? = nil
    var original: MemoryItem? = nil
}

struct MemoryView: View {
    @EnvironmentObject var m: AppModel
    @State private var search = ""
    @State private var filter: MemoryItem.Kind?
    @State private var editor: MemoryReview?
    @State private var deleting: MemoryItem?
    @State private var error: String?
    @State private var confirmDeleteAll = false

    var body: some View {
        let records = m.memory.search(search).filter { filter == nil || $0.kind == filter }
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(title: "Memory & instructions", subtitle: "Saved context is shared across chats. Local-only records are excluded from provider memory context; chat messages are separate. Instructions never grant permissions.")
            HStack {
                TextField("Search by topic or content", text: $search).textFieldStyle(.roundedBorder)
                Picker("Kind", selection: $filter) {
                    Text("All").tag(nil as MemoryItem.Kind?)
                    ForEach([MemoryItem.Kind.fact, .preference, .instruction], id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
                }
                Button("Add record") { editor = MemoryReview(kind: .fact, text: "") }.buttonStyle(PearlButton(prominent: true))
            }
            HStack {
                Picker("Keep records", selection: Binding(get: { m.memory.retention.days ?? 0 },
                                                          set: { m.memory.setRetention(days: $0 == 0 ? nil : $0); m.refresh() })) {
                    Text("Until deleted").tag(0)
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                    Text("1 year").tag(365)
                }.frame(maxWidth: 260)
                Spacer()
                Button("Delete all…", role: .destructive) { confirmDeleteAll = true }.disabled(m.memory.all.isEmpty)
            }
            .confirmationDialog("Permanently delete every memory record and its history?", isPresented: $confirmDeleteAll) {
                Button("Delete all", role: .destructive) { m.memory.forgetAll(); m.refresh() }
            }
            if let review = m.memoryReview {
                HStack {
                    Text("A chat request is waiting for review.")
                    Button("Review") { editor = review }
                    Button("Dismiss") { m.memoryReview = nil }
                }
            }
            if let error { ErrorNotice(message: error, retry: { self.error = nil; m.refresh() }) }
            if records.isEmpty {
                if m.memory.all.isEmpty {
                    EmptyState(icon: "brain", title: "Nothing remembered yet",
                               detail: "Facts, preferences and instructions you save will appear here. You review everything before it is stored.",
                               action: (label: "Add record", run: { editor = MemoryReview(kind: .fact, text: "") }))
                } else {
                    EmptyState(icon: "magnifyingglass", title: "No matching records",
                               detail: "Try a different search or clear the kind filter.",
                               action: (label: "Clear filters", run: { search = ""; filter = nil }))
                }
            }
            List(records) { item in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(item.topic).font(.headline)
                        Text([item.kind.rawValue, item.sensitive ? "local only" : "provider context", item.revoked ? "revoked" : nil].compactMap { $0 }.joined(separator: " · ")).font(T.caption).foregroundStyle(T.muted)
                        Spacer()
                        Button(item.revoked ? "Review restore" : "Edit") { editor = MemoryReview(kind: item.kind, text: item.text, original: item) }
                        if !item.revoked { Button("Revoke") { remove(item, permanently: false) } }
                        Button("Delete…", role: .destructive) { deleting = item }
                    }
                    Text(item.text).strikethrough(item.revoked).textSelection(.enabled)
                    Text("\(item.sourceConversation == nil ? "Workspace" : "Chat request") · Updated \(item.updated.formatted())").font(T.caption).foregroundStyle(T.muted)
                    if !item.history.isEmpty {
                        DisclosureGroup("Version history (\(item.history.count))") {
                            ForEach(Array(item.history.reversed().enumerated()), id: \.offset) { _, version in
                                Text("\(version.at.formatted()) · \(version.note)\n\(version.text)").textSelection(.enabled)
                            }
                        }
                    }
                }.padding(.vertical, 4)
                .transition(.opacity)
            }.scrollContentBackground(.hidden)
            .motion(T.spring, value: records.map(\.id))
        }.padding(20)
            .sheet(item: $editor) { review in
                MemoryEditor(review: review) {
                    if m.memoryReview?.id == review.id { m.memoryReview = nil }
                    m.refresh()
                }
            }
            .confirmationDialog("Permanently delete this record and its history?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
                Button("Permanently delete", role: .destructive) { remove(item, permanently: true) }
            }
    }

    private func remove(_ item: MemoryItem, permanently: Bool) {
        do { try m.memory.removeReviewed(item, permanently: permanently); error = nil; m.refresh() }
        catch { self.error = error.localizedDescription }
    }
}

private struct MemoryEditor: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    let review: MemoryReview
    let onSave: () -> Void
    @State private var kind: MemoryItem.Kind
    @State private var text: String
    @State private var topic: String
    @State private var localOnly: Bool
    @State private var error: String?

    init(review: MemoryReview, onSave: @escaping () -> Void) {
        self.review = review; self.onSave = onSave
        _kind = State(initialValue: review.kind); _text = State(initialValue: review.text)
        _topic = State(initialValue: review.original?.topic ?? MemoryStore.topicKey(review.text))
        _localOnly = State(initialValue: review.original?.sensitive ?? true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review memory").font(T.title)
            Picker("Kind", selection: $kind) {
                ForEach([MemoryItem.Kind.fact, .preference, .instruction], id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            TextField("Topic (used to detect conflicts)", text: $topic).textFieldStyle(.roundedBorder)
            TextEditor(text: $text).frame(minHeight: 125).accessibilityLabel("Memory content")
            Toggle("Keep this record local only", isOn: $localOnly)
            Text("Disable Local only to use this record as provider context. For active voice sessions, start a new session to refresh context.").font(T.caption).foregroundStyle(T.muted)
            if let error { Text(error).foregroundStyle(T.danger) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save reviewed record") {
                    do {
                        try m.memory.saveReviewed(original: review.original, kind: kind, topic: topic, text: text, localOnly: localOnly, conversation: review.conversation)
                        onSave(); dismiss()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(PearlButton(prominent: true))
            }
        }.padding(22).frame(width: 520)
    }
}
