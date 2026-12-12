import SwiftUI
import AppKit
import ThozhaCore

/// Native Markdown rendering for assistant replies (original). Splits fenced
/// code blocks out as copyable monospaced panels; everything else uses
/// AttributedString's inline Markdown (bold, italic, code, links) per paragraph,
/// with headings and list bullets handled line by line.
enum MarkdownBlock: Equatable {
    case text(String), heading(String, Int), bullet(String), code(String, String)
}

func parseMarkdown(_ s: String) -> [MarkdownBlock] {
    var out: [MarkdownBlock] = []
    var para: [String] = []
    var inCode = false, lang = "", code: [String] = []
    func flush() { if !para.isEmpty { out.append(.text(para.joined(separator: "\n"))); para = [] } }
    for raw in s.components(separatedBy: "\n") {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("```") {
            if inCode { out.append(.code(lang, code.joined(separator: "\n"))); code = []; inCode = false }
            else { flush(); inCode = true; lang = String(line.dropFirst(3)) }
            continue
        }
        if inCode { code.append(raw); continue }
        if line.isEmpty { flush(); continue }
        if let h = line.firstIndex(where: { $0 != "#" }), line.hasPrefix("#"), line[h] == " " {
            flush(); out.append(.heading(String(line[h...]).trimmingCharacters(in: .whitespaces), line.distance(from: line.startIndex, to: h))); continue
        }
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") { flush(); out.append(.bullet(String(line.dropFirst(2)))); continue }
        para.append(line)
    }
    if inCode { out.append(.code(lang, code.joined(separator: "\n"))) }
    flush()
    return out
}

private func inline(_ s: String) -> AttributedString {
    (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
}

struct MarkdownText: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(parseMarkdown(text).enumerated()), id: \.offset) { _, b in
                switch b {
                case .text(let t): Text(inline(t)).lineSpacing(3)
                case .heading(let t, let l): Text(inline(t)).font(.system(size: l <= 1 ? 17 : 15, weight: .semibold)).padding(.top, 4)
                case .bullet(let t): HStack(alignment: .firstTextBaseline, spacing: 8) { Text("•").foregroundStyle(T.muted); Text(inline(t)).lineSpacing(3) }
                case .code(let lang, let c): CodePanel(lang: lang, code: c)
                }
            }
        }.textSelection(.enabled).font(.system(size: 13.5)).tint(T.amber)
    }
}

struct CodePanel: View {
    let lang: String, code: String
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(lang.isEmpty ? "code" : lang).font(.system(size: 10.5, weight: .semibold)).tracking(0.8).foregroundStyle(T.muted)
                Spacer()
                Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(code, forType: .string); copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false } } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc").font(.system(size: 10.5, weight: .medium))
                }.buttonStyle(.plain).foregroundStyle(copied ? T.ok : T.muted).accessibilityLabel("Copy code")
            }.padding(.horizontal, 12).padding(.vertical, 7).background(Color.white.opacity(0.03))
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code).font(.system(size: 12, design: .monospaced)).foregroundStyle(T.pearl.opacity(0.92)).padding(12)
            }
        }
        .background(Color(red: 0.035, green: 0.036, blue: 0.042), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(T.hairline))
    }
}

/// Inline card for a real task message: reads authoritative state from the task store.
struct TaskCard: View {
    @EnvironmentObject var m: AppModel
    let message: Message
    var body: some View {
        let t = message.taskID.flatMap { id in m.revision >= 0 ? m.tasks.get(id) : nil }
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(stateColour(t?.state.rawValue ?? "").opacity(0.14)).frame(width: 28, height: 28)
                Image(systemName: icon(t?.state.rawValue)).font(.system(size: 12, weight: .semibold)).foregroundStyle(stateColour(t?.state.rawValue ?? ""))
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(t?.role.capitalized ?? "Task").font(.system(size: 11, weight: .semibold)).tracking(0.6).foregroundStyle(T.muted)
                    if let t { Text("· \(t.state.rawValue)").font(.system(size: 11)).foregroundStyle(stateColour(t.state.rawValue)) }
                    if let t, !m.tasks.children(of: t.id).isEmpty {
                        Text("· \(m.tasks.children(of: t.id).count) agents").font(.system(size: 11)).foregroundStyle(T.muted)
                    }
                }
                MarkdownText(text: message.text)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(T.graphite.opacity(0.9), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(T.hairline))
    }
    func icon(_ s: String?) -> String {
        switch s { case "done": "checkmark"; case "failed", "interrupted": "exclamationmark"; case "paused": "pause.fill"
        case "running", "verifying": "bolt.fill"; default: "circle.dashed" }
    }
}

struct MessageRow: View {
    let message: Message
    let assistantName: String
    var body: some View {
        switch message.role {
        case .user:
            HStack { Spacer(minLength: 120)
                Text(message.text).textSelection(.enabled).font(.system(size: 13.5)).lineSpacing(3)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(T.graphite2, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        case .assistant:
            HStack(alignment: .top, spacing: 12) {
                Circle().fill(LinearGradient(colors: [T.pearl, T.pearl.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 8, height: 8).padding(.top, 6).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(assistantName).font(.system(size: 11, weight: .semibold)).foregroundStyle(T.muted)
                    MarkdownText(text: message.text)
                }
                Spacer(minLength: 60)
            }
        case .system:
            Text(message.text).font(.system(size: 11.5)).foregroundStyle(T.muted).frame(maxWidth: .infinity)
        case .task:
            TaskCard(message: message)
        }
    }
}
