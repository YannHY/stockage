import StockageCore

/// What the user is asked to confirm. Frozen when the dialog opens: what is
/// shown, confirmed and cleaned is the same list, whatever changes meanwhile.
struct CleanupPlan: Sendable {
    struct Step: Sendable {
        let category: CleanupCategory
        let items: [CleanupItem]
    }

    /// In the order they run.
    let steps: [Step]

    init(_ steps: [Step]) {
        let filled = steps.filter { !$0.items.isEmpty }
        // The Trash is emptied first: afterwards, it would also erase what this
        // same cleanup has just moved there.
        self.steps = filled.filter { $0.category.action == .emptyTrash } + filled.filter { $0.category.action != .emptyTrash }
    }

    var count: Int { steps.reduce(0) { $0 + $1.items.count } }
    var size: Int64 { steps.reduce(0) { $0 + $1.items.reduce(0) { $0 + ($1.size ?? 0) } } }
    var hasRemovableItems: Bool { steps.contains { !$0.category.action.isAlwaysPermanent } }

    var title: String {
        "Nettoyer \(count) élément\(count > 1 ? "s" : "") (\(size.bytes)) ?"
    }

    var message: String {
        var parts: [String] = []
        if hasRemovableItems {
            parts.append("Les fichiers mis à la corbeille restent récupérables, mais l'espace n'est libéré qu'une fois la corbeille vidée.")
        }
        let permanent = steps.filter { $0.category.action.isAlwaysPermanent }.map(\.category.title)
        if !permanent.isEmpty {
            parts.append("Suppression définitive dans tous les cas : \(permanent.joined(separator: ", ")).")
        }
        return parts.joined(separator: " ")
    }
}
