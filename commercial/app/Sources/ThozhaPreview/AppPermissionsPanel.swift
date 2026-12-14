import SwiftUI
import ThozhaAX

/// Per-app permissions for development and chat apps. Two independent grants:
/// - Control: Thozha may click, type and use menus in the app via Accessibility (no content is sent).
/// - Share: the app's text, titles and screenshots may be sent to Gemini when needed for a task.
/// Password managers are always blocked and are not listed here.
struct AppPermissionsPanel: View {
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("App permissions").font(T.body.weight(.semibold))
            Text("Off by default for development, terminal, chat and mail apps. Control lets Thozha press buttons in the app; Share lets Thozha read its content for Gemini. Revoke either at any time.")
                .font(T.caption).foregroundStyle(T.muted)
            ForEach(ObservationPolicy.askFirstApps, id: \.self) { app in
                HStack {
                    Text(app).font(T.body).frame(width: 180, alignment: .leading)
                    Toggle("Control", isOn: Binding(
                        get: { _ = revision; return ObservationPolicy.controlGranted(app) },
                        set: { ObservationPolicy.setGrant(app, control: $0); revision += 1 }))
                    Toggle("Share with Gemini", isOn: Binding(
                        get: { _ = revision; return ObservationPolicy.shareGranted(app) },
                        set: { ObservationPolicy.setGrant(app, share: $0); revision += 1 }))
                }
            }
            Text("Password managers (1Password, Keychain Access, Bitwarden, LastPass, Passwords) are always blocked.")
                .font(T.caption).foregroundStyle(T.muted)
        }
    }
}
