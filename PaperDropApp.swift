import AppKit
import SwiftUI

struct TranslationBatch: Identifiable {
    let id = UUID()
    let pdfs: [URL]
}

@main
struct PaperDropApp: App {
    private let root = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
    private let importer: PaperImporter
    @StateObject private var downloads: TranslationDownloads
    init() {
        let library = PaperLibrary(root: root.resolvingSymlinksInPath())
        importer = PaperImporter(root: library.root)
        _downloads = StateObject(wrappedValue: TranslationDownloads(library: library))
    }

    var body: some Scene {
        Window("Scholar Cortex", id: "paper-drop") {
            PaperDropWorkspace(library: PaperLibrary(root: root.resolvingSymlinksInPath()),
                               importer: importer, downloads: downloads)
        }
        .defaultSize(width: 1180, height: 740)
        .windowResizability(.contentMinSize)
    }
}

private struct PaperDropWorkspace: View {
    private enum Page { case home, preview, translation, account }

    let library: PaperLibrary
    let importer: PaperImporter
    let downloads: TranslationDownloads

    @State private var page: Page = .home
    @State private var translationBatch: TranslationBatch?

    private var readerIsVisible: Bool { page == .preview || page == .translation }

    var body: some View {
        ZStack {
            PaperDropView(importer: importer, links: library.directory,
                          showPreview: { page = .preview }, showAccount: { page = .account },
                          showTranslation: { batch in
                              page = .translation
                              translationBatch = batch
                          })
                .opacity(page == .home ? 1 : 0)
                .disabled(page != .home)
                .accessibilityHidden(page != .home)

            TranslationView(library: library, importer: importer, downloads: downloads,
                            active: readerIsVisible, history: page != .translation,
                            translationBatch: $translationBatch, back: { page = .home })
                .opacity(readerIsVisible ? 1 : 0)
                .disabled(!readerIsVisible)
                .accessibilityHidden(!readerIsVisible)

            if page == .account {
                VStack(spacing: 0) {
                    HStack {
                        Button { page = .home } label: { Label("返回", systemImage: "chevron.left") }
                        Text("ChatGPT 账号").font(.headline)
                        Spacer()
                    }
                    .padding(10)
                    Divider()
                    ChatGPTAccountView(library: library)
                }
            }
        }
        .frame(minWidth: 900, minHeight: 540)
    }
}

private struct PaperDropView: View {
    let importer: PaperImporter
    let links: URL
    let showPreview: () -> Void
    let showAccount: () -> Void
    let showTranslation: (TranslationBatch) -> Void

    @State private var sources: [URL] = []
    @State private var collections: [ZoteroCollection] = []
    @State private var server = ""
    @State private var chooseCollection = false
    @State private var isLoading = false
    @State private var isImporting = false
    @State private var hovering = false
    @State private var status = "等待 PDF"
    @State private var notes: [String] = []
    @State private var progress = 0.0
    @State private var completedExisting = 0
    @State private var completedPDFs: [URL] = []
    @State private var preflightFailures = 0

