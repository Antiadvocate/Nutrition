import SwiftUI
import WidgetKit

@main
struct NutritionWidgets: WidgetBundle {
    var body: some Widget {
        SnapWidget()
        DescribeWidget()
    }
}

// MARK: - Timeline

struct MealEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    /// False when no shared container resolved: the widget is a launcher only.
    let linked: Bool
}

struct MealProvider: TimelineProvider {
    func placeholder(in context: Context) -> MealEntry {
        MealEntry(date: Date(), snapshot: .sample, linked: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (MealEntry) -> Void) {
        completion(context.isPreview && SharedStore.readSnapshot() == nil ? placeholder(in: context) : entry(at: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MealEntry>) -> Void) {
        let now = Date()
        let midnight = Calendar.current.startOfDay(for: now.addingTimeInterval(24 * 60 * 60))
        // A second entry at midnight zeroes the totals even if the app isn't opened.
        completion(Timeline(entries: [entry(at: now), entry(at: midnight)], policy: .after(midnight)))
    }

    private func entry(at date: Date) -> MealEntry {
        let today = DayKey.string(for: date)
        let stored = SharedStore.readSnapshot()
        let snapshot = stored?.dateKey == today ? stored! : WidgetSnapshot.empty(for: today, like: stored)
        return MealEntry(date: date, snapshot: snapshot, linked: SharedStore.container != nil)
    }
}

extension WidgetSnapshot {
    static let sample = WidgetSnapshot(
        dateKey: "", calories: 1240, protein: 82, carbs: 120, fats: 44,
        targetCalories: 2200, targetProtein: 150, count: 3,
        lastName: "Salmon bowl", lastEmoji: "🍣", lastTime: "1:05 PM", pending: 0
    )
}

// MARK: - Look

private enum Style {
    static let base = Color(red: 6 / 255, green: 6 / 255, blue: 8 / 255)
    static let tile = Color.white.opacity(0.08)
    static let dim = Color.white.opacity(0.55)
    static let ring = LinearGradient(
        colors: [Color(red: 0.23, green: 0.51, blue: 0.96), Color(red: 0.06, green: 0.73, blue: 0.51), Color(red: 0.96, green: 0.62, blue: 0.04)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
}

private func kcal(_ value: Double) -> String {
    Int(value.rounded()).formatted(.number.grouping(.automatic))
}

private struct CameraBadge: View {
    var symbol = "camera.fill"
    var size: CGFloat = 44
    var body: some View {
        ZStack {
            Circle().fill(Style.ring)
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(Style.base)
        }
        .frame(width: size, height: size)
    }
}

private struct TodayLine: View {
    let snapshot: WidgetSnapshot
    let linked: Bool
    var body: some View {
        if !linked {
            Text("Tap to log")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Style.dim)
        } else if snapshot.pending > 0 {
            Label("Analysing \(snapshot.pending)…", systemImage: "sparkles")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Style.dim)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Text(kcal(snapshot.calories))
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                Text(snapshot.targetCalories > 0 ? "of \(kcal(snapshot.targetCalories)) kcal" : "kcal today")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Style.dim)
            }
        }
    }
}

// MARK: - Snap widget (camera)

struct SnapWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SnapMeal", provider: MealProvider()) { entry in
            SnapWidgetView(entry: entry)
        }
        .configurationDisplayName("Snap a meal")
        .description("Opens straight to the camera. Add a line, tap Log it, close the app. It's estimated and logged in the background.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

struct SnapWidgetView: View {
    let entry: MealEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .containerBackground(for: .widget) {
                switch family {
                case .accessoryCircular, .accessoryRectangular: Color.clear
                default: Style.base
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "camera.fill").font(.system(size: 20, weight: .semibold))
            }
            .widgetURL(AppLinks.snap)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label("Snap a meal", systemImage: "camera.fill")
                    .font(.headline)
                if entry.linked {
                    Text("\(kcal(entry.snapshot.calories)) kcal today")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(AppLinks.snap)
        case .systemMedium:
            medium
        default:
            small
        }
    }

    /// Small widgets are one tap target: the whole thing opens the camera.
    private var small: some View {
        VStack(alignment: .leading, spacing: 0) {
            CameraBadge()
            Spacer(minLength: 6)
            TodayLine(snapshot: entry.snapshot, linked: entry.linked)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(AppLinks.snap)
    }

    private var medium: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                TodayLine(snapshot: entry.snapshot, linked: entry.linked)
                if entry.linked {
                    if entry.snapshot.targetProtein > 0 || entry.snapshot.protein > 0 {
                        Text("\(Int(entry.snapshot.protein.rounded())) g protein" +
                             (entry.snapshot.targetProtein > 0 ? " of \(Int(entry.snapshot.targetProtein))" : ""))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Style.dim)
                    }
                    Spacer(minLength: 0)
                    if let name = entry.snapshot.lastName {
                        Text("\(entry.snapshot.lastEmoji ?? "🍽️") \(name)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                        if let time = entry.snapshot.lastTime {
                            Text(time).font(.system(size: 10)).foregroundStyle(Style.dim)
                        }
                    } else {
                        Text("Nothing logged yet")
                            .font(.system(size: 12))
                            .foregroundStyle(Style.dim)
                    }
                } else {
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

            VStack(spacing: 10) {
                Link(destination: AppLinks.snap) {
                    action("camera.fill", "Snap", filled: true)
                }
                Link(destination: AppLinks.describe) {
                    action("text.bubble.fill", "Describe", filled: false)
                }
            }
            .frame(width: 118)
        }
    }

    private func action(_ symbol: String, _ title: String, filled: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
            Text(title).font(.system(size: 13, weight: .semibold))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(filled ? Style.base : .white)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(filled ? AnyShapeStyle(Style.ring) : AnyShapeStyle(Style.tile))
        )
    }
}

// MARK: - Describe widget (text)

struct DescribeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "DescribeMeal", provider: MealProvider()) { entry in
            DescribeWidgetView(entry: entry)
        }
        .configurationDisplayName("Describe a meal")
        .description("Opens straight to a text box. Type or dictate what you ate.")
        .supportedFamilies([.systemSmall, .accessoryCircular])
    }
}

struct DescribeWidgetView: View {
    let entry: MealEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if family == .accessoryCircular {
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "text.bubble.fill").font(.system(size: 19, weight: .semibold))
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    CameraBadge(symbol: "text.bubble.fill")
                    Spacer(minLength: 6)
                    Text("Describe")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("what you ate")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Style.dim)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .widgetURL(AppLinks.describe)
        .containerBackground(for: .widget) {
            if family == .accessoryCircular { Color.clear } else { Style.base }
        }
    }
}
