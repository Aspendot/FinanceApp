import FinanceCore
import Foundation

/// An in-memory exchange with the private exporter. The caller owns the raw inputs.
private struct ReplayInput: Decodable {
    let today: String
    let bundle: DataBundle
    let notices: [Notice]
    let transactions: [BankTransaction]
    let mapping: [String: String]
    let edits: LocalModifications?
}

private struct ReplayAccount: Encodable {
    let source: String
    let through: String
    let statement: Int
    let checkedBalance: Int?
    let checkedAt: String?
    let bankDelta: Int
    let pending: Int
    let phone: Int
    let transfers: Int
    let estimate: Int
    let uncertain: Int

    init(_ account: LiveAccountBalance) {
        source = account.source
        through = account.asOf
        statement = account.confirmedBalance
        checkedBalance = account.balanceCheck?.balance
        checkedAt = account.balanceCheck?.observedAt
        bankDelta = account.postCoverageDelta
        pending = account.pendingDebitOutflow
        phone = account.phonePaid
        transfers = account.transferOutflow
        estimate = account.estimatedBalance
        uncertain = account.uncertainRows
    }
}

private struct ReplayReport: Encodable {
    let day: String
    let accounts: [ReplayAccount]
    let unassigned: Int
    let cashNow: Int
    let unpaid: Int
    let unpaidCount: Int
    let inflows: Int
    let left: Int
    let credit: Int
    let pendingCount: Int
    let bankCount: Int
    let ambiguousCount: Int
    let timeline: [TimelineEntry]
    let balanceAfter: [Int?]
}

func replay() throws {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    let input = try JSONDecoder().decode(ReplayInput.self, from: data)
    guard JST.dayNumber(input.today) != nil else { fail("Expected a valid calendar day.") }
    let projection = FinanceProjection(
        bundle: input.bundle, notices: input.notices,
        bankTransactions: input.transactions, accountMapping: input.mapping,
        localModifications: input.edits ?? LocalModifications(), today: input.today
    )
    let groups = ComingUp.groups(timeline: projection.timeline, today: input.today)
    guard let cash = projection.cash, projection.payday != nil,
          let running = ComingUp.runningBalances(
              groups: groups, today: input.today, liveCash: cash,
              phoneCheckedBillKeys: projection.phoneCheckedKeys, lastPayday: projection.lastPayday
          ) else { fail("Missing bank balances or payday.") }
    guard running.cashAfterBills == cash.cashLeftUntilPayday else {
        fail("Running balances and the payday estimate disagree.")
    }
    let report = ReplayReport(
        day: input.today, accounts: cash.accounts.map(ReplayAccount.init),
        unassigned: cash.unassignedPayments, cashNow: cash.estimatedBankCash,
        unpaid: cash.remainingBillsSum, unpaidCount: cash.remainingBillsCount,
        inflows: cash.remainingInflowsSum, left: cash.cashLeftUntilPayday, credit: cash.openBorrowedSum,
        pendingCount: projection.layered.pendingItems.count, bankCount: projection.layered.bankItems.count,
        ambiguousCount: projection.layered.ambiguous.count,
        timeline: projection.timeline, balanceAfter: running.balanceAfter.flatMap { $0 }
    )
    FileHandle.standardOutput.write(Data((try jsonLine(report) + "\n").utf8))
}
