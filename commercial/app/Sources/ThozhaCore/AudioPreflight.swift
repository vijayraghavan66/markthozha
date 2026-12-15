import Foundation

/// Result used by setup to distinguish a user permission action from a real
/// audio hardware/configuration failure. Preflights never request permission.
public enum AudioPreflightResult: Equatable, Sendable {
    case ready
    case permissionRequired
    case failed(stage: String, code: Int32, message: String)

    public static func fromFailure(stage: String, code: Int32, message: String) -> Self {
        // kAudioUnitErr_Unauthorized. Do not misreport a permission denial as
        // a device/configuration failure.
        if code == -10847 { return .permissionRequired }
        return .failed(stage: stage, code: code, message: message)
    }

    public static func fromError(stage: String, error: Error) -> Self {
        let ns = error as NSError
        return fromFailure(stage: stage, code: Int32(truncatingIfNeeded: ns.code), message: ns.localizedDescription)
    }
}

/// Shared, testable ordering for full-duplex startup. Voice processing must be
/// configured before preparing the graph can initialize its I/O AudioUnits.
public enum AudioStartupPipeline {
    public static func run(
        enableVoiceProcessing: () throws -> Void,
        selectInputDevice: () throws -> Void,
        prepareEngine: () throws -> Void,
        selectOutputDevice: () throws -> Void,
        installInputTap: () throws -> Void,
        prepareCaptureGraph: () throws -> Void,
        startEngine: () throws -> Void,
        cleanup: () -> Void
    ) throws {
        do {
            try enableVoiceProcessing()
            try selectInputDevice()
            try prepareEngine()
            try selectOutputDevice()
            try installInputTap()
            try prepareCaptureGraph()
            try startEngine()
        } catch {
            cleanup()
            throw error
        }
    }
}
