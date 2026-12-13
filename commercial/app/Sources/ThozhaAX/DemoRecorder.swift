import ThozhaCore

/// Compatibility shim for older callers. Teach Mode no longer observes global
/// input or other applications; workflows are authored explicitly in Skills.
@MainActor
public final class DemoRecorder {
    public private(set) var recording = false
    public init() {}
    public func start() { recording = false }
    @discardableResult public func stop() -> [DemoEvent] { recording = false; return [] }
}