    private var busy: Bool { isLoading || isImporting || chooseCollection }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Scholar Cortex").font(.largeTitle.weight(.semibold))
                Text("将 PDF 导入 Zotero，完成后打开全文翻译。")
                    .foregroundStyle(.secondary)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.accentColor.opacity(hovering ? 0.17 : 0.06))
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor.opacity(hovering ? 0.8 : 0.45),
                                  style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                VStack(spacing: 9) {
                    Image(systemName: "doc.badge.arrow.up").font(.system(size: 30))
                        .foregroundStyle(Color.accentColor)
                    Text("将 PDF 拖到这里").font(.headline)
                    Text("可一次导入多份 PDF").font(.subheadline).foregroundStyle(.secondary)
                }
                FinderDrop(onDrop: receive, onHover: { hovering = $0 && !busy })
            }
            .frame(height: 126)
            .accessibilityLabel("PDF 拖放区域")

            HStack {
                Button("选择 PDF…", action: selectFiles).disabled(busy)
                Button("预览", action: showPreview)
                Spacer()
                Button("ChatGPT 账号", action: showAccount)
                Button("打开 AI_paper") { NSWorkspace.shared.open(links) }
            }

            VStack(alignment: .leading, spacing: 6) {
                if isLoading {
                    ProgressView().controlSize(.small)
                } else if isImporting {
                    ProgressView(value: progress)
                }
                Text(status).font(.callout.weight(.medium))
                if !notes.isEmpty {
                    ScrollView {
                        Text(notes.joined(separator: "\n")).font(.footnote).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 85)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(width: 530, height: 390)
        .sheet(isPresented: $chooseCollection) {
            ZoteroCollectionPicker(heading: "选择 Zotero 分类",
                detail: "点击分类后导入 \(sources.count) 份 PDF。",
                collections: collections, importer: importer, server: server,
                choose: startImport, cancel: cancelImport)
        }
    }

    private func selectFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        if panel.runModal() == .OK { _ = receive(panel.urls) }
    }

    @discardableResult
    private func receive(_ urls: [URL]) -> Bool {
        guard !busy else { return false }
        var seen = Set<URL>()
        sources = urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == "pdf" }
            .map(\.standardizedFileURL)
            .filter { seen.insert($0).inserted }
        notes = []
        guard !sources.isEmpty else {
            status = "请拖入本地 PDF 文件。"
            return false
        }

        if urls.contains(where: { $0.pathExtension.lowercased() != "pdf" }) {
            notes = ["已跳过非 PDF 文件。"]
        }
        status = "正在核对 Zotero 中已有的 PDF…"
        completedExisting = 0
        completedPDFs = []
        preflightFailures = 0
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                (server, collections) = try await importer.collections()
                let checked = try await importer.completeExisting(sources, server: server)
                sources = []
                for (file, result) in checked {
                    switch result {
                    case .success(let pdf?):
                        completedExisting += 1
                        completedPDFs.append(pdf)
                    case .success(nil):
                        sources.append(file)
                    case .failure(let error):
                        preflightFailures += 1
                        notes.append("\(file.lastPathComponent) · \(error.localizedDescription)")
                    }
                }
                guard !sources.isEmpty else {
                    status = summary(imported: 0, existing: completedExisting, failed: preflightFailures)
                    openTranslation()
                    return
                }
                if completedExisting > 0 {
                    notes.append("已补齐 \(completedExisting) 份已有 PDF 的入库后操作。")
                }
                status = "等待选择分类"
                chooseCollection = true
            } catch {
                status = "无法核对 Zotero 文库"
                notes.append(error.localizedDescription)
            }
        }
        return true
    }

    private func cancelImport() {
        chooseCollection = false
        status = completedExisting == 0 ? "已取消"
            : "已处理 \(completedExisting) 份已有 PDF · 已取消新 PDF 导入"
        sources = []
    }

    private func startImport(_ collection: ZoteroCollection) {
        let batch = sources
        let serverID = server
        chooseCollection = false
        isImporting = true
        progress = 0
        Task {
            var imported = 0
            var existing = completedExisting
            var failed = preflightFailures
            defer { isImporting = false; sources = [] }
            for (index, file) in batch.enumerated() {
                status = "正在导入 \(index + 1)/\(batch.count) · \(collection.path)"
                do {
                    switch try await importer.importPaper(file, collection: collection, server: serverID) {
                    case .imported(let pdf):
                        imported += 1
                        completedPDFs.append(pdf)
                    case .alreadyStored(let pdf):
                        existing += 1
                        completedPDFs.append(pdf)
                    }
                } catch {
                    failed += 1
                    notes.append("\(file.lastPathComponent) · \(error.localizedDescription)")
                }
                progress = Double(index + 1) / Double(batch.count)
            }
            status = summary(imported: imported, existing: existing, failed: failed)
            openTranslation()
        }
    }

    private func openTranslation() {
        var seen = Set<String>()
        let pdfs = completedPDFs.filter { seen.insert($0.resolvingSymlinksInPath().path).inserted }
        guard !pdfs.isEmpty else { return }
        showTranslation(TranslationBatch(pdfs: pdfs))
    }

    private func summary(imported: Int, existing: Int, failed: Int) -> String {
        var parts: [String] = []
        if imported > 0 { parts.append("已导入 \(imported) 份新 PDF") }
        if existing > 0 { parts.append("已处理 \(existing) 份已有 PDF") }
        if failed > 0 { parts.append("\(failed) 份未完成") }
        return parts.joined(separator: " · ")
    }
}

struct ZoteroCollectionPicker: View {
    let heading: String
    let detail: String
    let collections: [ZoteroCollection]
    var excludedKey: String? = nil
    let importer: PaperImporter
    let server: String
    var creationOnly = false
    let choose: (ZoteroCollection) -> Void
    let cancel: () -> Void

    @State private var filter = ""
    @State private var showCreation = false
    @State private var name = ""
    @State private var parentKey: String?
    @State private var creating = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(heading).font(.title2.weight(.semibold))
            if !detail.isEmpty { Text(detail).foregroundStyle(.secondary) }
            if !creationOnly {
                TextField("搜索分类", text: $filter)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(collections.filter {
                            $0.key != excludedKey && (filter.isEmpty || $0.path.localizedStandardContains(filter))
                        }) { collection in
                            Button { choose(collection) } label: {
                                Label(collection.path, systemImage: "folder")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 7)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
                DisclosureGroup("新建分类", isExpanded: $showCreation) {
                    creationForm.padding(.top, 8)
                }
            } else {
                creationForm
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).font(.callout)
            }
            Button("取消", action: cancel)
                .keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(20)
        .frame(width: 480, height: creationOnly ? nil : 420)
        .disabled(creating)
        .interactiveDismissDisabled(creating)
    }

    private var creationForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("新分类名称", text: $name)
                .onSubmit(create)
            Picker("上级分类", selection: $parentKey) {
                Text("顶层分类").tag(nil as String?)
                ForEach(collections) { collection in
                    Text(collection.path).tag(Optional(collection.key))
                }
            }
            HStack {
                if creating { ProgressView().controlSize(.small) }
                Button(creationOnly ? "创建" : "新建并使用", action: create)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func create() {
        guard !creating, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        creating = true
        errorMessage = nil
        Task {
            defer { creating = false }
            do {
                let collection = try await importer.createCollection(name: name, parentKey: parentKey, server: server)
                if collection.key == excludedKey {
                    errorMessage = "这个名称已是论文当前的分类，请选择其他名称。"
                } else {
                    choose(collection)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct FinderDrop: NSViewRepresentable {
    let onDrop: ([URL]) -> Bool
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> DropView {
        let view = DropView()
        view.registerForDraggedTypes([.fileURL])
        return view
    }

    func updateNSView(_ view: DropView, context: Context) {
        view.onDrop = onDrop
        view.onHover = onHover
    }

    final class DropView: NSView {
        var onDrop: (([URL]) -> Bool)?
        var onHover: ((Bool) -> Void)?

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            onHover?(true)
            return .copy
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            onHover?(false)
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            onHover?(false)
            let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            return onDrop?(urls) ?? false
        }
    }
}
