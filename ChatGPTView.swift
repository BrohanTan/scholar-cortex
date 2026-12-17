import AppKit
import SwiftUI
import WebKit

struct ChatGPTPanel: View {
    let paper: LibraryPaper
    let library: PaperLibrary
    let close: () -> Void
    let save: (URL) -> Bool

    @State private var status = "正在打开 ChatGPT。登录后将准备当前 PDF 和翻译指令。"
    @State private var pendingDownload: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Menu("更多") {
                        Button("复制翻译指令") { copyPrompt() }
                        Button("在浏览器打开") {
                            copyPrompt()
                            openChatGPTInChrome()
                        }
                        Button("在 Finder 显示 PDF") {
                            do { NSWorkspace.shared.activateFileViewerSelecting([try library.uploadPDF(for: paper)]) }
                            catch { status = error.localizedDescription }
                        }
                    }
                    Spacer()
                    Button("关闭聊天") { close() }
                }
                Text(status).font(.callout).foregroundStyle(.secondary)
                if let pendingDownload {
                    Button("保存已下载的译文…") { saveDownloaded(pendingDownload) }
                }
            }
            .padding(12)
            Divider()
            ChatGPTWebView(paper: paper, library: library, report: { status = $0 }) { url in
                if let pendingDownload { try? FileManager.default.removeItem(at: pendingDownload) }
                pendingDownload = url
                saveDownloaded(url)
            }
        }
        .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear {
            if let pendingDownload { try? FileManager.default.removeItem(at: pendingDownload) }
        }
    }

    private func copyPrompt() {
        guard let prompt = try? library.translationPrompt(downloadName: paper.downloadName) else {
            status = "无法读取翻译指令。"
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
        status = "已复制指令。浏览器中请上传本篇 PDF，粘贴后发送。"
    }

    private func saveDownloaded(_ url: URL) {
        guard save(url) else {
            status = "译文已下载。可以重试保存，或关闭聊天保留原译文。"
            return
        }
        try? FileManager.default.removeItem(at: url)
        pendingDownload = nil
        close()
    }
}

struct ChatGPTAccountView: View {
    let library: PaperLibrary
    @State private var notice = "使用 Google 登录时，请从 Chrome 开始。若账号支持邮箱登录，也可在下方直接登录。"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(notice).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("在 Chrome 登录") { openChatGPTInChrome() }
            }
            .padding(12)
            Divider()
            ChatGPTWebView(paper: nil, library: library, report: { notice = $0 }, received: { _ in })
        }
        .frame(minWidth: 640, minHeight: 480)
    }
}

