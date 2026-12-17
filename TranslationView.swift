import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

private enum TranslationContent {
    case pdf(PDFDocument)
    case markdown(AttributedString)
}

struct TranslationView: View {
    let library: PaperLibrary
    let importer: PaperImporter
    @ObservedObject var downloads: TranslationDownloads
    let active: Bool
    let history: Bool
    @Binding var translationBatch: TranslationBatch?
    let back: () -> Void

    private struct SidebarRow: Hashable {
        let collection: String
        let paper: URL
    }

    private struct SidebarGroup: Identifiable {
        let id: String
        let title: String
        var parentID: String? = nil
        var depth = 0
        var papers: [LibraryPaper] = []
    }

    private struct CategoryMove: Identifiable {
        var id: URL { paper.id }
        let paper: LibraryPaper
        let metadata: ZoteroPaperMetadata?
        let server: String
        let source: ZoteroCollection?
        let collections: [ZoteroCollection]
    }

    private struct TranslationVersion: Equatable {
        let url: URL
        let modified: Date?
        let inode: UInt64?
        let size: UInt64?

        init(_ url: URL) {
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            self.url = url
            modified = attributes?[.modificationDate] as? Date
            inode = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
            size = (attributes?[.size] as? NSNumber)?.uint64Value
        }
    }

    @State private var catalog: ZoteroPreviewCatalog?
    @State private var metadataError: String?
    @State private var localAddedDates: [URL: Date] = [:]
    @State private var collapsedGroups: Set<String> = []
    @State private var collapsedSearchGroups: Set<String> = []
    @AppStorage("paperProvider") private var provider = PaperProvider.chatGPT
    @State private var prompts = PaperPrompts()
    @State private var promptEditor = false
    @State private var sidebarVisible = true
    @State private var notesVisible = false
    @State private var unsavedNotes: [URL: String] = [:]
    @State private var categoryMove: CategoryMove?
    @State private var createCategory = false
    @State private var selectedCollection: String?
    @State private var refresh = UUID()
    @State private var readingPositions = PDFReadingPositions()
    @State private var loadedVersion: TranslationVersion?
    @State private var papers: [LibraryPaper] = []
    @State private var selected: URL?
    @State private var search = ""
    @State private var translation: TranslationContent?
    @State private var translationError: String?
    @State private var notice = ""
    @State private var errorMessage = ""
    @State private var showError = false
    @State private var busy = false
    @State private var chatPaper: LibraryPaper?
    @State private var pendingPDFs: [URL] = []

    private var paper: LibraryPaper? { papers.first { $0.id == selected } }

