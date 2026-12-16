import Foundation

/// Small, non-evaluating arithmetic recognizer used only as an independent
/// postcondition. The UI planner still performs the task in the named app.
public struct ArithmeticObjective: Equatable, Sendable {
    public enum Operation: String, Sendable { case add, subtract, multiply, divide }
    /// Operands in order; `operations[i]` joins `operands[i]` and `operands[i+1]`.
    public let operands: [Double]
    public let operations: [Operation]
    public let expected: Double
    public var left: Double { operands[0] }
    public var right: Double { operands[operands.count - 1] }
    public var operation: Operation { operations[0] }
    /// True when strict left-to-right evaluation equals standard precedence, so a keypad
    /// can be driven with an intermediate Equals after each operator safely.
    public var leftToRightSafe: Bool { abs(Self.leftToRight(operands, operations) - expected) <= max(1e-8, abs(expected) * 1e-9) }

    public var expectedText: String { String(format: "%.12g", expected) }
    public var expectedFact: String { "value:\(expectedText)" }

    static func symbol(_ op: Operation) -> String {
        switch op {
        case .add: #"(?:\+|plus)"#
        case .subtract: #"(?:-|−|minus)"#
        case .multiply: #"(?:×|\*|x|times?)"#
        case .divide: #"(?:÷|/|divided by)"#
        }
    }

