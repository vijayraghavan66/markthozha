// Vendored from abuzar0013/spacedive @ 0190333 (MIT, Copyright (c) 2026 Abuzar Akhtar)
// Original: Sources/Spacedive/Takeover.swift. License: MIT — see commercial/licenses/spacedive-LICENSE.
// Modifications for Thozha: types and members made public

import Foundation

/// Tells a user reaching for the mouse from a nudge of the desk. Fed only with the real
/// mouse; the events Spacedive posts are tagged and left out.
public struct Takeover {
    public init() {}
    /// Points from where the movement began. The net distance, so a jittery sensor never adds up to it.
    private static let distance = 40.0
    /// Movement after a pause this long is a new one.
    private static let pause = 0.3
    /// People often still move the mouse while asking for something. That isn't taking over.
    private static let grace = 1.0

    private var offset = (x: 0.0, y: 0.0)
    private var lastMove = -Double.infinity
    private var countsFrom = -Double.infinity

    public mutating func taskStarted(at now: Double) {
        offset = (0, 0)
        countsFrom = now - lastMove < Self.pause ? now + Self.grace : now
    }

    /// True when this movement means the user wants the mouse.
    public mutating func moved(x: Double, y: Double, at now: Double) -> Bool {
        if now - lastMove > Self.pause { offset = (0, 0) }
        lastMove = now
        guard now >= countsFrom else { return false }
        offset = (offset.x + x, offset.y + y)
        return (offset.x * offset.x + offset.y * offset.y).squareRoot() >= Self.distance
    }

    /// Whether there is anything to take over. Pointing something out or explaining it leaves the
    /// mouse to the user.
    public static func isPossible(usedHands: Bool, isWorking: Bool, isTalking: Bool) -> Bool {
        usedHands && (isWorking || !isTalking)
    }
}

/// Keeps a stopped task stopped until the user asks for something new.
public struct Halt {
    public init() {}
    /// Why, in words for the model.
    public enum Reason: String {
        case escape = "The user pressed Esc to stop you. Stop and wait for them."
        case mouse = "The user took the mouse. Stop, leave the screen to them and say nothing until they ask for something."
        case typing = "The user stopped you to type something. Say nothing and wait for it."

        /// Only Esc means "be quiet". Otherwise the hands stop and the sentence is finished,
        /// because a voice that breaks off sounds like a fault.
        public var silences: Bool { self == .escape }
    }

    /// The transcript of what the user said before the stop can trail in for this long.
    private static let transcriptDelay = 3.0

    public private(set) var reason: Reason?
    private var stoppedAt = 0.0
    private var userSpoke = false
    /// Calls that were running or lined up at the time. They stay stopped whatever comes next.
    private var calls: [String: Reason] = [:]

    public mutating func stop(_ reason: Reason, calls ids: [String], at now: Double) {
        (self.reason, stoppedAt, userSpoke) = (reason, now, false)
        for id in ids { calls[id] = reason }
    }

    /// The mic picked up speech.
    public mutating func userIsSpeaking() { if reason != nil { userSpoke = true } }

    /// Words arrived. Only ones spoken after the stop are a new request.
    public mutating func heardWords(at now: Double) {
        if userSpoke || now - stoppedAt > Self.transcriptDelay { reason = nil }
    }

    /// The model has answered to the stop, or the user typed something new.
    public mutating func end() { reason = nil }

    public func reason(for call: String) -> Reason? { calls[call] ?? reason }
    public mutating func answered(_ ids: [String]) { ids.forEach { calls[$0] = nil } }
}