    var body: some View {
        HSplitView {
            if sidebarVisible {
                sidebar
                    .frame(minWidth: 185, idealWidth: 265, maxWidth: 380)
                    .disabled(busy)
            }

            VStack(spacing: 0) {
                toolbar
                Divider()
                if let paper {
                    VSplitView {
                        paperPreview(paper)
                            .frame(minHeight: 220)
                        if notesVisible {
                            notesPane(for: paper)
                                .frame(minHeight: 125, idealHeight: 180)
                        }
                    }
                } else {
                    Text(history ? "选择一篇此前处理过的论文，查看原文和已保存的译文。" : "等待选择 PDF。")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: active ? refresh : nil) {
            guard active else { return }
            reload()
            let entries = papers
            do {
                let result = try await importer.previewCatalog(for: entries)
                try Task.checkCancellation()
                catalog = result
                metadataError = nil
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { metadataError = error.localizedDescription }
            }
        }
        .task(id: translationBatch?.id) {
            guard let batch = translationBatch else { return }
            pendingPDFs.append(contentsOf: batch.pdfs)
            if !busy { await startNextChat() }
            if translationBatch?.id == batch.id { translationBatch = nil }
        }
        .task(id: selected) { loadTranslation() }
        .task(id: search) { collapsedSearchGroups.removeAll() }
        .task(id: downloads.revision) { loadTranslation() }
        .task(id: active) {
            if active, let saved = try? library.readPrompts() { prompts = saved }
        }
        .sheet(isPresented: $promptEditor) {
            PromptEditor(draft: prompts) { updated in
                try library.savePrompts(updated)
                prompts = updated
                promptEditor = false
            } cancel: {
                promptEditor = false
            }
        }
        .sheet(item: $categoryMove) { move in
            ZoteroCollectionPicker(
                heading: move.metadata == nil ? "导入到 Zotero 分类" : "更改 Zotero 分类",
                detail: title(for: move.paper) + "\n当前分类　" + (move.source?.path
                    ?? (move.metadata == nil ? "本地论文" : "Zotero 未分类")),
                collections: move.collections, excludedKey: move.source?.key, importer: importer, server: move.server,
                choose: { destination in
                    categoryMove = nil
                    Task { await movePaper(move, to: destination) }
                }, cancel: { categoryMove = nil })
        }
        .sheet(isPresented: $createCategory) {
            if let catalog {
                ZoteroCollectionPicker(heading: "新建 Zotero 分类", detail: "",
                    collections: catalog.collections, importer: importer, server: catalog.server, creationOnly: true,
                    choose: { collection in
                        createCategory = false
                        expandCategory(collection)
                        if !collection.path.localizedStandardContains(search) { search = "" }
                        refresh = UUID()
                    }, cancel: { createCategory = false })
            }
        }
        .alert("Scholar Cortex", isPresented: $showError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func paperPreview(_ paper: LibraryPaper) -> some View {
        HSplitView {
            VStack(spacing: 0) {
                paneTitle("原文 PDF")
                PDFPreview(url: paper.pdf, positions: readingPositions).id(paper.id)
            }
            .frame(minWidth: 290)
            VStack(spacing: 0) {
                paneTitle("简体中文全文翻译")
                if !history, let chatPaper, chatPaper.id == paper.id {
                    ChatGPTPanel(paper: chatPaper, library: library, close: { self.chatPaper = nil }) { file in
                        storeTranslation(file, for: chatPaper)
                    }
                    .id(chatPaper.id)
                } else if case .pdf(let document) = translation, let loadedVersion {
                    PDFPreview(url: loadedVersion.url, document: document, positions: readingPositions)
                        .id(ObjectIdentifier(document))
                } else if case .markdown(let markdown) = translation {
                    ScrollView {
                        Text(markdown)
                            .font(.body)
                            .lineSpacing(5)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(22)
                    }
                    .id(paper.id)
                } else {
                    Text(translationError ?? downloads.status(for: paper) ?? "这篇论文还没有保存全文译文。")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 290)
        }
    }

    private func notesPane(for paper: LibraryPaper) -> some View {
        VStack(spacing: 0) {
            paneTitle("论文笔记")
            if paper.folder != nil {
                PaperNotesEditor(library: library, paper: paper, draft: $unsavedNotes[paper.id])
                    .id(paper.id)
            } else {
                Button("整理此论文并启用笔记") {
                    Task {
                        busy = true
                        defer { busy = false }
                        do {
                            let organized = try await importer.organizeForTranslation(paper)
                            reload(select: organized.id)
                            refresh = UUID()
                        } catch { report(error) }
                    }
                }
                .disabled(busy)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func title(for paper: LibraryPaper) -> String {
        catalog?.papers[paper.id]?.title ?? paper.title
    }

    private var searchQuery: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var sidebar: some View {
        let groups = sidebarGroups()
        let selection = Binding<SidebarRow?> {
            guard let selected else { return nil }
            let memberships = groups.filter { group in group.papers.contains { $0.id == selected } }
            guard let group = memberships.first(where: { $0.id == selectedCollection }) ?? memberships.first,
                  !isCollapsed(group.id) else { return nil }
            return SidebarRow(collection: group.id, paper: selected)
        } set: { row in
            guard let row else { return }
            selectedCollection = row.collection
            selected = row.paper
        }

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("搜索论文或分类", text: $search)
                    .textFieldStyle(.roundedBorder)
                Button { createCategory = true } label: { Image(systemName: "folder.badge.plus") }
                    .help("新建分类…")
                    .accessibilityLabel("新建分类")
                    .disabled(catalog == nil)
            }
            .padding([.top, .horizontal], 10)
            List(selection: selection) {
                ForEach(groups) { group in
                    let collapsed = isCollapsed(group.id)
                    Button { toggleGroup(group.id) } label: {
                        HStack(spacing: 7) {
                            Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                                .frame(width: 11)
                            Text(group.title).lineLimit(1)
                            Spacer()
                            Text(group.papers.count.formatted()).foregroundStyle(.secondary)
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.leading, CGFloat(group.depth) * 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(group.title)
                    .accessibilityHint(collapsed ? "展开分类" : "收起分类")

                    if !collapsed {
                        ForEach(group.papers) { entry in
                            Label(title(for: entry), systemImage: hasTranslation(entry) ? "checkmark.circle" : "doc")
                                .padding(.leading, CGFloat(group.depth + 1) * 16)
                                .help(title(for: entry))
                                .tag(SidebarRow(collection: group.id, paper: entry.id))
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            if let metadataError {
                Text("Zotero 分类暂不可用")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(metadataError)
                    .padding([.horizontal, .bottom], 10)
            }
        }
    }

    private func isCollapsed(_ key: String) -> Bool {
        searchQuery.isEmpty ? collapsedGroups.contains(key) : collapsedSearchGroups.contains(key)
    }

    private func toggleGroup(_ key: String) {
        if searchQuery.isEmpty {
            if collapsedGroups.remove(key) == nil { collapsedGroups.insert(key) }
        } else {
            if collapsedSearchGroups.remove(key) == nil { collapsedSearchGroups.insert(key) }
        }
    }

    private func expandCategory(_ collection: ZoteroCollection) {
        let collections = catalog?.collections ?? []
        var key: String? = collection.key
        var seen: Set<String> = []
        while let current = key, seen.insert(current).inserted {
            collapsedGroups.remove(current)
            collapsedSearchGroups.remove(current)
            key = current == collection.key ? collection.parentKey
                : collections.first(where: { $0.key == current })?.parentKey
        }
    }

    private func sidebarGroups() -> [SidebarGroup] {
        let query = searchQuery
        var groups: [String: SidebarGroup] = [:]
        var included: Set<String> = []
        for collection in catalog?.collections ?? [] {
            groups[collection.key] = SidebarGroup(id: collection.key, title: collection.name,
                                                  parentID: collection.parentKey)
            if query.isEmpty || collection.path.localizedStandardContains(query) {
                included.insert(collection.key)
            }
        }
        for paper in papers {
            let info = catalog?.papers[paper.id]
            let collections = info?.collections ?? []
            if collections.isEmpty {
                let key = info == nil ? "local" : "unfiled"
                let label = info == nil ? "本地论文" : "Zotero 未分类"
                if matchesSearch(paper, category: label, query: query) {
                    groups[key, default: SidebarGroup(id: key, title: label)].papers.append(paper)
                    included.insert(key)
                }
            } else {
                for collection in collections where matchesSearch(paper, category: collection.path, query: query) {
                    groups[collection.key, default: SidebarGroup(id: collection.key, title: collection.name,
                        parentID: collection.parentKey)].papers.append(paper)
                    included.insert(collection.key)
                }
            }
        }
        for key in Array(included) {
            var parent = groups[key]?.parentID
            while let id = parent, groups[id] != nil, included.insert(id).inserted {
                parent = groups[id]?.parentID
            }
        }
        let children = Dictionary(grouping: groups.values.filter { included.contains($0.id) }) { group in
            group.parentID.flatMap { included.contains($0) ? $0 : nil }
        }
        var visible: [SidebarGroup] = []
        var visited: Set<String> = []
        func appendChildren(of parent: String?, depth: Int) {
            for var group in (children[parent] ?? []).sorted(by: sortGroups) where visited.insert(group.id).inserted {
                group.depth = depth
                group.papers.sort(by: sortPapers)
                visible.append(group)
                if !isCollapsed(group.id) { appendChildren(of: group.id, depth: depth + 1) }
            }
        }
        appendChildren(of: nil, depth: 0)
        return visible
    }

    private func matchesSearch(_ paper: LibraryPaper, category: String, query: String) -> Bool {
        query.isEmpty || title(for: paper).localizedStandardContains(query)
            || paper.title.localizedStandardContains(query) || category.localizedStandardContains(query)
    }

    private func sortGroups(_ left: SidebarGroup, _ right: SidebarGroup) -> Bool {
        let rank = ["unfiled": 1, "local": 2]
        let leftRank = rank[left.id, default: 0]
        let rightRank = rank[right.id, default: 0]
        if leftRank != rightRank { return leftRank < rightRank }
        let order = left.title.localizedStandardCompare(right.title)
        return order == .orderedSame ? left.id < right.id : order == .orderedAscending
    }

    private func sortPapers(_ left: LibraryPaper, _ right: LibraryPaper) -> Bool {
        let leftDate = catalog?.papers[left.id]?.dateAdded ?? localAddedDates[left.id] ?? .distantPast
        let rightDate = catalog?.papers[right.id]?.dateAdded ?? localAddedDates[right.id] ?? .distantPast
        if leftDate != rightDate { return leftDate > rightDate }
        let order = title(for: left).localizedStandardCompare(title(for: right))
        return order == .orderedSame ? left.id.path < right.id.path : order == .orderedAscending
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button(action: back) { Label("返回", systemImage: "chevron.left") }
            Button { sidebarVisible.toggle() } label: { Image(systemName: "sidebar.left") }
                .help(sidebarVisible ? "收起侧边栏" : "展开侧边栏")
                .accessibilityLabel(sidebarVisible ? "收起侧边栏" : "展开侧边栏")
            if let paper {
                Text(title(for: paper)).font(.headline).lineLimit(1).help(title(for: paper))
            }
            Spacer(minLength: 8)
            let status = notice.isEmpty ? (paper.flatMap { downloads.status(for: $0) } ?? "") : notice
            if !status.isEmpty {
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(status)
            }
            Button { refresh = UUID() } label: { Image(systemName: "arrow.clockwise") }
                .help("刷新论文和译文").disabled(busy)
            if let paper {
                let isLocal = catalog?.papers[paper.id] == nil
                Button(isLocal ? "导入并分类…" : "更改分类…") { chooseCategory(for: paper) }
                    .disabled(busy || catalog == nil)
            }
            if history, let paper {
                Button("翻译") { Task { await startChrome(for: paper) } }
                    .disabled(busy)
            } else if !history {
                if !pendingPDFs.isEmpty {
                    Button("下一篇（\(pendingPDFs.count)）") {
                        Task { await startNextChat() }
                    }
                    .disabled(busy)
                }
                if let paper {
                    Menu(provider.rawValue) {
                        Button("在 Chrome 打开") {
                            Task { await startChrome(for: paper) }
                        }
                        Button("在当前页面打开 ChatGPT") {
                            Task { await openEmbeddedChat(for: paper) }
                        }
                    }.disabled(busy)
                }
            }
            Picker("AI 服务", selection: $provider) {
                ForEach(PaperProvider.allCases, id: \.self) { service in
                    Text(service.rawValue).tag(service)
                }
            }
            .labelsHidden()
            .help("选择浏览器中的论文翻译和分析服务")
            .disabled(busy)
            Menu("论文分析") {
                if let paper {
                    ForEach(prompts.analyses) { analysis in
                        Button(analysis.title) { Task { await startAnalysis(analysis, for: paper) } }
                    }
                    Divider()
                }
                Button("管理指令…") {
                    do {
                        prompts = try library.readPrompts()
                        promptEditor = true
                    } catch { report(error) }
                }
            }
            .disabled(busy)
            Button(notesVisible ? "收起笔记" : "笔记") { notesVisible.toggle() }
                .disabled(paper == nil)
            Button("导入译文…") { selectTranslation() }.disabled(paper == nil || busy)
        }
        .padding(10)
    }

    private func chooseCategory(for paper: LibraryPaper) {
        guard let catalog else { return }
        let metadata = catalog.papers[paper.id]
        let memberships = metadata?.collections ?? []
        let source = memberships.first { $0.key == selectedCollection }
            ?? catalog.collections.first { group in memberships.contains { $0.key == group.key } }
        categoryMove = CategoryMove(paper: paper, metadata: metadata, server: catalog.server,
                                    source: source, collections: catalog.collections)
    }

    private func movePaper(_ move: CategoryMove, to destination: ZoteroCollection) async {
        guard !busy else { return }
        busy = true
        notice = move.metadata == nil ? "正在导入 Zotero…" : "正在更新 Zotero 分类…"
        defer {
            busy = false
            notice = ""
        }
        do {
            if let metadata = move.metadata {
                let updated = try await importer.movePreviewPaper(move.paper, metadata: metadata,
                    from: move.source?.key, to: destination.key, server: move.server)
                catalog?.papers[move.paper.id]?.collections = updated
            } else {
                let imported = try await importer.importPreviewPaper(move.paper, collection: destination, server: move.server)
                reload(select: imported.id)
            }
            selectedCollection = destination.key
            expandCategory(destination)
            if !search.isEmpty && !destination.path.localizedStandardContains(search)
                && !title(for: move.paper).localizedStandardContains(search)
                && !move.paper.title.localizedStandardContains(search) {
                search = ""
            }
        } catch {
            report(error)
        }
        refresh = UUID()
    }

    private func paneTitle(_ name: String) -> some View {
        Text(name).font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.quaternary)
    }

    private func hasTranslation(_ entry: LibraryPaper) -> Bool {
        entry.translation != nil
    }

    private func reload(select url: URL? = nil) {
        do {
            let entries = try library.papers()
            papers = entries
            localAddedDates = Dictionary(uniqueKeysWithValues: entries.compactMap { entry in
                (try? entry.pdf.resourceValues(forKeys: [.creationDateKey]).creationDate).map { (entry.id, $0) }
            })
            let desired = url ?? selected
            selected = papers.first { $0.id == desired }?.id ?? papers.first?.id
            loadTranslation()
        } catch {
            report(error)
        }
    }

    private func loadTranslation() {
        let version = paper?.translation.map(TranslationVersion.init)
        guard loadedVersion != version || translationError != nil else { return }
        loadedVersion = version
        translation = nil
        translationError = nil
        guard let file = version?.url else { return }
        do {
            if file.pathExtension == "pdf" {
                translation = .pdf(try library.readPDFTranslation(file))
            } else {
                let markdown = try library.readTranslation(file)
                let styled = try? AttributedString(markdown: markdown,
                    options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
                translation = .markdown(styled ?? AttributedString(markdown))
            }
        } catch {
            translationError = error.localizedDescription
        }
    }

    private func startNextChat() async {
        guard !busy, !pendingPDFs.isEmpty else { return }
        let source = pendingPDFs.removeFirst()
        busy = true
        notice = "正在准备原文…"
        defer { busy = false }
        do {
            let organized = try await importer.organizeForTranslation(source)
            try Task.checkCancellation()
            try await handOffToChrome(organized)
        } catch is CancellationError {
        } catch {
            notice = ""
            report(error)
        }
    }

    private func startChrome(for paper: LibraryPaper) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await handOffToChrome(importer.organizeForTranslation(paper))
        } catch is CancellationError {
        } catch {
            report(error)
        }
    }

    private func startAnalysis(_ analysis: PaperPrompt, for paper: LibraryPaper) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let organized = try await importer.organizeForTranslation(paper)
            if organized.id != paper.id { reload(select: organized.id) }
            let url = try await downloads.startAnalysis(analysis, for: organized, provider: provider)
            openChatGPTInChrome(url)
        } catch is CancellationError {
        } catch {
            report(error)
        }
    }

    private func handOffToChrome(_ paper: LibraryPaper) async throws {
        chatPaper = nil
        reload(select: paper.id)
        defer { notice = "" }
        let destination = try await downloads.start(for: paper, provider: provider)
        openChatGPTInChrome(destination)
    }

    private func openEmbeddedChat(for paper: LibraryPaper) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let organized = try await importer.organizeForTranslation(paper)
            reload(select: organized.id)
            chatPaper = organized
        } catch {
            report(error)
        }
    }

    private func selectTranslation() {
        guard let paper else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.canChooseDirectories = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let source = panel.url else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let organized = try await importer.organizeForTranslation(paper)
                reload(select: organized.id)
                if storeTranslation(source, for: organized) {
                    chatPaper = nil
                }
            } catch {
                report(error)
            }
        }
    }

    @discardableResult
    private func storeTranslation(_ source: URL, for paper: LibraryPaper) -> Bool {
        var replace = false
        let fm = FileManager.default
        if let destination = paper.translationPDF, fm.fileExists(atPath: destination.path),
           !fm.contentsEqual(atPath: destination.path, andPath: source.path) {
            let dialog = NSAlert()
            dialog.messageText = "替换已有 PDF 译文？"
            dialog.informativeText = title(for: paper)
            dialog.addButton(withTitle: "保留已有译文")
            dialog.addButton(withTitle: "替换")
            guard dialog.runModal() == .alertSecondButtonReturn else { return false }
            replace = true
        }
        do {
            try downloads.importTranslation(source, for: paper, replace: replace)
            reload(select: paper.id)
            notice = ""
            return true
        } catch {
            report(error)
            return false
        }
    }

    private func report(_ error: Error) {
        errorMessage = error.localizedDescription
        showError = true
    }
}

private struct PaperNotesEditor: View {
    let library: PaperLibrary
    let paper: LibraryPaper
    @Binding var draft: String?

    @State private var text = ""
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextEditor(text: Binding(get: { text }, set: { value in
                guard value != text else { return }
                text = value
                save()
            }))
            .font(.body)
            .accessibilityLabel("论文笔记")
            .disabled(!loaded)

            HStack {
                if let error {
                    Text(error).foregroundStyle(.red).lineLimit(1).help(error)
                    Button("重试") { loaded ? save() : load() }
                } else {
                    Text("自动保存").foregroundStyle(.secondary)
                }
            }
            .font(.caption)
        }
        .padding(8)
        .task { if !loaded { load() } }
    }

    private func load() {
        do {
            let saved = try library.readNote(for: paper)
            text = draft ?? saved
            loaded = true
            if draft != nil { save() } else { error = nil }
        } catch {
            self.error = "无法读取笔记：" + error.localizedDescription
        }
    }

    private func save() {
        do {
            try library.saveNote(text, for: paper)
            draft = nil
            error = nil
        } catch {
            draft = text
            self.error = "笔记尚未保存：" + error.localizedDescription
        }
    }
}

private final class PDFReadingPositions {
    struct Position {
        let page: Int
        let point: CGPoint
    }