    public func expressionVisible(in observation: Observation) -> Bool {
        var pattern = #"(?<![\d.])"#
        for (i, v) in operands.enumerated() {
            if i > 0 { pattern += #"\s*"# + Self.symbol(operations[i - 1]) + #"\s*"# }
            pattern += NSRegularExpression.escapedPattern(for: String(format: "%.12g", v))
        }
        pattern += #"(?![\d.])"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return false }
        return observation.elements.contains { element in
            [element.label, element.value ?? ""].contains { raw in
                let text = raw.replacingOccurrences(of: ",", with: "")
                return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
            }
        }
    }

    private init?(operands: [Double], operations: [Operation]) {
        guard operands.count >= 2, operations.count == operands.count - 1 else { return nil }
        self.operands = operands; self.operations = operations
        // Standard precedence: fold × ÷ first, then + − left to right.
        var terms = [operands[0]], addOps: [Operation] = []
        for (i, op) in operations.enumerated() {
            let v = operands[i + 1]
            switch op {
            case .multiply: terms[terms.count - 1] *= v
            case .divide:
                guard v != 0 else { return nil }
                terms[terms.count - 1] /= v
            case .add, .subtract: addOps.append(op); terms.append(v)
            }
        }
        var total = terms[0]
        for (i, op) in addOps.enumerated() { total = op == .add ? total + terms[i + 1] : total - terms[i + 1] }
        expected = total
    }

    static func leftToRight(_ values: [Double], _ ops: [Operation]) -> Double {
        var acc = values[0]
        for (i, op) in ops.enumerated() {
            let v = values[i + 1]
            switch op { case .add: acc += v; case .subtract: acc -= v; case .multiply: acc *= v; case .divide: acc /= v }
        }
        return acc
    }

    static let number = #"(-?\d+(?:\.\d+)?)"#
    /// Operator words: English, Tanglish ("into", "perukku", "koottal"), and symbols.
    static let infix: [(String, Operation)] = [
        (#"times|multiplied\s+by|multiply\s+by|into|perukku|×|✕|\*|\bx\b"#, .multiply),
        (#"plus|kootal|koottal|\+"#, .add),
        (#"minus|kazhithal|−|-"#, .subtract),
        (#"divided\s+by|divide\s+by|over|vaguthal|÷|/"#, .divide),
    ]

    public static func parse(_ raw: String) -> ArithmeticObjective? {
        let text = raw.replacingOccurrences(of: #"(?<=\d),(?=\d{3}\b)"#, with: "", options: .regularExpression)
        if let chain = parseChain(text) { return chain }

        let number = Self.number
        let spoken: [(String, Operation, Bool)] = [
            (#"\b(?:multiply|multiply\s+by)\s+"# + number + #"\s+(?:by|and|with)\s+"# + number, .multiply, false),
            (#"\badd\s+"# + number + #"\s+(?:and|to)\s+"# + number, .add, false),
            (#"\bsubtract\s+"# + number + #"\s+from\s+"# + number, .subtract, true),
            (#"\bdivide\s+"# + number + #"\s+by\s+"# + number, .divide, false),
        ]
        for (pattern, operation, reverse) in spoken {
            if let pair = capture(text, pattern: pattern) {
                let operands = reverse ? (pair.1, pair.0) : pair
                if let result = make([operands.0, operands.1], [operation]) { return result }
            }
        }
        return nil
    }

    /// Arithmetic alone may complete only when it is the whole requested outcome.
    /// Compound requests can use the keypad for this verified subtask, but must
    /// return to the general planner for every remaining action and its proof.
    public static func isStandaloneRequest(_ raw: String) -> Bool {
        guard parse(raw) != nil else { return false }
        var text = raw.lowercased()
        text = text.replacingOccurrences(
            of: #"\b(?:and\s+)?(?:then\s+)?(?:leave|keep)\s+(?:the\s+)?(?:app|window|calculator|it)\s+open\b"#,
            with: "", options: .regularExpression)
        let compound = #"\b(?:then|after that|afterwards|next|finally)\b"#
        let additionalAction = #"\b(?:create|write|type|save|edit|click|press|scroll|search|navigate|select|send|submit|fill|rename|move|copy|paste|delete|read|document|note|file|folder)\b"#
        return text.range(of: compound, options: .regularExpression) == nil
            && text.range(of: additionalAction, options: .regularExpression) == nil
    }

    /// Longest "n op n op n …" run in the text (e.g. "24 × 24 × 24", "10 + 5 * 3").
    static func parseChain(_ text: String) -> ArithmeticObjective? {
        let opAlt = infix.map { "(?:" + $0.0 + ")" }.joined(separator: "|")
        let pattern = number + #"(?:\s*(?:"# + opAlt + #")\s*"# + number + ")+"
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range, in: text) else { return nil }
        var rest = Substring(text[r])
        var values: [String] = [], ops: [Operation] = []
        let numRe = try! NSRegularExpression(pattern: "^\\s*" + number)
        while !rest.isEmpty {
            let s = String(rest)
            guard let nm = numRe.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                  let nr = Range(nm.range(at: 1), in: s), let whole = Range(nm.range, in: s) else { break }
            values.append(String(s[nr])); rest = Substring(s[whole.upperBound...])
            let s2 = String(rest)
            var matched = false
            for (sym, op) in infix {
                guard let ore = try? NSRegularExpression(pattern: #"^\s*(?:"# + sym + #")\s*"#, options: .caseInsensitive),
                      let om = ore.firstMatch(in: s2, range: NSRange(s2.startIndex..., in: s2)),
                      let orr = Range(om.range, in: s2),
                      numRe.firstMatch(in: String(s2[orr.upperBound...]), range: NSRange(location: 0, length: (String(s2[orr.upperBound...]) as NSString).length)) != nil else { continue }
                ops.append(op); rest = Substring(s2[orr.upperBound...]); matched = true; break
            }
            if !matched { break }
        }
        guard values.count >= 2, values.count <= 12, ops.count == values.count - 1 else { return nil }
        return make(values, ops)
    }

    public func resultVisible(in observation: Observation) -> Bool {
        observation.elements.contains { element in
            [element.label, element.value ?? ""].contains { raw in
                let text = raw.replacingOccurrences(of: ",", with: "")
                    .replacingOccurrences(of: "\u{200E}", with: "")
                    .replacingOccurrences(of: "\u{200F}", with: "")
                    .replacingOccurrences(of: "−", with: "-")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    // macOS Calculator's AX text for negatives is "negative 334".
                    .replacingOccurrences(of: #"^(?:negative|minus)\s+"#, with: "-", options: [.regularExpression, .caseInsensitive])
                guard text.range(of: #"^-?\d+(?:\.\d+)?$"#, options: .regularExpression) != nil,
                      let displayed = Double(text), displayed.isFinite else { return false }
                return abs(displayed - expected) <= max(1e-8, abs(expected) * 1e-9)
            }
        }
    }

    private static func make(_ raw: [String], _ ops: [Operation]) -> ArithmeticObjective? {
        let values = raw.compactMap(Double.init)
        guard values.count == raw.count, values.allSatisfy({ $0.isFinite && abs($0) <= 1_000_000_000 }),
              let result = ArithmeticObjective(operands: values, operations: ops) else { return nil }
        return result.expected.isFinite && abs(result.expected) <= 1_000_000_000_000 ? result : nil
    }

    private static func capture(_ text: String, pattern: String) -> (String, String)? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 3,
              let a = Range(match.range(at: 1), in: text), let b = Range(match.range(at: 2), in: text) else { return nil }
        return (String(text[a]), String(text[b]))
    }
}

/// Deterministic plan builder for a recognized arithmetic objective when the
/// chosen app exposes a standard accessible keypad. ObjectiveEngine still owns
/// dispatch, cancellation, observation and numeric postcondition verification.
public struct ArithmeticAppPlanner: ObjectivePlanner {
    public let arithmetic: ArithmeticObjective
    public init(arithmetic: ArithmeticObjective) { self.arithmetic = arithmetic }

    public func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
        let buttons = observation.elements.filter { $0.role == "button" && $0.enabled }
        func label(_ variants: [String]) -> String? {
            // Role-qualified so a display that reads "9" never makes button "9" ambiguous.
            buttons.first { button in variants.contains { button.label.caseInsensitiveCompare($0) == .orderedSame } }
                .map { "button \"\($0.label)\"" }
        }
        func fail(_ reason: String) -> Plan {
            Plan(steps: [PlanStep(action: "fail", target: "")], reason: reason)
        }
        func enter(_ value: Double) -> [PlanStep]? {
            let raw = String(format: "%.12g", abs(value))
            guard !raw.lowercased().contains("e") else { return nil }
            var result: [PlanStep] = []
            for character in raw {
                let variants: [String]
                switch character {
                case "0": variants = ["0", "Zero"]
                case "1": variants = ["1", "One"]
                case "2": variants = ["2", "Two"]
                case "3": variants = ["3", "Three"]
                case "4": variants = ["4", "Four"]
                case "5": variants = ["5", "Five"]
                case "6": variants = ["6", "Six"]
                case "7": variants = ["7", "Seven"]
                case "8": variants = ["8", "Eight"]
                case "9": variants = ["9", "Nine"]
                case ".": variants = ["Point", "Decimal", "."]
                default: return nil
                }
                guard let button = label(variants) else { return nil }
                result.append(PlanStep(action: "press", target: button))
            }
            if value < 0 {
                guard let sign = label(["Change Sign", "Negate", "±"]) else { return nil }
                result.append(PlanStep(action: "press", target: sign))
            }
            return result
        }

        guard let clear = label(["All Clear", "Clear", "AC"]),
              let equals = label(["Equals", "="]) else {
            return fail("The selected arithmetic app does not expose an accessible clear and equals control")
        }
        // Mixed precedence that a keypad would evaluate differently is left to the model planner.
        guard arithmetic.operands.count == 2 || arithmetic.leftToRightSafe else {
            return fail("This expression needs operator precedence; plan it step by step")
        }
        func opLabel(_ op: ArithmeticObjective.Operation) -> String? {
            let names: [String] = switch op {
            case .add: ["Add", "Plus", "+"]
            case .subtract: ["Subtract", "Minus", "−", "-"]
            case .multiply: ["Multiply", "×", "x"]
            case .divide: ["Divide", "÷", "/"]
            }
            return label(names)
        }
        var steps = [PlanStep(action: "press", target: clear)]
        for (i, value) in arithmetic.operands.enumerated() {
            if i > 0 {
                guard let op = opLabel(arithmetic.operations[i - 1]) else {
                    return fail("The selected arithmetic app does not expose the required operation control")
                }
                steps.append(PlanStep(action: "press", target: op))
            }
            guard let digits = enter(value) else {
                return fail("The selected arithmetic app is missing a keypad control for these operands")
            }
            steps += digits
            // Intermediate Equals keeps keypad evaluation strictly left to right.
            if i > 0 && i < arithmetic.operands.count - 1 && !arithmetic.operations.allSatisfy({ $0 == arithmetic.operations[0] }) {
                steps.append(PlanStep(action: "press", target: equals))
            }
        }
        steps.append(PlanStep(action: "press", target: equals, expect: arithmetic.expectedFact))
        steps.append(PlanStep(action: "done", target: "", expect: arithmetic.expectedFact))
        return Plan(steps: steps, completion: arithmetic.expectedFact)
    }
}
