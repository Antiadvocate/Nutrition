import AppIntents
import UIKit
import UniformTypeIdentifiers

/// Logs a meal without opening the app: Siri, Shortcuts, the Action button.
/// In Shortcuts it can be chained after "Take Photo" and "Dictate Text" for a
/// photo log that never shows the app at all.
struct LogMealIntent: AppIntent {
    static let title: LocalizedStringResource = "Log a meal"
    static let description = IntentDescription(
        "Describe what you ate, optionally with a photo. Nutrition estimates it and adds it to today without opening."
    )
    static let openAppWhenRun = false

    @Parameter(title: "What you ate", requestValueDialog: "What did you eat?")
    var meal: String

    @Parameter(title: "Photo", supportedContentTypes: [.image])
    var photo: IntentFile?

    static var parameterSummary: some ParameterSummary {
        Summary("Log \(\.$meal)") {
            \.$photo
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let jpeg = photo.flatMap { UIImage(data: $0.data)?.jpegForUpload() }
        let id = UUID().uuidString
        let now = Date()
        let text = meal.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = text.isEmpty ? "Analyze the food in this image." : text

        do {
            let nutrition = try await FoodAnalyzer.analyze(description: description, imageJPEG: jpeg)
            MealLogger.log(nutrition: nutrition, description: description, at: now, id: id, source: "siri")
            let kcal = Int(nutrition.number("calories").rounded())
            let protein = Int(nutrition.number("protein").rounded())
            return .result(dialog: "Logged \(nutrition.foodName): about \(kcal) calories, \(protein) grams of protein.")
        } catch {
            MealProcessor.shared.enqueueForRetry(id: id, description: description, jpeg: jpeg, createdAt: now,
                                                 error: error.localizedDescription, source: "siri")
            return .result(dialog: "Couldn't estimate it just now: \(error.localizedDescription) It's saved and will retry when you open Nutrition.")
        }
    }
}

/// Opens straight into the camera. For the Action button or a Control Center shortcut.
struct SnapMealIntent: AppIntent {
    static let title: LocalizedStringResource = "Snap a meal"
    static let description = IntentDescription("Open Nutrition straight to the camera to photograph a meal.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        Router.shared.open(.photo)
        return .result()
    }
}

struct NutritionShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: LogMealIntent(),
            phrases: [
                "Log a meal in \(.applicationName)",
                "Log food in \(.applicationName)",
                "\(.applicationName) log a meal",
            ],
            shortTitle: "Log a meal",
            systemImageName: "fork.knife"
        )
        AppShortcut(
            intent: SnapMealIntent(),
            phrases: [
                "Snap a meal in \(.applicationName)",
                "\(.applicationName) camera",
            ],
            shortTitle: "Snap a meal",
            systemImageName: "camera.fill"
        )
    }
}
