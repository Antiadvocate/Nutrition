import SwiftUI

@main
struct NutritionApp: App {
    @StateObject private var router = Router.shared
    @StateObject private var bridge = Bridge.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Notifier.install()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(router)
                .environmentObject(bridge)
                .onOpenURL { router.handle($0) }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            MealProcessor.shared.processPending()
            bridge.flushInbox()
        }
    }
}

enum CaptureMode: String, Identifiable {
    case photo, text
    var id: String { rawValue }
}

/// Decides whether the capture screen is up. Deep links from the widget and
/// the "Snap a meal" shortcut both land here.
@MainActor
final class Router: ObservableObject {
    static let shared = Router()
    @Published var capture: CaptureMode?

    func handle(_ url: URL) {
        guard url.scheme == AppLinks.scheme else { return }
        let mode = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "mode" })?.value
        open(mode == "text" ? .text : .photo)
    }

    func open(_ mode: CaptureMode) {
        // Re-opening the same mode while it's up is a no-op; switching modes re-presents.
        if capture == mode { return }
        capture = mode
    }
}

struct RootView: View {
    @EnvironmentObject private var router: Router
    @EnvironmentObject private var bridge: Bridge

    var body: some View {
        // Edge to edge: the page pads itself with env(safe-area-inset-*), so the
        // tab bar runs under the home indicator as a native one does.
        WebViewHost()
            .ignoresSafeArea()
            .background((bridge.isDark ? Palette.darkBase : Palette.lightBase).ignoresSafeArea())
            .preferredColorScheme(bridge.isDark ? .dark : .light)
            .fullScreenCover(item: $router.capture) { mode in
                CaptureView(mode: mode) { router.capture = nil }
            }
    }
}

enum Palette {
    static let darkBase = Color(red: 6 / 255, green: 6 / 255, blue: 8 / 255)
    static let lightBase = Color(red: 250 / 255, green: 250 / 255, blue: 252 / 255)
}
