import SwiftUI
import UniformTypeIdentifiers
import WebKit
import WidgetKit

/// Owns the web view that runs the React app, and is the only thing that talks
/// to it.
///
/// Web → native (window.webkit.messageHandlers.native.postMessage):
///   ready    the store is mounted and listening; push the inbox
///   config   OpenRouter key and models, so native capture can call the model
///   summary  today's totals, for the widget
///   ack      inbox items the web store has taken in; drop them
///   theme    light / dark, so the edges match
///   capture  open the native capture screen
///
/// Native → web: a `native-inbox` CustomEvent carrying meals logged from the
/// widget or Siri while the web app wasn't looking.
@MainActor
final class Bridge: NSObject, ObservableObject {
    static let shared = Bridge()

    @Published var isDark = true

    private(set) lazy var webView: WKWebView = makeWebView()
    private var webReady = false
    private var downloadDestination: URL?

    private func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(AppSchemeHandler(), forURLScheme: AppSchemeHandler.scheme)
        config.userContentController.add(self, name: "native")
        // Before first paint, so the system fonts and native touch rules in
        // index.css apply without a flash of the web styling.
        config.userContentController.addUserScript(WKUserScript(
            source: "document.documentElement.classList.add('ios-app');",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true

        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.bounces = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.allowsBackForwardNavigationGestures = false
        if #available(iOS 16.4, *) { view.isInspectable = true }
        view.load(URLRequest(url: AppSchemeHandler.startURL))
        return view
    }

    // MARK: Native → web

    /// Hands every waiting meal to the web store. Safe to call often: the store
    /// skips ids it already has, and items stay here until it acknowledges them.
    func flushInbox() {
        guard webReady else { return }
        let items = Inbox.all()
        guard !items.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: items),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript(
            "window.dispatchEvent(new CustomEvent('native-inbox', { detail: \(json) }));",
            completionHandler: nil
        )
    }

    // MARK: Web → native

    private func handle(_ body: [String: Any]) {
        guard let type = body["type"] as? String else { return }
        switch type {
        case "ready":
            webReady = true
            flushInbox()
        case "config":
            AIConfig.save(from: body)
        case "summary":
            applySummary(body)
        case "ack":
            let ids = (body["ids"] as? [Any])?.compactMap { $0 as? String } ?? []
            Inbox.remove(ids: Set(ids))
        case "theme":
            isDark = (body["theme"] as? String) != "light"
        case "haptic":
            Haptics.play(body["kind"] as? String ?? "tap")
        case "capture":
            Router.shared.open((body["mode"] as? String) == "text" ? .text : .photo)
        default:
            break
        }
    }

    private func applySummary(_ body: [String: Any]) {
        func num(_ key: String) -> Double { (body[key] as? NSNumber)?.doubleValue ?? 0 }
        let snapshot = WidgetSnapshot(
            dateKey: body["dateKey"] as? String ?? DayKey.string(),
            calories: num("calories"),
            protein: num("protein"),
            carbs: num("carbs"),
            fats: num("fats"),
            targetCalories: num("targetCalories"),
            targetProtein: num("targetProtein"),
            count: (body["count"] as? NSNumber)?.intValue ?? 0,
            lastName: body["lastName"] as? String,
            lastEmoji: body["lastEmoji"] as? String,
            lastTime: body["lastTime"] as? String,
            pending: MealProcessor.shared.pendingCount
        )
        WidgetState.write(snapshot)
    }

    // MARK: Presenting native UI over the web view

    private func present(_ controller: UIViewController) {
        guard let scene = UIApplication.shared.connectedScenes.first(where: { $0 is UIWindowScene }) as? UIWindowScene,
              let root = scene.keyWindow?.rootViewController else { return }
        var top = root
        while let next = top.presentedViewController { top = next }
        controller.popoverPresentationController?.sourceView = top.view
        top.present(controller, animated: true)
    }
}

/// Haptics for the web app, which has no vibration API inside WKWebView.
@MainActor
enum Haptics {
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let selection = UISelectionFeedbackGenerator()
    private static let notification = UINotificationFeedbackGenerator()

    static func play(_ kind: String) {
        switch kind {
        case "tap":
            // Short and soft, not a click.
            soft.impactOccurred(intensity: 0.6)
            soft.prepare()
        case "select":
            selection.selectionChanged()
        case "success":
            notification.notificationOccurred(.success)
        case "warning":
            notification.notificationOccurred(.warning)
        case "error":
            notification.notificationOccurred(.error)
        default:
            break
        }
    }
}

/// Writes the widget's snapshot and asks WidgetKit to redraw, but only when
/// something actually changed.
@MainActor
enum WidgetState {
    static func write(_ snapshot: WidgetSnapshot) {
        if SharedStore.readSnapshot() == snapshot { return }
        SharedStore.writeSnapshot(snapshot)
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func update(_ change: (inout WidgetSnapshot) -> Void) {
        let today = DayKey.string()
        let current = SharedStore.readSnapshot()
        var snapshot = current?.dateKey == today ? current! : WidgetSnapshot.empty(for: today, like: current)
        change(&snapshot)
        write(snapshot)
    }

    static func setPending(_ count: Int) {
        update { $0.pending = count }
    }
}

// MARK: - WKScriptMessageHandler

extension Bridge: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        handle(body)
    }
}

// MARK: - Navigation, new windows, JS dialogs, downloads

extension Bridge: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if navigationAction.shouldPerformDownload { return .download }
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else { return .allow }
        if scheme == AppSchemeHandler.scheme || scheme == "blob" || scheme == "about" || scheme == "data" {
            return .allow
        }
        // Anything off-app (openrouter.ai links and so on) goes to Safari.
        _ = await UIApplication.shared.open(url)
        return .cancel
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webReady = false
        webView.load(URLRequest(url: AppSchemeHandler.startURL))
    }

    /// target="_blank" links: open in Safari rather than silently doing nothing.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { UIApplication.shared.open(url) }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in done.resume() })
            present(alert)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: false) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in done.resume(returning: true) })
            present(alert)
        }
    }

    // Backup export: the web app "downloads" a blob; hand the file to the share sheet.
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(suggestedFilename)
        try? FileManager.default.removeItem(at: url)
        downloadDestination = url
        return url
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let url = downloadDestination else { return }
        downloadDestination = nil
        present(UIActivityViewController(activityItems: [url], applicationActivities: nil))
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloadDestination = nil
    }
}

// MARK: - Hosting

struct WebViewHost: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { Bridge.shared.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// Serves the bundled web build from app://localhost/. A real origin (rather
/// than file://) keeps ES modules, fetch and localStorage behaving exactly as
/// they do on the web.
@MainActor
final class AppSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "app"
    static let startURL = URL(string: "app://localhost/index.html")!

    private let root: URL = (Bundle.main.resourceURL ?? Bundle.main.bundleURL)
        .appendingPathComponent("dist", isDirectory: true)
        .standardizedFileURL

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else { return }
        var path = url.path
        if path.isEmpty || path == "/" { path = "/index.html" }
        let file = root.appendingPathComponent(String(path.dropFirst())).standardizedFileURL

        guard file.path.hasPrefix(root.path),
              let data = try? Data(contentsOf: file) else {
            let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(Data())
            urlSchemeTask.didFinish()
            return
        }

        let headers = [
            "Content-Type": Self.mimeType(for: file),
            "Content-Length": String(data.count),
            "Cache-Control": "no-cache",
        ]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    private static func mimeType(for file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "html": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json"
        case "webmanifest": return "application/manifest+json"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "woff2": return "font/woff2"
        default:
            return UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}
