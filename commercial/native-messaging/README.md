# Chrome native messaging bridge (development template)

This is a template only. It is not registered or installed on the MDM-managed development Mac.

`thozha-native-host` accepts Chrome's length-prefixed JSON messages, validates the versioned RPC envelope and method-specific payload, then relays the validated request to a per-user Unix socket at `~/Library/Application Support/Thozha Preview/native-messaging.sock`. The native application must create and own that socket with mode `0600`; the host refuses a missing, symlinked, foreign-owned or group/world-writable socket. Provider credentials never cross the extension bridge.

Pairing is authorized by the native application's explicit UI. The extension sends a short-lived one-time pairing code using `pair`; the host only forwards it. The host itself does not display a pairing UI or authenticate a caller independently of Chrome's `allowed_origins` restriction. Never install a manifest with a wildcard origin or an unauthenticated localhost listener.

To package in an authorized development environment:

1. Build `swift build -c release --product thozha-native-host` from `commercial/app`.
2. Copy this template to the Chrome Native Messaging Hosts directory for the current OS/user, replacing both placeholders with verified absolute values. Do not modify enterprise policy or a managed browser profile.
3. Confirm the extension ID from the built extension and ensure `allowed_origins` contains exactly that ID.
4. Register the host only after the native app implements the socket server and pairing UI. Unregister by removing only the per-user host manifest created for this extension.

Current protocol version is 1. Requests use `{version,id,method,payload}` and replies must echo `version` and `id`, with `ok` and either `result` or a stable error code. App-to-host events, progress streaming, socket server, pairing UI, install/uninstall and real Chrome acceptance remain unimplemented.
