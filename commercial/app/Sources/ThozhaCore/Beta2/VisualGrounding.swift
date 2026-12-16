import Foundation

/// One grounding result in global Quartz points.
public struct GroundedTarget: Equatable, Sendable {
    public var point: (x: Double, y: Double)
    public var box: [Double]?          // x1,y1,x2,y2 global points
    public var confidence: Double      // 0…1, grounder-specific calibration
    public var grounder: String
    public var found: Bool
    public var note: String
    public static func == (a: Self, b: Self) -> Bool {
        a.point.x == b.point.x && a.point.y == b.point.y && a.box == b.box && a.found == b.found && a.grounder == b.grounder
    }
    public static func notFound(_ grounder: String, _ note: String) -> Self {
        .init(point: (0, 0), box: nil, confidence: 0, grounder: grounder, found: false, note: note)
    }
}

/// A frame captured for grounding, with the Freefall mapping from image pixels to global points.
public struct GroundingFrame: Sendable {
    public var jpeg: Data
    public var mapping: Mapping
    public var capturedAt: Date
    /// Signature of the screen content when captured; used for stale-screen detection.
    public var contentSignature: Int
    public init(jpeg: Data, mapping: Mapping, capturedAt: Date = Date(), contentSignature: Int) {
        self.jpeg = jpeg; self.mapping = mapping; self.capturedAt = capturedAt; self.contentSignature = contentSignature
    }
}

public protocol VisualGrounder: Sendable {
    var name: String { get }
    var destination: DataDestination { get }
    func ground(_ target: String, in frame: GroundingFrame) async throws -> GroundedTarget
}

/// Deixis-format prompt and parser.
/// Translated to Swift from EschatiaLabs/localdive `src/localdive/grounding/deixis.py` and `_mapping.py`
/// (Apache-2.0; see commercial/licenses/localdive-LICENSE-Apache-2.0 and THIRD_PARTY_COMPONENTS.md).
/// Modifications: Swift port; output mapped through Freefall `Mapping` instead of PIL shot metadata.
public enum DeixisFormat {
    public static func prompt(target: String) -> String {
        let schema = #"{"anyOf": [{"properties": {"x": {"description": "X coordinate as integer in [0, 1000]", "maximum": 1000, "minimum": 0, "type": "integer"}, "y": {"description": "Y coordinate as integer in [0, 1000]", "maximum": 1000, "minimum": 0, "type": "integer"}}, "required": ["x", "y"], "type": "object"}, {"properties": {"not_found": {"const": true, "type": "boolean"}}, "required": ["not_found"], "type": "object"}]}"#
        return "Localize an element on the GUI image according to the provided target and output a click position.\n"
            + " * You must output a valid JSON following the format: \(schema)\n"
            + " * If the target is not visible on the screen, output {\"not_found\": true} instead.\n"
            + " Your target is:\n\(target)"
    }

    /// First JSON object in `text`, as localdive's `first_json`.
    public static func firstJSON(_ text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0, inString = false, escaped = false
        var end: String.Index?
        for i in text[start...].indices {
            let c = text[i]
            if inString { if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }; continue }
            if c == "\"" { inString = true } else if c == "{" { depth += 1 } else if c == "}" { depth -= 1; if depth == 0 { end = i; break } }
        }
        guard let end, let data = String(text[start...end]).data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func number(_ v: Any?) -> Double? {
        if let b = v as? NSNumber, CFGetTypeID(b) == CFBooleanGetTypeID() { return nil }
        return (v as? NSNumber)?.doubleValue
    }

    /// Parse normalized 0…1000 output into global points.
    public static func parse(_ text: String, mapping: Mapping, grounder: String) -> GroundedTarget {
        guard let data = firstJSON(text) else { return .notFound(grounder, "Malformed grounding output") }
        if data["not_found"] as? Bool == true || data["found"] as? Bool == false { return .notFound(grounder, "Target not found") }
        func px(_ v: Any?, _ size: Int) -> Double? {
            guard let n = number(v), n >= 0, n <= 1000 else { return nil }
            return n * Double(size) / 1000
        }
        if let raw = data["box"] as? [Any] {
            guard raw.count == 4, let x1 = px(raw[0], mapping.shotW), let y1 = px(raw[1], mapping.shotH),
                  let x2 = px(raw[2], mapping.shotW), let y2 = px(raw[3], mapping.shotH), x2 >= x1, y2 >= y1 else {
                return .notFound(grounder, "Malformed grounding output")
            }
            let a = mapping.toGlobal(x1, y1), b = mapping.toGlobal(x2, y2), c = mapping.toGlobal((x1 + x2) / 2, (y1 + y2) / 2)
            return .init(point: c, box: [a.x, a.y, b.x, b.y], confidence: 0.8, grounder: grounder, found: true, note: "box")
        }
        guard let x = px(data["x"], mapping.shotW), let y = px(data["y"], mapping.shotH) else {
            return .notFound(grounder, "Malformed grounding output")
        }
        return .init(point: mapping.toGlobal(x, y), box: nil, confidence: 0.7, grounder: grounder, found: true, note: "point")
    }
}

