import AppKit
import WebKit
import Network
import RBearCore

/// A small browser window for a Wi-Fi login page. All its traffic goes through
/// the VPN service's login proxy, the only thing the kill switch lets out then.
@MainActor
final class WiFiLoginWindow: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    static let shared = WiFiLoginWindow()
    private var window: NSWindow?
    private var web: WKWebView?
    private var retries = 0
    private var onClose: (() -> Void)?

    /// `onClose` runs when the user closes the window (not on `close()`).
    func show(_ info: WiFiLoginInfo, onClose: @escaping () -> Void) {
        close()
        guard let url = URL(string: info.url), let port = NWEndpoint.Port(rawValue: UInt16(clamping: info.port)) else { return }
        self.onClose = onClose
        let proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: port))
        proxy.applyCredential(username: info.user, password: info.password)
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.websiteDataStore.proxyConfigurations = [proxy]
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = self
        web.uiDelegate = self
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 640),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "Wi-Fi login — everything else stays blocked"
        w.contentView = web
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.delegate = self
        w.center()
        window = w
        self.web = web
        retries = 0
        web.load(URLRequest(url: url))
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }

    func close() {
        onClose = nil
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        let done = onClose
        onClose = nil
        web?.stopLoading()
        web = nil
        window = nil
        done?()
    }

    /// The proxy needs a moment to start, so the first load may fail.
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled,
              let url = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL else { return }
        guard retries < 10 else {
            webView.loadHTMLString("<body style='font:15px -apple-system;padding:40px'>The login page didn't open. Close this window and try again.</body>", baseURL: nil)
            return
        }
        retries += 1
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self, self.web === webView else { return }
            webView.load(URLRequest(url: url))
        }
    }

    /// Links that want a new window open in this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        webView.load(action.request)
        return nil
    }
}
