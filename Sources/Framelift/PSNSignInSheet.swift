// SPDX-License-Identifier: AGPL-3.0-only
// The PlayStation sign-in sheet: picks up the code from Sony's redirect in the browser, the clipboard or a web view.
import AppKit
import Combine
import RemotePlay
import SwiftUI
import WebKit

/// Reads the address of the front tab of the user's default browser while they sign in, so the Sony
/// redirect is picked up without copy/paste. Uses Apple Events (one-time "control <browser>" consent).
/// ASWebAuthenticationSession can't be used: Sony's https redirect is on a domain this app can't claim.
@MainActor
final class BrowserSignInWatcher {
    struct Browser { let name: String; let urlScript: String; let closeScript: String }

    enum ScriptResult: Equatable {
        case output(String)
        case automationDenied
        case failed
    }

    private static let safariLike = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]
    private static let chromiumLike = [
        "com.google.Chrome", "com.google.Chrome.canary", "com.microsoft.edgemac",
        "com.brave.Browser", "company.thebrowser.Browser", "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera", "org.chromium.Chromium",
    ]

    /// The default browser, if it can be scripted; nil means fall back to the clipboard.
    let browser: Browser?
    let displayName: String
    private var timer: Timer?
    private var denied = false
    /// One browser query at a time; a hung browser must not pile up osascript processes.
    private var querying = false
    /// Bumped by stop(), so a query that was running when the watch ended is ignored.
    private var attempt = 0
    private static let scriptQueue = DispatchQueue(label: "framelift.signin.browser", qos: .userInitiated)
    /// Set once the front tab showed Sony's sign-in page during this attempt. A redirect tab left over
    /// from an earlier attempt (expired code) is ignored until then.
    private var sawSignInPage = false

    init() {
        let appURL = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)
        let id = appURL.flatMap { Bundle(url: $0)?.bundleIdentifier } ?? ""
        let name = appURL.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? L("your browser")
        displayName = name
        if Self.safariLike.contains(id) {
            browser = Browser(
                name: name,
                urlScript: "tell application id \"\(id)\" to if (count of windows) > 0 then return URL of current tab of front window",
                closeScript: "tell application id \"\(id)\" to close current tab of front window")
        } else if Self.chromiumLike.contains(id) {
            browser = Browser(
                name: name,
                urlScript: "tell application id \"\(id)\" to if (count of windows) > 0 then return URL of active tab of front window",
                closeScript: "tell application id \"\(id)\" to close active tab of front window")
        } else {
            browser = nil
        }
    }

    /// Polls the front tab until it shows the Sony redirect; `onError` reports a missing Apple Events consent.
    func start(onCode: @escaping (String) -> Void, onError: @escaping (String) -> Void) {
        stop()
        sawSignInPage = false
        guard let browser else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.queryFrontTab(of: browser, onCode: onCode, onError: onError) }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        attempt += 1
    }

    /// The Apple Event runs off the main thread: the first one waits for the Automation consent
    /// prompt, and a busy browser can hold the reply for seconds.
    private func queryFrontTab(of browser: Browser, onCode: @escaping (String) -> Void, onError: @escaping (String) -> Void) {
        guard !denied, !querying else { return }
        querying = true
        let attempt = attempt
        Self.scriptQueue.async {
            let result = Self.runScript(browser.urlScript)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.querying = false
                    guard attempt == self.attempt else { return }
                    self.handle(result, from: browser, onCode: onCode, onError: onError)
                }
            }
        }
    }

    private func handle(_ result: ScriptResult, from browser: Browser, onCode: (String) -> Void, onError: (String) -> Void) {
        switch result {
        case .automationDenied:
            denied = true
            onError(L("Allow %@ to control %@ in System Settings › Privacy & Security › Automation, or copy the address (⌘L, ⌘C).",
                      AppIdentity.displayName, browser.name))
        case .failed:
            return
        case .output(let text):
            guard let url = URL(string: text) else { return }
            if url.host?.hasSuffix("sonyentertainmentnetwork.com") == true || url.host?.hasSuffix("account.sony.com") == true {
                sawSignInPage = true
                return
            }
            guard sawSignInPage, let code = PSNSignIn.code(fromRedirect: url) else { return }
            stop()
            Self.scriptQueue.async { _ = Self.runScript(browser.closeScript) }  // close the redirect tab
            NSApp.activate()
            onCode(code)
        }
    }

    /// Runs AppleScript out of process with osascript, so it is safe on a background queue. The timeout
    /// bounds a hung browser, which would otherwise hold the reply for the 2-minute Apple Event default.
    nonisolated static func runScript(_ source: String) -> ScriptResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "with timeout of 5 seconds\n\(source)\nend timeout"]
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do { try process.run() } catch { return .failed }
        let text = output.fileHandleForReading.readDataToEndOfFile()
        let message = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return scriptResult(
            status: process.terminationStatus,
            output: String(decoding: text, as: UTF8.self),
            error: String(decoding: message, as: UTF8.self))
    }

    /// osascript reports errors only as text on stderr, ending in the AppleScript error number.
    nonisolated static func scriptResult(status: Int32, output: String, error: String) -> ScriptResult {
        if status == 0 { return .output(output.trimmingCharacters(in: .whitespacesAndNewlines)) }
        // errAEEventNotPermitted: the user declined (or has not yet allowed) Automation access.
        return error.contains("(-1743)") ? .automationDenied : .failed
    }
}