    var saved: [URL: Position] = [:]
}

private struct PDFPreview: NSViewRepresentable {
    let url: URL
    var document: PDFDocument? = nil
    let positions: PDFReadingPositions

    func makeNSView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.url = url
        view.positions = positions
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        view.document = document ?? PDFDocument(url: url.resolvingSymlinksInPath())
        view.needsRestore = positions.saved[url] != nil
        return view
    }

    func updateNSView(_ view: PreviewView, context: Context) {}

    static func dismantleNSView(_ view: PreviewView, coordinator: ()) {
        guard !view.needsRestore, let document = view.document, let destination = view.currentDestination,
              let page = destination.page, let url = view.url else { return }
        let index = document.index(for: page)
        guard index < document.pageCount else { return }
        view.positions?.saved[url] = PDFReadingPositions.Position(page: index, point: destination.point)
    }

    final class PreviewView: PDFView {
        var url: URL?
        var positions: PDFReadingPositions?
        var needsRestore = false

        override func layout() {
            super.layout()
            guard needsRestore, window != nil, !bounds.isEmpty, documentView != nil,
                  let url, let position = positions?.saved[url], let document, document.pageCount > 0,
                  let page = document.page(at: min(position.page, document.pageCount - 1)) else { return }
            needsRestore = false
            go(to: PDFDestination(page: page, at: position.point))
        }
    }
}

