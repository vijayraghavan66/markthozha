import AVFoundation
import CoreAudio
import AppKit
import ApplicationServices
import UserNotifications

/// Real CoreAudio device enumeration (no invented devices).
struct AudioDevice: Identifiable, Hashable { let id: AudioDeviceID; let uid: String; let name: String }

enum AudioDevices {
    static func defaultID(input: Bool) -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return status == noErr && id != 0 ? id : nil
    }

    private static func stringProperty(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var value: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, UnsafeMutableRawPointer(pointer))
        }
        return status == noErr ? (value as String? ?? "") : ""
    }
    static func list(input: Bool) -> [AudioDevice] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var sa = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                mScope: input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput,
                                                mElement: kAudioObjectPropertyElementMain)
            var bs: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &sa, 0, nil, &bs) == noErr, bs > 0 else { return nil }
            let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(bs), alignment: 16); defer { raw.deallocate() }
            guard AudioObjectGetPropertyData(id, &sa, 0, nil, &bs, raw) == noErr else { return nil }
            let abl = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
            guard abl.reduce(0, { $0 + Int($1.mNumberChannels) }) > 0 else { return nil }
            let uid = stringProperty(id, kAudioDevicePropertyDeviceUID)
            let name = stringProperty(id, kAudioObjectPropertyName)
            return AudioDevice(id: id, uid: uid, name: name)
        }
    }
    static func id(forUID uid: String?, input: Bool) -> AudioDeviceID? {
        guard let uid else { return nil }
        return list(input: input).first { $0.uid == uid }?.id
    }
}

/// Real permission state. Nothing here prompts unless explicitly asked.
@MainActor
final class Permissions: ObservableObject {
    enum State: String { case granted, denied, notDetermined = "not requested", unknown }
    @Published var accessibility = State.unknown
    @Published var microphone = State.unknown
    @Published var notifications = State.unknown
    @Published var screenRecording = State.unknown
    @Published var automation = State.unknown
    private var screenRecordingRequestAttempted = false
    private var activationObserver: NSObjectProtocol?

    /// UserNotifications needs a real bundle. A bare SwiftPM executable has no bundle
    /// proxy and `UNUserNotificationCenter.current()` traps, so report "unknown" instead
    /// of crashing when the same code runs from a build product or a test harness.
    nonisolated static var notificationsAvailable: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    init() {
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    func refresh() {
        accessibility = AXIsProcessTrusted() ? .granted : .denied
        let previousMicrophone = microphone
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: microphone = .granted
        case .notDetermined: microphone = .notDetermined
        default: microphone = .denied
        }
        // Permission can be granted in System Settings while the app is running (and a
        // rebuilt bundle may need re-approval). Tell the app so it can clear a stale
        // "permission needed" message and re-run its setup checks without a restart.
        if previousMicrophone != .granted, microphone == .granted {
            NotificationCenter.default.post(name: .thozhaMicrophoneGranted, object: nil)
        }
        screenRecording = CGPreflightScreenCaptureAccess() ? .granted : (screenRecordingRequestAttempted ? .denied : .notDetermined)
        automation = Self.automationState(bundleID: "com.apple.finder", ask: false)
        guard Self.notificationsAvailable else { return }
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let st: State = switch s.authorizationStatus {
            case .authorized, .provisional: .granted; case .notDetermined: .notDetermined; default: .denied }
            Task { @MainActor in self.notifications = st }
        }
    }

    nonisolated static func automationState(bundleID: String, ask: Bool) -> State {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let desc = target.aeDesc else { return .unknown }
        let st = AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
        switch st {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .notDetermined
        default: return .unknown   // e.g. target app not running
        }
    }

    func requestMicrophone() { requestMicrophone(completion: nil) }

    func requestMicrophone(completion: (@MainActor @Sendable (State) -> Void)?) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in Task { @MainActor in
            self.refresh()
            if !granted { self.openSettings("Privacy_Microphone") }
            completion?(self.microphone)
        } }
    }
    func requestNotifications() {
        guard Self.notificationsAvailable else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in Task { @MainActor in
            self.refresh()
            if !granted { self.openSettings("Privacy_Notifications") }
        } }
    }
    func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }
    func requestAutomation() {
        Task.detached { _ = Permissions.automationState(bundleID: "com.apple.finder", ask: true)
            await MainActor.run {
                self.refresh()
                if self.automation != .granted { self.openSettings("Privacy_Automation") }
            } }
    }
    func requestScreenRecording() {
        screenRecordingRequestAttempted = true
        let granted = CGRequestScreenCaptureAccess()
        refresh()
        if !granted { openSettings("Privacy_ScreenCapture") }
    }
    func openSettings(_ anchor: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!)
    }
}


extension Notification.Name {
    /// Posted when microphone access becomes authorized while the app is running.
    static let thozhaMicrophoneGranted = Notification.Name("thozha.microphone.granted")
}
