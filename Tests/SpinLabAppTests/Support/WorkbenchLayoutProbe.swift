// The recorder the Controls tests install to read back what the shared Controls containers laid out.
// The app only reports to `WorkbenchLayoutRecording`; everything that stores and judges those facts
// is test code (unused-code rule 6a: code only tests call is not product code).
import SwiftUI
@testable import SpinLabApp

/// Collects real layout facts from the shared containers so tests can verify geometry
/// from an actual SwiftUI layout pass.
final class WorkbenchLayoutProbe: WorkbenchLayoutRecording, @unchecked Sendable {
    struct Clip: Equatable { var id: String; var required: CGFloat; var given: CGFloat }
    private let lock = NSLock()
    private var _frames: [String: CGRect] = [:]
    private var _minimums: [String: CGFloat] = [:]
    private var _controls: [String: (kind: WorkbenchControlKind, frame: CGRect?)] = [:]
    private var _baselines: [String: CGFloat] = [:]
    private var _roles: [String: WorkbenchTextRole] = [:]
    private var _accessibilityNames: [String: String] = [:]
    private var _pairs: [String: [String: CGRect]] = [:]

    var frames: [String: CGRect] { lock.lock(); defer { lock.unlock() }; return _frames }

    func record(frame: CGRect, for id: String) {
        lock.lock(); _frames[id] = frame; lock.unlock()
    }
    /// Required minimum width of a row's input, measured by the shared layout itself.
    func record(minimum: CGFloat, for id: String) {
        lock.lock(); _minimums[id] = minimum; lock.unlock()
    }
    func register(control token: String, kind: WorkbenchControlKind) {
        lock.lock(); if _controls[token] == nil { _controls[token] = (kind, nil) }; lock.unlock()
    }
    func record(controlFrame frame: CGRect, for token: String) {
        lock.lock(); if let kind = _controls[token]?.kind { _controls[token] = (kind, frame) }; lock.unlock()
    }
    /// First-text-baseline offset from the top of a group, as placed by the shared flow.
    func record(baselineOffset: CGFloat, for id: String) {
        lock.lock(); _baselines[id] = baselineOffset; lock.unlock()
    }
    func record(pairMemberFrame frame: CGRect, token: String, pair: String) {
        lock.lock(); _pairs[pair, default: [:]][token] = frame; lock.unlock()
    }
    /// Members of a logical pair (CS-23) whose final frames do not share a line.
    var splitPairs: [String] {
        lock.lock(); defer { lock.unlock() }
        return _pairs.compactMap { pair, members in
            let frames = Array(members.values)
            for (i, a) in frames.enumerated() {
                for b in frames[(i + 1)...] where !(a.minY < b.maxY - 1 && b.minY < a.maxY - 1) {
                    return "pair \(pair) is split across lines"
                }
            }
            return nil
        }.sorted()
    }
    func record(role: WorkbenchTextRole, for id: String) {
        lock.lock(); _roles[id] = role; lock.unlock()
    }
    func record(accessibilityName: String, for id: String) {
        lock.lock(); _accessibilityNames[id] = accessibilityName; lock.unlock()
    }
    var accessibilityNames: [String: String] { lock.lock(); defer { lock.unlock() }; return _accessibilityNames }
    var baselineOffsets: [String: CGFloat] { lock.lock(); defer { lock.unlock() }; return _baselines }
    var roles: [String: WorkbenchTextRole] { lock.lock(); defer { lock.unlock() }; return _roles }
    func controlFrames(_ kind: WorkbenchControlKind) -> [CGRect] {
        lock.lock(); defer { lock.unlock() }
        return _controls.values.filter { $0.kind == kind }.compactMap(\.frame)
    }
    /// Interactive controls whose final size is below their VC-4 minimum (measured on the control).
    var undersizedControls: [String] {
        lock.lock(); defer { lock.unlock() }
        return _controls.compactMap { token, entry in
            guard let frame = entry.frame else { return nil }
            let min = entry.kind.minimum
            guard frame.width + 0.5 < min.width || frame.height + 0.5 < min.height else { return nil }
            return "\(entry.kind.rawValue) \(token) is \(Int(frame.width))x\(Int(frame.height)), minimum \(Int(min.width))x\(Int(min.height))"
        }.sorted()
    }
    /// Inputs whose final rendered width is below the width they require (= clipped).
    /// Evaluated against final frames, so speculative layout passes cannot pollute it.
    var clips: [Clip] {
        lock.lock(); defer { lock.unlock() }
        return _minimums.compactMap { id, required in
            guard let given = _frames[id + "#content"]?.width, given + 0.5 < required else { return nil }
            return Clip(id: id, required: required, given: given)
        }.sorted { $0.id < $1.id }
    }
}

extension WorkbenchControlKind {
    /// The VC-4 minimum size of the control (specs/04_UI_RULES.md).
    var minimum: CGSize {
        switch self {
        case .slider: return CGSize(width: 80, height: 0)
        case .textField: return CGSize(width: WorkbenchInputWidth.compact, height: 0)
        case .menu: return CGSize(width: WorkbenchInputWidth.menuMinimum, height: 0)
        case .stepper: return CGSize(width: WorkbenchInputWidth.stepper, height: 0)
        case .iconButton: return CGSize(width: WorkbenchInputWidth.hitTarget, height: WorkbenchInputWidth.hitTarget)
        }
    }
}
