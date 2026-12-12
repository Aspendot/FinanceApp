import Foundation

/// A reversible edit touches only the transactions the reviewer actually saw.
public struct TriageEdit: Sendable {
    private let added: Set<UUID>
    private let removed: [CategoryOverride]
    private let reviewed: Set<String>
    private let dismissed: Set<String>
    private let noteKey: String?
    private let previousNote: String?

    public static func matches(for card: ReviewQueueItem, in queue: [ReviewQueueItem]) -> [ReviewQueueItem] {
        guard let item = card.item else { return [card] }
        let key = TextFold.key(item.merchant)
        guard !key.isEmpty, item.merchant != PendingBuilder.missingMerchantPlaceholder else { return [card] }
        return queue.filter { row in
            guard let other = row.item else { return false }
            return TextFold.key(other.merchant) == key && (item.amount < 0) == (other.amount < 0)
        }
    }

    public static func apply(_ cards: [ReviewQueueItem], category: CategoryPair?, remember: Bool = false,
                             note: String? = nil, to edits: inout LocalModifications) -> Self {
        let keys = Set(cards.map(\.id)).subtracting(edits.reviewedItemKeys)
        let alerts = Set(cards.compactMap { $0.alert?.id }).subtracting(edits.dismissedAlertIDs)
        edits.reviewedItemKeys.formUnion(keys)
        edits.dismissedAlertIDs.formUnion(alerts)
        let items = cards.compactMap(\.item)
        let clean = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let noteKey = clean.isEmpty ? nil : items.first.map(CategoryOverride.transactionFingerprint)
        let previousNote = noteKey.flatMap { edits.reviewNotes[$0] }
        if let noteKey { edits.reviewNotes[noteKey] = String(clean.prefix(500)) }
        var removed = [CategoryOverride]()
        var added = Set<UUID>()
        if let category {
            var scopes = [CategoryOverride.Scope]()
            for item in items {
                let fp = CategoryOverride.transactionFingerprint(for: item)
                scopes.append(.transaction(fingerprint: fp, displayMerchant: item.merchant, date: item.date, amount: item.amount))
            }
            if remember, let item = items.first, item.merchant != PendingBuilder.missingMerchantPlaceholder {
                let key = TextFold.key(item.merchant)
                if !key.isEmpty { scopes.append(.merchant(foldedKey: key, displayMerchant: item.merchant)) }
            }
            let targets = Set(scopes.map(scopeKey))
            edits.categoryOverrides.removeAll { entry in
                guard targets.contains(scopeKey(entry.scope)) else { return false }
                removed.append(entry)
                return true
            }
            for scope in scopes {
                let override = CategoryOverride(scope: scope, group: category.group, category: category.category)
                added.insert(override.id)
                edits.categoryOverrides.append(override)
            }
        }
        return Self(added: added, removed: removed, reviewed: keys, dismissed: alerts,
                    noteKey: noteKey, previousNote: previousNote)
    }

    private static func scopeKey(_ scope: CategoryOverride.Scope) -> String {
        switch scope {
        case .merchant(let key, _): return "merchant:" + key
        case .transaction(let key, _, _, _): return "item:" + key
        }
    }

    public func undo(in edits: inout LocalModifications) {
        edits.categoryOverrides.removeAll { added.contains($0.id) }
        let existing = Set(edits.categoryOverrides.map { Self.scopeKey($0.scope) })
        edits.categoryOverrides += removed.filter { !existing.contains(Self.scopeKey($0.scope)) }
        edits.reviewedItemKeys.subtract(reviewed)
        edits.dismissedAlertIDs.subtract(dismissed)
        if let noteKey { edits.reviewNotes[noteKey] = previousNote }
    }
}

/// Parse only whole-yen amounts adjacent to a balance label or a currency marker.
/// Return alternatives for confirmation. Never infer a balance from a bare account number.
public enum BalanceRecognition {
    public static func candidates(in lines: [String]) -> [Int] {
        let labels = ["残高", "balance", "現在高", "お引出可能額"]
        var ranked = [(score: Int, index: Int, amount: Int)]()
        var previousLabel = false
        for (index, line) in lines.enumerated() {
            let normalized = line.precomposedStringWithCompatibilityMapping.lowercased()
                .replacingOccurrences(of: "−", with: "-")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let labeled = labels.contains { normalized.contains($0) }
            defer { previousLabel = labeled && !normalized.contains(where: \.isNumber) }
            guard !["usd", "$", "口座番号", "account number", "ポイント", "points", "limit", "限度額"]
                .contains(where: normalized.contains) else { continue }
            let marker = normalized.contains("¥") || normalized.contains("円") || normalized.contains("jpy")
            guard labeled || marker || previousLabel else { continue }
            let digits = normalized.split { !$0.isNumber && $0 != "," && $0 != "." }
            guard digits.count == 1, let raw = digits.first, let amount = CashInput.yen(String(raw)) else { continue }
            if !marker && !raw.contains(",") && raw.count > 6 { continue }
            let negative = normalized.contains("-") || normalized.contains("△") || normalized.contains("▲")
            ranked.append((labeled ? 3 : previousLabel ? 2 : 1, index, negative ? -amount : amount))
        }
        var seen = Set<Int>()
        return ranked.sorted { (-$0.score, $0.index) < (-$1.score, $1.index) }.map(\.amount).filter { seen.insert($0).inserted }
    }
}