func openChatGPTInChrome(_ url: URL = URL(string: "https://chatgpt.com/")!) {
    let workspace = NSWorkspace.shared
    if let chrome = workspace.urlForApplication(withBundleIdentifier: "com.google.Chrome") {
        workspace.open([url], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
    } else {
        workspace.open(url)
    }
}

private struct ChatGPTWebView: NSViewRepresentable {
    static let home = URL(string: "https://chatgpt.com/")!

    let paper: LibraryPaper?
    let library: PaperLibrary
    let report: (String) -> Void
    let received: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(paper: paper, library: library, report: report, received: received)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = Coordinator.session
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.load(URLRequest(url: Self.home))
        return webView
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        coordinator.cancelWork()
    }

    @MainActor
    final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate, WKDownloadDelegate {
        static let session = WKWebsiteDataStore.default()

        private let paper: LibraryPaper?
        private let library: PaperLibrary
        private let report: (String) -> Void
        private let received: (URL) -> Void
        private var activeDownload: (download: WKDownload, temporary: URL)?
        private var preparation: Task<Void, Never>?
        private var draftPrepared = false
        private let composerWorld = WKContentWorld.world(name: "PaperDropComposer")

        init(paper: LibraryPaper?, library: PaperLibrary, report: @escaping (String) -> Void,
             received: @escaping (URL) -> Void) {
            self.paper = paper
            self.library = library
            self.report = report
            self.received = received
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let paper, !draftPrepared, webView.url?.scheme == "https",
                  webView.url?.host == "chatgpt.com", webView.url?.path == "/" else { return }
            preparation?.cancel()
            preparation = Task { await prepareDraft(for: paper, in: webView) }
        }

        private func prepareDraft(for paper: LibraryPaper, in webView: WKWebView) async {
            do {
                var ready = false
                for _ in 0..<20 {
                    try Task.checkCancellation()
                    ready = (try await runScript(Self.findComposer + "return !!composer;", in: webView) as? Bool) == true
                    if ready { break }
                    try await Task.sleep(nanoseconds: 350_000_000)
                }
                guard ready else {
                    report("登录 ChatGPT 后会准备附件。若已登录，可在聊天中添加文件，或从「更多」打开浏览器。")
                    return
                }
                let pdf = try library.uploadPDF(for: paper)
                let size = try pdf.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0, size <= 128 * 1024 * 1024 else {
                    report("请通过聊天的「添加文件」上传这份 PDF。自动准备支持 128 MB 以内的文件。")
                    return
                }
                let file = try FileHandle(forReadingFrom: pdf)
                defer { try? file.close() }
                report("正在准备 PDF 和全文翻译指令…")
                _ = try await runScript("globalThis.paperDropChunks = []; return true;", in: webView)
                while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                    try Task.checkCancellation()
                    _ = try await runScript("""
                        if (location.origin !== "https://chatgpt.com" || location.pathname !== "/") return false;
                        globalThis.paperDropChunks.push(Uint8Array.from(atob(encoded), byte => byte.charCodeAt(0)));
                        return true;
                        """, in: webView, arguments: ["encoded": chunk.base64EncodedString()])
                }
                try Task.checkCancellation()
                let name = pdf.lastPathComponent
                let result = try await runScript(Self.findComposer + Self.attachDraft, in: webView,
                    arguments: ["filename": name, "prompt": try library.translationPrompt(downloadName: paper.downloadName)]) as? String
                guard result == "attached" else {
                    report("无法自动准备附件。请用聊天中的「添加文件」，并从「更多」复制翻译指令。")
                    return
                }
                draftPrepared = true
                report("已将 PDF 交给聊天页面并填入指令。确认附件显示后点发送，译文生成后点下载。")
            } catch is CancellationError {
            } catch {
                report("无法自动准备附件。可在聊天中添加文件，或使用默认浏览器。")
            }
        }

        private func runScript(_ script: String, in webView: WKWebView,
                               arguments: [String: Any] = [:]) async throws -> Any? {
            try Task.checkCancellation()
            return try await webView.callAsyncJavaScript(script, arguments: arguments,
                                                          in: nil, contentWorld: composerWorld)
        }

        private static let findComposer = """
            if (location.origin !== "https://chatgpt.com" || location.pathname !== "/") return false;
            const login = document.querySelector('[data-testid="login-button"], a[href="/auth/login"]');
            if (login && login.getClientRects().length) return false;
            const composer = document.querySelector(
                '#prompt-textarea, form [contenteditable="true"][role="textbox"], form textarea'
            );
            """

        private static let attachDraft = """
            const chunks = globalThis.paperDropChunks;
            delete globalThis.paperDropChunks;
            if (globalThis.paperDropAttached) return "attached";
            if (!composer || !chunks?.length || (composer.value ?? composer.textContent).trim()) return "unavailable";

            const form = composer.closest("form");
            const usable = input => !input.disabled &&
                (!input.accept || input.accept.includes("*") || input.accept.toLowerCase().includes("pdf"));
            const inputs = Array.from(document.querySelectorAll('input[type="file"]')).filter(usable);
            const input = inputs.find(candidate => form?.contains(candidate)) ?? (inputs.length === 1 ? inputs[0] : null);
            if (input?.files?.length) return "unavailable";

            composer.focus();
            if (!document.execCommand("insertText", false, prompt)) {
                if (composer instanceof HTMLTextAreaElement) {
                    Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, "value").set.call(composer, prompt);
                } else {
                    composer.textContent = prompt;
                }
                composer.dispatchEvent(new InputEvent("input", { bubbles: true, data: prompt, inputType: "insertText" }));
            }

            const transfer = new DataTransfer();
            transfer.items.add(new File(chunks, filename, { type: "application/pdf" }));
            if (input) {
                input.files = transfer.files;
                input.dispatchEvent(new Event("change", { bubbles: true, composed: true }));
            } else {
                composer.dispatchEvent(new DragEvent("drop", { bubbles: true, cancelable: true, dataTransfer: transfer }));
            }
            globalThis.paperDropAttached = true;
            return "attached";
            """

        func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
            let origin = frame.securityOrigin
            guard let paper, frame.isMainFrame, origin.protocol == "https", origin.host == "chatgpt.com" else {
                completionHandler(nil)
                return
            }
            do {
                completionHandler([try library.uploadPDF(for: paper)])
                report("已选中当前 PDF。确认翻译指令已填入后点发送。")
            } catch {
                completionHandler(nil)
                report(error.localizedDescription)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { decisionHandler(.cancel); return }
            let fromChat = action.sourceFrame.securityOrigin.protocol == "https"
                && action.sourceFrame.securityOrigin.host == "chatgpt.com"
            if action.shouldPerformDownload && fromChat && (isOpenAIPage(url) || url.scheme == "blob") {
                decisionHandler(.download)
            } else if isOpenAIPage(url) {
                decisionHandler(.allow)
                if action.targetFrame == nil { webView.load(action.request) }
            } else {
                decisionHandler(.cancel)
                if url.host == "accounts.google.com" {
                    report("Google 登录需要在 Chrome 的 ChatGPT 首页重新开始。")
                    openChatGPTInChrome()
                } else if action.navigationType == .linkActivated, url.scheme == "https" {
                    NSWorkspace.shared.open(url)
                }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            let name = response.response.suggestedFilename
            let downloadable = paper != nil && (name == paper?.downloadName || !response.canShowMIMEType)
            decisionHandler(downloadable ? .download : .allow)
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            download.delegate = self
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            download.delegate = self
        }

        func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                      suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
            guard let paper else { completionHandler(nil); return }
            guard suggestedFilename == paper.downloadName, activeDownload == nil, let folder = paper.folder,
                  PaperLibrary.folderPDF(folder)?.path == paper.pdf.path else {
                report("请下载名为 \(paper.downloadName) 的译文。也可在浏览器下载后，用「导入译文」保存。")
                completionHandler(nil)
                return
            }
            let temporary = folder.appendingPathComponent(".paperdrop-\(UUID().uuidString).pdf")
            activeDownload = (download, temporary)
            completionHandler(temporary)
            report("正在下载全文译文…")
        }

        func downloadDidFinish(_ download: WKDownload) {
            guard let activeDownload, activeDownload.download === download else { return }
            self.activeDownload = nil
            received(activeDownload.temporary)
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            guard let activeDownload, activeDownload.download === download else { return }
            self.activeDownload = nil
            try? FileManager.default.removeItem(at: activeDownload.temporary)
            report("译文下载失败。\(error.localizedDescription)")
        }

        func cancelWork() {
            preparation?.cancel()
            preparation = nil
            guard let activeDownload else { return }
            self.activeDownload = nil
            activeDownload.download.cancel { _ in
                try? FileManager.default.removeItem(at: activeDownload.temporary)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled {
                report("内嵌聊天加载失败。可点「在浏览器打开」继续。")
            }
        }

        private func isOpenAIPage(_ url: URL) -> Bool {
            guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
            return ["chatgpt.com", "auth.openai.com", "auth0.openai.com", "oaistatic.com", "oaiusercontent.com"].contains(host)
                || host.hasSuffix(".chatgpt.com") || host.hasSuffix(".oaiusercontent.com")
        }
    }
}
