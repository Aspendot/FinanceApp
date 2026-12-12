import FinanceCore
import Foundation

/// Data shared between the app and its widget through an App Group.
enum SharedStore {
    /// The App Group this install can actually use, or nil if it has none.
    ///
    /// SideStore can rename App Groups when it signs the app with a free Apple ID, so
    /// the compiled name is only one candidate. The others are any groups listed under
    /// `ALTAppGroups` in Info.plist (written by AltStore-family installers) and a
    /// name derived from the installed bundle ID. The first group whose container
    /// exists wins.
    static let groupID: String? = {
        var candidates: [String] = []
        if let listed = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
            candidates += listed
        }
        if let compiled = Bundle.main.object(forInfoDictionaryKey: "FinanceAppGroup") as? String {
            candidates.append(compiled)
        }
        if let bundleID = Bundle.main.bundleIdentifier {
            let base = bundleID.hasSuffix(".widget") ? String(bundleID.dropLast(".widget".count)) : bundleID
            candidates.append("group." + base)
        }
        return candidates.first {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
        }
    }()

    static var defaults: UserDefaults? {
        groupID.flatMap { UserDefaults(suiteName: $0) }
    }

    private static let snapshotKey = "widgetSnapshot"
    private static let privacyMaskedKey = "financePrivacyMasked"
    private static let pendingActionKey = "pendingControlAction"
    private static let pendingActionTimestampKey = "pendingControlActionAt"

    /// Mirrors the app's Train Privacy Mask in the App Group so widgets and notifications obey it too.
    static var privacyMasked: Bool {
        get {
            if let defaults, defaults.object(forKey: privacyMaskedKey) != nil {
                return defaults.bool(forKey: privacyMaskedKey)
            }
            return UserDefaults.standard.bool(forKey: privacyMaskedKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: privacyMaskedKey)
            defaults?.set(newValue, forKey: privacyMaskedKey)
            if newValue, let current = read() { write(current.protected(masked: true)) }
        }
    }

    static func write(_ snapshot: WidgetSnapshot) {
        guard let defaults, let data = try? JSONEncoder().encode(snapshot.protected(masked: privacyMasked)) else { return }
        defaults.set(data, forKey: snapshotKey)
    }

    static func read() -> WidgetSnapshot? {
        guard let data = defaults?.data(forKey: snapshotKey) else { return nil }
        return (try? JSONDecoder().decode(WidgetSnapshot.self, from: data))?.protected(masked: privacyMasked)
    }

    /// Records a deep-link action triggered from a Control Center or Lock Screen widget.
    static func setPendingAction(_ action: String) {
        let store = defaults ?? UserDefaults.standard
        store.set(action, forKey: pendingActionKey)
        store.set(Date().timeIntervalSince1970, forKey: pendingActionTimestampKey)
    }

    /// Consumes a recent pending action (within 30 seconds) once the app becomes active.
    static func consumePendingAction() -> String? {
        let store = defaults ?? UserDefaults.standard
        guard let action = store.string(forKey: pendingActionKey) else { return nil }
        let timestamp = store.double(forKey: pendingActionTimestampKey)
        store.removeObject(forKey: pendingActionKey)
        store.removeObject(forKey: pendingActionTimestampKey)
        guard Date().timeIntervalSince1970 - timestamp < 30 else { return nil }
        return action
    }
}

extension Notification.Name {
    static let financePendingControlAction = Notification.Name("financePendingControlAction")
}