private struct PromptEditor: View {
    @State var draft: PaperPrompts
    let save: (PaperPrompts) throws -> Void
    let cancel: () -> Void
    @State private var selection: UUID?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("编辑指令", selection: $selection) {
                Text("全文翻译（自动）").tag(nil as UUID?)
                ForEach(draft.analyses) { prompt in Text(prompt.title).tag(Optional(prompt.id)) }
            }
            if let index = draft.analyses.firstIndex(where: { $0.id == selection }) {
                TextField("指令名称", text: $draft.analyses[index].title)
                TextEditor(text: $draft.analyses[index].body).id(selection)
            } else {
                TextEditor(text: $draft.translation).id(selection)
                Text("发送时会自动附上译文 PDF 的归档文件名。").foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("添加分析指令") {
                    let prompt = PaperPrompt(title: "自定义分析", body: "")
                    draft.analyses.append(prompt)
                    selection = prompt.id
                }
                Button("删除此分析指令") {
                    draft.analyses.removeAll { $0.id == selection }
                    selection = nil
                }
                .disabled(selection == nil)
                Spacer()
                Button("取消", action: cancel).keyboardShortcut(.cancelAction)
                Button("保存") { saveDraft() }
            }
        }
        .padding(20)
        .frame(width: 660, height: 475)
    }

    private func saveDraft() {
        let trim = CharacterSet.whitespacesAndNewlines
        guard !draft.translation.trimmingCharacters(in: trim).isEmpty,
              draft.analyses.allSatisfy({
                  !$0.title.trimmingCharacters(in: trim).isEmpty && !$0.body.trimmingCharacters(in: trim).isEmpty
              }) else {
            error = "请填写所有指令的名称和正文。"
            return
        }
        do { try save(draft) } catch { self.error = error.localizedDescription }
    }
}
