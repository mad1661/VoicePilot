import Foundation

public struct ActionChangeObserver: Sendable {
    public init() {}

    public func summarize(action: VoiceAction, targetEntityID: String?, before: ScreenWorldModel, after: ScreenWorldModel) -> String {
        let actionLabel = describeAction(action, targetEntityID: targetEntityID, before: before)
        let added = after.entities.filter { ent in !before.entities.contains(where: { $0.id == ent.id }) }
        let removed = before.entities.filter { ent in !after.entities.contains(where: { $0.id == ent.id }) }
        let changed = after.entities.filter { afterEnt in
            guard let old = before.entities.first(where: { $0.id == afterEnt.id }) else { return false }
            return old.label != afterEnt.label || old.kind != afterEnt.kind
                || abs(old.geometry.x - afterEnt.geometry.x) > 0.01
        }

        if added.isEmpty, removed.isEmpty, changed.isEmpty {
            return "\(actionLabel) -> no screen change detected"
        }

        var parts: [String] = []
        if !added.isEmpty {
            let names = added.prefix(4).map { shortName($0) }.joined(separator: ", ")
            parts.append("+\(added.count) (\(names))")
        }
        if !removed.isEmpty {
            parts.append("-\(removed.count)")
        }
        if !changed.isEmpty {
            parts.append("~\(changed.count)")
        }
        return "\(actionLabel) -> \(parts.joined(separator: "; "))"
    }

    private func describeAction(_ action: VoiceAction, targetEntityID: String?, before: ScreenWorldModel) -> String {
        let verb: String
        switch action.kind {
        case .clickElement, .clickPoint, .clickTarget: verb = "Clicked"
        case .focusElement: verb = "Focused"
        case .typeText, .dictateText: verb = "Typed into"
        case .scrollUp, .scrollDown, .scrollTop, .scrollBottom: verb = "Scrolled"
        default: verb = action.kind.rawValue
        }

        if let targetEntityID, let ent = before.entities.first(where: { $0.id == targetEntityID }) {
            return "\(verb) \(ent.id) \"\(ent.label)\""
        }
        if let label = action.parameters["label"] {
            return "\(verb) \"\(label)\""
        }
        if let idx = action.parameters["dslIndex"] {
            return "\(verb) index \(idx)"
        }
        return verb
    }

    private func shortName(_ ent: WorldEntity) -> String {
        let label = ent.label.isEmpty ? ent.kind : ent.label
        return "\(ent.id) \"\(label)\""
    }
}