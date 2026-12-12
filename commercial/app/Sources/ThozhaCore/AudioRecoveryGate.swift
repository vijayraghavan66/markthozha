/// One recovery request per running audio-engine generation. An old queued
/// notification must never restart a later session after stop or replacement.
public struct AudioRecoveryGate: Sendable {
    private var generation: UInt64 = 0
    private var armed = false

    public init() {}

    @discardableResult public mutating func arm() -> UInt64 {
        generation &+= 1
        armed = true
        return generation
    }

    public mutating func disarm() {
        generation &+= 1
        armed = false
    }

    public mutating func consume(_ token: UInt64) -> Bool {
        guard armed, token == generation else { return false }
        armed = false
        return true
    }
}
