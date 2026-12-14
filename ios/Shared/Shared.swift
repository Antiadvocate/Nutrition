import Foundation

/// Deep links the widget uses to open the app straight into capture.
enum AppLinks {
    static let scheme = "nutritionapp"
    static let snap = URL(string: "nutritionapp://capture?mode=photo")!
    static let describe = URL(string: "nutritionapp://capture?mode=text")!
}

/// What the widget shows: today's running totals plus anything still being analysed.
struct WidgetSnapshot: Codable, Equatable {
    var dateKey: String
    var calories: Double
    var protein: Double
    var carbs: Double
    var fats: Double
    var targetCalories: Double
    var targetProtein: Double
    var count: Int
    var lastName: String?
    var lastEmoji: String?
    var lastTime: String?
    var pending: Int

    static func empty(for dateKey: String, like other: WidgetSnapshot? = nil) -> WidgetSnapshot {
        WidgetSnapshot(
            dateKey: dateKey, calories: 0, protein: 0, carbs: 0, fats: 0,
            targetCalories: other?.targetCalories ?? 0, targetProtein: other?.targetProtein ?? 0,
            count: 0, lastName: nil, lastEmoji: nil, lastTime: nil, pending: other?.pending ?? 0
        )
    }
}

/// Date strings in exactly the shape the web app uses (date-fns 'yyyy-MM-dd' and 'h:mm a').
enum DayKey {
    private static func formatter(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = pattern
        return f
    }

    static func string(for date: Date = Date()) -> String { formatter("yyyy-MM-dd").string(from: date) }
    static func clock(for date: Date = Date()) -> String { formatter("h:mm a").string(from: date) }
}

/// The App Group container shared between the app and the widget.
///
/// Sideloaders re-sign with your own team, and in doing so rename the group:
/// iloader registers `group.<bundle id>.<TEAMID>`, AltStore/SideStore list theirs
/// under `ALTAppGroups`. So the identifier is discovered at runtime rather than
/// hardcoded. If none resolves, the widget still works as a launcher; it just
/// can't show totals.
enum SharedStore {
    static let fallbackGroup = "group.com.antiadvocate.nutrition"

    static let container: URL? = {
        var candidates: [String] = []
        if let alt = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
            candidates += alt
        }
        if var bundleID = Bundle.main.bundleIdentifier {
            // Inside the widget the bundle id is "<main>.Widget"; the group hangs off <main>.
            if Bundle.main.bundleURL.pathExtension == "appex", let dot = bundleID.range(of: ".", options: .backwards) {
                bundleID = String(bundleID[..<dot.lowerBound])
            }
            candidates.append("group.\(bundleID)")
        }
        candidates.append(fallbackGroup)

        for id in candidates {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) {
                return url
            }
        }
        return nil
    }()

    private static var snapshotURL: URL? { container?.appendingPathComponent("widget-snapshot.json") }

    static func readSnapshot() -> WidgetSnapshot? {
        guard let url = snapshotURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    static func writeSnapshot(_ snapshot: WidgetSnapshot) {
        guard let url = snapshotURL, let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
