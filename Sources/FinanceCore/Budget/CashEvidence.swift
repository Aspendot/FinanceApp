import Foundation

/// A reading from the bank app, never a transaction or a correction to history.
public struct BalanceCheck: Codable, Equatable, Sendable {
    public let balance: Int
    public let observedAt: String
    public let seenBankIDs: [String]

    public init(balance: Int, observedAt: String, seenBankIDs: [String] = []) {
        self.balance = balance
        self.observedAt = observedAt
        self.seenBankIDs = Array(Set(seenBankIDs)).sorted()
    }

    public var day: String { String(observedAt.prefix(10)) }

    func applies(to account: AccountBalance, today: String) -> Bool {
        guard observedAt.count == 25, observedAt.hasSuffix("+09:00"), day <= today,
              JST.dayNumber(day) != nil, (-99_999_999_999...99_999_999_999).contains(balance)
        else { return false }
        let local = String(observedAt.prefix(19)).replacingOccurrences(of: "-", with: "/")
            .replacingOccurrences(of: "T", with: " ")
        guard JST.timestamp(slashed: local) == observedAt else { return false }
        return day > account.asOf || (day == account.asOf && day == today)
    }
}

/// A transfer already made outside Finance. It affects cash only until the bank catches up.
public struct BankMovement: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let source: String
    public let amount: Int
    public let recordedAt: String
    public let note: String

    public init(id: UUID = UUID(), source: String, amount: Int, recordedAt: String, note: String = "") {
        self.id = id
        self.source = source
        self.amount = amount
        self.recordedAt = recordedAt
        self.note = note
    }

    public var day: String { String(recordedAt.prefix(10)) }
}

/// Evidence needed only for the current replay. Nothing here changes a ledger row.
public struct CashEvidence: Sendable {
    public var edits: LocalModifications
    var pendingTimes: [String?]
    var rowTimes: [String: String]
    var claimedIDs: Set<String>

    public init(
        edits: LocalModifications = LocalModifications(),
        layered: BankLayeringResult = BankLayeringResult(),
        notices: [Notice] = [],
        paidAtByRow: [String: String] = [:]
    ) {
        self.edits = edits
        let times = Dictionary(notices.map { ($0.messageID, $0.occurredAt ?? $0.receivedAt) },
                               uniquingKeysWith: min)
        pendingTimes = layered.pendingNoticeIDs.map { times[$0] }
        rowTimes = paidAtByRow
        claimedIDs = Set(paidAtByRow.keys)
        for pair in layered.matchedPairs {
            claimedIDs.insert(pair.transactionID)
            if let time = times[pair.noticeID] { rowTimes[pair.transactionID] = time }
        }
    }

    func balanceCheck(for account: AccountBalance, today: String?) -> BalanceCheck? {
        guard let today, let check = edits.balanceChecks[account.source],
              check.applies(to: account, today: today) else { return nil }
        return check
    }

    func matchingCheckoff(_ entry: TimelineEntry) -> BillCheckoff? {
        let key = BillCheckoff.key(for: entry)
        let legacy = BillCheckoff.legacyKey(for: entry)
        return edits.billCheckoffs.last { $0.key == key || $0.key == legacy }
    }

    func applyMovements(
        to account: inout LiveAccountBalance, rows: [TimelineReconciler.BankRow], today: String?,
        unavailableIDs: inout Set<String>
    ) {
        guard let today else { return }
        var seen = Set<UUID>()
        let check = account.balanceCheck
        for transfer in edits.bankMovements where transfer.source == account.source {
            guard seen.insert(transfer.id).inserted, transfer.amount != 0,
                  (-99_999_999_999...99_999_999_999).contains(transfer.amount),
                  JST.dayNumber(transfer.day) != nil, transfer.day <= today,
                  transfer.day > account.asOf || (transfer.day == account.asOf && transfer.day == today)
            else { continue }
            if let check, transfer.recordedAt <= check.observedAt { continue }
            let candidates = rows.filter { row in
                guard let id = row.transactionID, !unavailableIDs.contains(id), !claimedIDs.contains(id) else { return false }
                return row.date == transfer.day && row.amount == transfer.amount
            }
            let key = TextFold.key(transfer.note)
            if candidates.count == 1, let row = candidates.first, let id = row.transactionID,
               key.count >= 3, TextFold.key(row.description).contains(key) {
                unavailableIDs.insert(id)
                continue
            }
            // Equal yen alone cannot identify a transfer. Keep it visible until the user can check.
            account.provisionalTransfers.append(transfer)
            if !candidates.isEmpty { account.uncertainRows += 1 }
            account.estimatedBalance -= transfer.amount
        }
    }

    /// Apply a payment to its account when known. Otherwise keep a visible, unassigned deduction.
    func applyPayments(
        _ entries: [TimelineEntry], to accounts: inout [LiveAccountBalance],
        labels: [String: String], today: String?
    ) -> (total: Int, unassigned: Int) {
        var total = 0
        var unassigned = 0
        for entry in entries {
            let edit = matchingCheckoff(entry)
            let source = edit?.source ?? entry.match?.source
            let matches = accounts.indices.filter { i in
                guard let source else { return accounts.count == 1 }
                return accounts[i].source == source || accounts[i].label == source || labels[accounts[i].source] == source
            }
            let amount = edit?.paidAmount ?? entry.amount
            guard (1...99_999_999_999).contains(amount) else { continue }
            guard matches.count == 1, let index = matches.first else {
                total += amount
                unassigned += amount
                continue
            }
            let account = accounts[index]
            if let edit {
                let paidAt = JST.timestamp(edit.checkedAt)
                if let check = account.balanceCheck, paidAt <= check.observedAt { continue }
                // Only retire an explicitly sourced payment when a complete closing balance covers it.
                let day = JST.day(edit.checkedAt)
                if edit.source != nil, let today, day < today, day <= account.asOf { continue }
            }
            accounts[index].phonePaid += amount
            accounts[index].estimatedBalance -= amount
            total += amount
        }
        return (total, unassigned)
    }
}

public enum CashInput {
    /// Reject a mistyped decimal or malformed grouping instead of changing its magnitude.
    public static func yen(_ raw: String) -> Int? {
        var value = raw.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.first == "¥" { value.removeFirst() }
        if value.last == "円" { value.removeLast() }
        value = value.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, value.count <= 14 else { return nil }
        let parts = value.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        if parts.count > 1 && (parts[0].count > 3 || parts.dropFirst().contains { $0.count != 3 }) { return nil }
        guard let result = Int(parts.joined()), result < 100_000_000_000 else { return nil }
        return result
    }
}
