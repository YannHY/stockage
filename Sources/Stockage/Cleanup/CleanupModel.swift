import Observation
import StockageCore
import SwiftUI

@MainActor
@Observable
final class CleanupModel {
    enum CategoryState {
        case idle
        case scanning
        case ready([CleanupItem])
        case unavailable(String)

        var items: [CleanupItem] {
            if case .ready(let items) = self { return items }
            return []
        }
    }

    let categories = CleanupCatalog.all
    var states: [String: CategoryState] = [:]
    var selection: Set<String> = []
    var expanded: Set<String> = []
    var isCleaning = false

    /// What runs a step; tests put a harmless one here.
    typealias Executor = @Sendable (_ action: CleanupAction, _ items: [CleanupItem], _ permanently: Bool) -> CleanupExecutor.Report

    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    @ObservationIgnored private let execute: Executor
    @ObservationIgnored private let runningApps: @Sendable () -> RunningApps

    init(execute: @escaping Executor = { CleanupExecutor.run($0, items: $1, permanently: $2) },
         runningApps: @escaping @Sendable () -> RunningApps = { RunningApps.current() }) {
        self.execute = execute
        self.runningApps = runningApps
    }

    var isAnalyzing: Bool {
        states.values.contains { if case .scanning = $0 { return true } else { return false } }
    }

    func categories(in group: CleanupGroup) -> [CleanupCategory] {
        categories.filter { $0.group == group }
    }

    func items(of category: CleanupCategory) -> [CleanupItem] {
        states[category.id]?.items ?? []
    }

    func selectedItems(of category: CleanupCategory) -> [CleanupItem] {
        items(of: category).filter { selection.contains($0.id) }
    }

    var selectedCount: Int {
        categories.reduce(0) { $0 + selectedItems(of: $1).count }
    }

    var selectedSize: Int64 {
        categories.reduce(Int64(0)) { total, category in
            total + selectedItems(of: category).reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        }
    }

    /// The part of the selection that comes from "Sans risque" categories.
    var safeSelectedSize: Int64 {
        categories.filter { $0.risk == .safe }.reduce(Int64(0)) { total, category in
            total + selectedItems(of: category).reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        }
    }

    /// The current selection, frozen to be confirmed then cleaned.
    var plan: CleanupPlan {
        CleanupPlan(categories.map { .init(category: $0, items: selectedItems(of: $0)) })
    }

    func totalSize(of category: CleanupCategory) -> Int64 {
        items(of: category).reduce(Int64(0)) { $0 + ($1.size ?? 0) }
    }

    /// Does nothing during a cleanup, which is followed by a new search anyway.
    func analyze(_ context: CleanupContext) {
        guard !isCleaning else { return }
        analysisTask?.cancel()
        selection = []
        for category in categories { states[category.id] = .scanning }
        let categories = self.categories
        analysisTask = Task { [weak self] in
            await withTaskGroup(of: (String, DiscoverResult).self) { group in
                for category in categories {
                    group.addTask {
                        let result = await Task.detached(priority: .utility) { category.discover(context) }.value
                        return (category.id, result)
                    }
                }
                for await (id, result) in group {
                    guard let self, !Task.isCancelled else { continue }
                    switch result {
                    case .items(let items):
                        self.states[id] = .ready(items)
                        self.selection.formUnion(items.filter(\.preselected).map(\.id))
                    case .unavailable(let reason):
                        self.states[id] = .unavailable(reason)
                    }
                }
            }
        }
    }

    func setSelected(_ item: CleanupItem, _ selected: Bool) {
        if selected { selection.insert(item.id) } else { selection.remove(item.id) }
    }

    func toggleExpanded(_ category: CleanupCategory) {
        if expanded.contains(category.id) { expanded.remove(category.id) } else { expanded.insert(category.id) }
    }

    /// Cleans the confirmed plan, and nothing that was selected since.
    func clean(_ plan: CleanupPlan, permanently: Bool) async -> CleanupExecutor.Report {
        var report = CleanupExecutor.Report()
        guard !isCleaning else { return report }
        isCleaning = true
        defer { isCleaning = false }
        for step in plan.steps {
            let category = step.category
            let partial = await Task.detached(priority: .userInitiated) { [execute, runningApps] in
                // An app may have been opened since the search: leave its caches alone.
                let running = step.items.contains { $0.closedApp != nil } ? runningApps() : nil
                let (opened, items) = step.items.reduce(into: ([CleanupItem](), [CleanupItem]())) { lists, item in
                    if let app = item.closedApp, running?.isOpen(app) == true { lists.0.append(item) } else { lists.1.append(item) }
                }
                var partial = items.isEmpty ? CleanupExecutor.Report() : execute(category.action, items, permanently)
                partial.failures += opened.map { "\($0.name) : app ouverte depuis la recherche. Quittez-la avant de nettoyer." }
                return partial
            }.value
            report.merge(partial)
            if let current = states[category.id], case .ready(let all) = current {
                states[category.id] = .ready(all.filter { !partial.cleanedIDs.contains($0.id) })
            }
        }
        selection.subtract(report.cleanedIDs)
        return report
    }
}