/// Local grounding through an Ollama-compatible runtime on loopback (e.g. `mertkayacs/deixis-4b:q4_k_m`).
/// The model is loaded on demand and unloaded after `keepAlive` so it never stays resident with other models.
public struct OllamaGrounder: VisualGrounder {
    public let name: String
    public let model: String
    public let baseURL: URL
    public let keepAlive: String
    let session: URLSession
    public var destination: DataDestination { PrivacyBoundary.destination(for: baseURL) }

    public init(model: String = "mertkayacs/deixis-4b:q4_k_m", baseURL: URL = URL(string: "http://127.0.0.1:11434")!,
                keepAlive: String = "60s", session: URLSession = .shared) {
        self.model = model; self.baseURL = baseURL; self.keepAlive = keepAlive; self.session = session
        self.name = "ollama:\(model)"
    }

    public func ground(_ target: String, in frame: GroundingFrame) async throws -> GroundedTarget {
        // Never let a misconfigured "local" URL leak screenshots.
        guard destination == .localhostRuntime else { throw ProviderError.http(0, "Local grounder must use a loopback address.") }
        var req = URLRequest(url: baseURL.appendingPathComponent("api/generate"), timeoutInterval: 45)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["model": model, "prompt": DeixisFormat.prompt(target: target),
                                   "images": [frame.jpeg.base64EncodedString()], "stream": false, "think": false,
                                   "keep_alive": keepAlive, "options": ["temperature": 0]]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw ProviderError.http((resp as? HTTPURLResponse)?.statusCode ?? 0, String(data: data, encoding: .utf8) ?? "")
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any], let text = obj["response"] as? String else {
            throw ProviderError.malformed
        }
        return DeixisFormat.parse(text, mapping: frame.mapping, grounder: name)
    }
}

/// Cloud grounding through the existing Gemini provider (box_2d, 0…1000 normalized, y-first).
public struct GeminiGrounder: VisualGrounder {
    public let provider: GeminiProvider
    public var name: String { "gemini:\(provider.modelIdentifier)" }
    public var destination: DataDestination { .cloudProvider }
    public init(provider: GeminiProvider) { self.provider = provider }
    public func ground(_ target: String, in frame: GroundingFrame) async throws -> GroundedTarget {
        guard let hit = try await provider.locate(image: frame.jpeg, target: target), hit.box.count == 4 else {
            return .notFound(name, "Target not found")
        }
        // Gemini box_2d is [ymin, xmin, ymax, xmax] on 0…1000.
        let json = #"{"box": [\#(Int(hit.box[1])), \#(Int(hit.box[0])), \#(Int(hit.box[3])), \#(Int(hit.box[2]))]}"#
        var r = DeixisFormat.parse(json, mapping: frame.mapping, grounder: name)
        r.confidence = 0.85
        return r
    }
}

/// Validates a grounded point before any input is posted.
public enum CoordinateValidator {
    public enum Problem: Equatable, Sendable { case notFound, lowConfidence, offDisplay, staleFrame, contentChanged }

    public static func validate(_ t: GroundedTarget, frame: GroundingFrame, displays: [DisplayGeometry],
                                liveSignature: Int?, now: Date = Date(), maxAge: TimeInterval = 4,
                                minConfidence: Double = 0.5) -> Problem? {
        guard t.found else { return .notFound }
        guard t.confidence >= minConfidence else { return .lowConfidence }
        guard displays.contains(where: { $0.contains(t.point.x, t.point.y) }) else { return .offDisplay }
        if now.timeIntervalSince(frame.capturedAt) > maxAge { return .staleFrame }
        if let liveSignature, liveSignature != frame.contentSignature { return .contentChanged }
        return nil
    }
}

/// Picks one grounder for the mode, loading at most one local model at a time.
public struct GroundingSelector: Sendable {
    public var cloud: VisualGrounder?
    public var local: VisualGrounder?
    public init(cloud: VisualGrounder?, local: VisualGrounder?) { self.cloud = cloud; self.local = local }
    public func ordered(for mode: OperatingMode) -> [VisualGrounder] {
        let b = PrivacyBoundary(mode: mode)
        return [mode == .cloud ? cloud : local, mode == .cloud ? local : cloud]
            .compactMap { $0 }.filter { b.permits($0.destination, payload: .screenshot) }
    }
}