/// Signs in on Sony's page in the user's default browser, where its password AutoFill works;
/// embedded page and clipboard are fallbacks.
struct PSNSignInSheet: View {
    var onAccountID: (PSNSignIn.Account) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var status: String?
    @State private var failed = false
    @State private var embedded = false
    @State private var webAttempt = 0
    @State private var working = false
    @State private var watcher: BrowserSignInWatcher?
    @State private var authorizationTask: Task<Void, Never>?
    @State private var lastPasteboardChange = NSPasteboard.general.changeCount
    private let clipboardPoll = Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L("Sign in with PlayStation")).slipText(17, .semibold).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(L("Cancel")) { dismiss() }.buttonStyle(SlipSecondaryButtonStyle(height: 34)).focusEffectDisabled()
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            if embedded {
                // A new page after a failure: the old one has already spent its code.
                PSNWebView { code in fetchAccount(code: code) }.id(webAttempt)
                if let status {
                    Text(status).slipText(14, .medium, failed ? Slip.Palette.red : Slip.Palette.sub).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 20).padding(.top, 12)
                }
            } else {
                browserPanel
            }
            HStack {
                Spacer()
                Button(embedded ? L("Use the browser") : L("Sign in here")) {
                    embedded.toggle()
                    if embedded {
                        watcher?.stop()
                        status = nil; failed = false
                    } else {
                        openBrowser()
                    }
                }
                .buttonStyle(SlipLinkButtonStyle()).focusEffectDisabled().disabled(working)
            }
            .padding(12)
        }
        .frame(width: embedded ? 560 : 480, height: embedded ? 720 : 300)
        .background(Slip.Palette.ink)
        .onAppear { openBrowser() }
        .onChange(of: status) { if let status { AccessibilityNotification.Announcement(status).post() } }
        .onDisappear { watcher?.stop(); authorizationTask?.cancel() }
        .onReceive(clipboardPoll) { _ in if !embedded { checkClipboard() } }
    }

    private var browserPanel: some View {
        VStack(spacing: 14) {
            if working || !failed { ProgressView().controlSize(.large) }
            Text(status ?? L("Continue in %@", watcher?.displayName ?? L("your browser")))
                .slipText(15, .semibold, failed ? Slip.Palette.red : Slip.Palette.white).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(L("Reopen the sign-in page")) { openBrowser() }.buttonStyle(SlipSecondaryButtonStyle()).focusEffectDisabled()
                .disabled(working)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func openBrowser() {
        let browserWatcher = watcher ?? BrowserSignInWatcher()
        watcher = browserWatcher
        failed = false; working = false
        status = nil
        lastPasteboardChange = NSPasteboard.general.changeCount
        NSWorkspace.shared.open(PSNSignIn.loginURL)
        if browserWatcher.browser == nil {
            status = L("After signing in, copy the address from the browser.")
        }
        browserWatcher.start(
            onCode: { fetchAccount(code: $0) },
            onError: {
                status = $0; failed = true
            })
    }

    /// Fallback for browsers without scripting, or when Automation access was declined.
    private func checkClipboard() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != lastPasteboardChange else { return }
        lastPasteboardChange = pasteboard.changeCount
        guard let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
            let url = URL(string: text), let code = PSNSignIn.code(fromRedirect: url)
        else { return }
        pasteboard.clearContents()  // the one-time code shouldn't linger on the clipboard
        fetchAccount(code: code)
    }

    private func fetchAccount(code: String) {
        guard !working else { return }
        watcher?.stop()
        working = true; failed = false
        status = L("Reading the account…")
        authorizationTask = Task {
            do {
                let account = try await PSNSignIn.accountID(code: code)
                try Task.checkCancellation()
                onAccountID(account)
                dismiss()
            } catch {
                status = SlipMessages.localized(error.localizedDescription); failed = true; working = false
                if embedded { webAttempt += 1 }
            }
        }
    }
}

private struct PSNWebView: NSViewRepresentable {
    var onCode: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()  // no cookies or tokens survive the sheet
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: PSNSignIn.loginURL))
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCode: (String) -> Void
        private var delivered = false
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            if let url = action.request.url, let code = PSNSignIn.code(fromRedirect: url) {
                decisionHandler(.cancel)
                guard !delivered else { return }
                delivered = true
                onCode(code)
                return
            }
            decisionHandler(.allow)
        }
    }
}
