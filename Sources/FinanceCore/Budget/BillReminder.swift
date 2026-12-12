import Foundation

/// No identifying text or amount enters a masked notification.
public struct BillReminder: Sendable, Equatable {
    public let fireDay: String
    public let hour: Int
    public let title: String
    public let body: String

    public static func make(
        for entry: TimelineEntry, now: Date, daysBefore: Int, hour: Int, masked: Bool
    ) -> BillReminder? {
        let today = JST.day(now)
        guard entry.done != true, entry.borrowed != true, entry.cardBilled != true,
              entry.date >= today, entry.amount > 0 || entry.event == true,
              let due = JST.dayNumber(entry.date) else { return nil }
        let hour = min(22, max(6, hour))
        let lead = min(3, max(0, daysBefore))
        let intended = JST.day(fromDayNumber: due - lead)
        let hourNow = JST.calendar.component(.hour, from: now)
        let earliest = hourNow < hour ? today : JST.addingDays(1, to: today) ?? today
        let fire = max(earliest, intended)
        guard fire <= entry.date, let day = JST.dayNumber(fire) else { return nil }
        let distance = due - day
        let when = distance == 0 ? "Today" : distance == 1 ? "Tomorrow" : "In \(distance) days"
        if masked {
            return BillReminder(fireDay: fire, hour: hour, title: "Finance reminder",
                                body: "Open Finance to review your schedule.")
        }
        let note = entry.note.flatMap { $0.isEmpty ? nil : $0 }
        let detail: String
        if entry.event == true {
            detail = note ?? "Scheduled event"
        } else {
            let amount = "¥" + entry.amount.formatted(.number.locale(Locale(identifier: "en_US")))
            detail = amount + (entry.estimate == true ? " (estimate)" : "") + (note.map { " · " + $0 } ?? "")
        }
        return BillReminder(fireDay: fire, hour: hour, title: when + " · " + entry.item, body: detail)
    }
}
