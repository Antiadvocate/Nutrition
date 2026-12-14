import UIKit
import UserNotifications

private let supportDirectory: URL = {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("capture", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}()

/// Meals that have been analysed (or given up on) and are waiting for the web
/// store to take them in. Items leave only when the web side acknowledges them,
/// so nothing is lost if the app is killed in between.
@MainActor
enum Inbox {
    private static let url = supportDirectory.appendingPathComponent("inbox.json")

    static func all() -> [[String: Any]] {
        guard let data = try? Data(contentsOf: url),
              let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return items
    }

    static func append(_ item: [String: Any]) {
        write(all() + [item])
    }

    static func remove(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        write(all().filter { !ids.contains($0["id"] as? String ?? "") })
    }

    private static func write(_ items: [[String: Any]]) {
        guard let data = try? JSONSerialization.data(withJSONObject: items) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// Puts a finished meal where the web store will find it, and keeps the widget's
/// totals honest in the meantime.
@MainActor
enum MealLogger {
    static func log(nutrition: [String: Any], description: String, at date: Date, id: String, source: String) {
        Inbox.append([
            "id": id,
            "dateKey": DayKey.string(for: date),
            "time": DayKey.clock(for: date),
            "ts": date.timeIntervalSince1970 * 1000,
            "description": description,
            "source": source,
            "nutrition": nutrition,
        ])
        if DayKey.string(for: date) == DayKey.string() {
            WidgetState.update { s in
                s.calories += nutrition.number("calories")
                s.protein += nutrition.number("protein")
                s.carbs += nutrition.number("carbs")
                s.fats += nutrition.number("fats")
                s.count += 1
                s.lastName = nutrition.foodName
                s.lastEmoji = nutrition["emoji"] as? String
                s.lastTime = DayKey.clock(for: date)
            }
        }
        Bridge.shared.flushInbox()
    }

    /// The app's own "ate it, didn't measure": the meal happened, that's all we claim.
    static func logUnmeasured(description: String, at date: Date, id: String, source: String) {
        Inbox.append([
            "id": id,
            "dateKey": DayKey.string(for: date),
            "time": DayKey.clock(for: date),
            "ts": date.timeIntervalSince1970 * 1000,
            "description": description,
            "source": source,
            "unmeasured": true,
        ])
        Bridge.shared.flushInbox()
    }
}

enum Notifier {
    /// Show banners even while the app is open, so a failure isn't silent.
    private final class ForegroundPresenter: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
            completionHandler([.banner, .list])
        }
    }

    private static let presenter = ForegroundPresenter()

    static func install() {
        UNUserNotificationCenter.current().delegate = presenter
    }

    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        )
    }
}

/// A captured meal not yet analysed. Persisted so a swipe-away, a dead zone or a
/// killed app only delays it.
struct Draft: Codable, Identifiable {
    let id: String
    let createdAt: Date
    var description: String
    var imageFile: String?
    var attempts: Int
    var lastError: String?
    var source: String
}

/// Runs captured meals through the model in the background, so you can close
/// the app the moment you hit "Log it".
@MainActor
final class MealProcessor: ObservableObject {
    static let shared = MealProcessor()

    /// After this many failures the meal is logged unmeasured rather than lost.
    private let maxAttempts = 3
    private let draftsURL = supportDirectory.appendingPathComponent("drafts.json")

    @Published private(set) var drafts: [Draft] = []
    private var running: Set<String> = []

    var pendingCount: Int { drafts.count }

    private init() {
        if let data = try? Data(contentsOf: draftsURL),
           let saved = try? JSONDecoder().decode([Draft].self, from: data) {
            drafts = saved
        }
    }

    func submit(description: String, image: UIImage?, source: String = "widget") {
        let id = UUID().uuidString
        var imageFile: String?
        if let jpeg = image?.jpegForUpload() {
            let name = "\(id).jpg"
            if (try? jpeg.write(to: supportDirectory.appendingPathComponent(name))) != nil { imageFile = name }
        }
        enqueue(Draft(id: id, createdAt: Date(), description: description, imageFile: imageFile,
                      attempts: 0, lastError: nil, source: source))
    }

    /// For a Siri/Shortcuts run that couldn't reach the model: keep it for later.
    func enqueueForRetry(id: String, description: String, jpeg: Data?, createdAt: Date, error: String, source: String) {
        var imageFile: String?
        if let jpeg, (try? jpeg.write(to: supportDirectory.appendingPathComponent("\(id).jpg"))) != nil {
            imageFile = "\(id).jpg"
        }
        drafts.append(Draft(id: id, createdAt: createdAt, description: description, imageFile: imageFile,
                            attempts: 1, lastError: error, source: source))
        persist()
    }

    func processPending() {
        for draft in drafts where !running.contains(draft.id) {
            process(draft)
        }
    }

    private func enqueue(_ draft: Draft) {
        drafts.append(draft)
        persist()
        process(draft)
    }

    private func process(_ draft: Draft) {
        running.insert(draft.id)
        let task = BackgroundTask(name: "analyse-meal")

        Task { @MainActor in
            defer {
                running.remove(draft.id)
                task.end()
            }
            let image = draft.imageFile.flatMap { try? Data(contentsOf: supportDirectory.appendingPathComponent($0)) }
            do {
                let nutrition = try await FoodAnalyzer.analyze(description: draft.description, imageJPEG: image)
                remove(draft.id)
                MealLogger.log(nutrition: nutrition, description: draft.description, at: draft.createdAt,
                               id: draft.id, source: draft.source)
                let kcal = Int(nutrition.number("calories").rounded())
                let protein = Int(nutrition.number("protein").rounded())
                Notifier.post("\(nutrition["emoji"] as? String ?? "🍽️") \(nutrition.foodName)",
                              "Logged · \(kcal) kcal · \(protein) g protein")
            } catch {
                var updated = draft
                updated.attempts += 1
                updated.lastError = error.localizedDescription
                if updated.attempts >= maxAttempts {
                    remove(draft.id)
                    MealLogger.logUnmeasured(description: draft.description, at: draft.createdAt,
                                             id: draft.id, source: draft.source)
                    Notifier.post("Noted without numbers",
                                  "Couldn't analyse it (\(error.localizedDescription)). It's in today's log as unmeasured.")
                } else {
                    replace(updated)
                    Notifier.post("Couldn't analyse that yet",
                                  "\(error.localizedDescription) It'll retry next time you open Nutrition.")
                }
            }
        }
    }

    private func replace(_ draft: Draft) {
        guard let i = drafts.firstIndex(where: { $0.id == draft.id }) else { return }
        drafts[i] = draft
        persist()
    }

    private func remove(_ id: String) {
        guard let i = drafts.firstIndex(where: { $0.id == id }) else { return }
        if let file = drafts[i].imageFile {
            try? FileManager.default.removeItem(at: supportDirectory.appendingPathComponent(file))
        }
        drafts.remove(at: i)
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(drafts) {
            try? data.write(to: draftsURL, options: .atomic)
        }
        WidgetState.setPending(drafts.count)
    }
}

/// Asks iOS for time to finish a request after the app leaves the foreground.
@MainActor
final class BackgroundTask {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            Task { @MainActor in self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

extension UIImage {
    /// Same budget as the web app: long edge 1024px, JPEG. Full-size phone photos
    /// cost more per request without improving the estimate.
    func jpegForUpload(maxEdge: CGFloat = 1024, quality: CGFloat = 0.8) -> Data? {
        let longest = max(size.width, size.height)
        guard longest > 0 else { return nil }
        let scale = min(1, maxEdge / longest)
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: quality)
    }
}
