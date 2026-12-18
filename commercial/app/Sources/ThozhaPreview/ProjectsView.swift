import SwiftUI
import AppKit
import ThozhaCore

/// Projects: real folders the coding agent created (app projects root) and folders the user
/// explicitly authorized per conversation. Read-only listing; nothing here grants new access.
struct ProjectsView: View {
    @EnvironmentObject var m: AppModel
    @State private var items: [ProjectItem] = []
    @State private var query = ""
    @State private var loading = true

    struct ProjectItem: Identifiable, Equatable {
        var id: String { url.path }
        let url: URL; let modified: Date?; let isGit: Bool; let authorized: Bool; let conversation: String?
    }

    var body: some View {
        let shown = query.isEmpty ? items : items.filter { $0.url.lastPathComponent.localizedCaseInsensitiveContains(query) }
        PageScaffold(icon: "folder", title: "Projects", subtitle: "Workspaces the coding agent may change. Git projects run each agent in its own worktree.") {
            Button { if let u = m.chooseProject(conversation: m.currentID) { _ = u; reload() } } label: { Label("Authorize folder…", systemImage: "plus") }
                .buttonStyle(PearlButton(prominent: true)).disabled(m.currentID.isEmpty)
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    StatTile(value: "\(items.count)", label: "Projects")
                    StatTile(value: "\(items.filter(\.isGit).count)", label: "Git repositories")
                    StatTile(value: "\(items.filter(\.authorized).count)", label: "Authorized folders")
                    Spacer()
                    GlassSearchField(prompt: "Filter projects", text: $query).frame(maxWidth: 260)
                }
                if loading { VStack(alignment: .leading, spacing: 10) { LoadingLine(width: 220); LoadingLine(width: 160) }.padding(.top, 8) }
                else if shown.isEmpty {
                    EmptyState(icon: "folder.badge.plus", title: items.isEmpty ? "No projects yet" : "No matching projects",
                               detail: items.isEmpty ? "Ask \(m.assistantName) to build something, or authorize an existing folder for this conversation." : "Try a different filter.")
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12)], spacing: 12) {
                            ForEach(shown) { p in card(p) }
                        }.padding(.vertical, 2)
                    }
                }
            }.padding(.horizontal, 28).padding(.bottom, 20)
        }
        .task { reload() }
    }

    func card(_ p: ProjectItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: p.isGit ? "arrow.triangle.branch" : "folder").foregroundStyle(T.pearl.opacity(0.8))
                Text(p.url.lastPathComponent).font(T.headlineLarge).lineLimit(1)
                Spacer()
                if p.authorized { HeaderChip(text: "Authorized", icon: "checkmark.shield") }
            }
            Text(p.url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                .font(T.mono).foregroundStyle(T.muted).lineLimit(1).truncationMode(.middle)
            if let d = p.modified { Text("Updated \(d.formatted(.relative(presentation: .named)))").font(T.footnote).foregroundStyle(T.muted) }
            HStack {
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([p.url]) }.buttonStyle(PearlButton())
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14)
        .accessibilityElement(children: .contain)
    }

    /// Filesystem scan off the main thread (bounded to 200 entries).
    func reload() {
        let root = WorkspacePolicy.projectsRoot(m.paths)
        let authorized = CodingRegistry.shared.projectByConversation
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            var out: [ProjectItem] = []
            let kids = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for u in kids.prefix(200) where (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let auth = authorized.first { $0.value.standardizedFileURL == u.standardizedFileURL }
                out.append(.init(url: u, modified: try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                                 isGit: fm.fileExists(atPath: u.appendingPathComponent(".git").path), authorized: auth != nil, conversation: auth?.key))
            }
            for (conv, u) in authorized where !out.contains(where: { $0.url.standardizedFileURL == u.standardizedFileURL }) {
                out.append(.init(url: u, modified: try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                                 isGit: fm.fileExists(atPath: u.appendingPathComponent(".git").path), authorized: true, conversation: conv))
            }
            out.sort { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
            let result = out
            await MainActor.run { items = result; loading = false }
        }
    }
}
