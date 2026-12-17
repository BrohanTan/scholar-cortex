import Darwin
import Foundation
import PDFKit

struct LibraryPaper: Identifiable, Hashable {
    let pdf: URL
    let folder: URL?

    var id: URL { pdf }
    var title: String { folder?.lastPathComponent ?? pdf.deletingPathExtension().lastPathComponent }
    var translationPDF: URL? { folder?.appendingPathComponent("全文翻译.pdf") }
    var translation: URL? {
        guard let folder else { return nil }
        let candidates = ["全文翻译.pdf", "全文翻译.md"]
        return candidates.map { folder.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
    var downloadName: String { "PaperDrop-\(digestText(title).prefix(12)).pdf" }

    static let defaultTranslationPrompt: String = {
        """
        请将本对话中我上传的整篇 PDF 逐节、逐段翻译为简体中文，生成一份可下载的 PDF 译文。交付独立排版的纯中文译文 PDF。不要附上、拼接、嵌入或截图复制任何原始英文页面，不要做中英对照、双栏对照或交替排页。每一页都只排版中文译文，以文字忠实重绘或描述原图中的信息，禁止把带英文的原图整张贴进去。
        从标题、摘要到正文、脚注、附录、参考文献都要覆盖。保留原有结构和编号、公式、表格数据、图表标题、引文和 DOI；图表中的可辨文字也请翻译。参考文献保留原始书目信息。首次出现的关键术语可在中文后附原文。不可辨读处注明原 PDF 页码，不要猜测。
        使用支持简体中文的字体并嵌入 PDF，让中文可以选中和搜索。生成后逐页抽取文字并检查页面渲染，确认没有英文标题、摘要、正文段落、图注或整页英文，也没有缺字、重叠和截断。只有专有名词、缩写、公式符号、代码、DOI 和参考文献的书目信息可以保留原样。发现混入原文页时改用译文重新排版，复查通过后再交付。
        长文请分批处理后合并为一份 PDF，按原文页序核对覆盖范围。在文件末尾注明已覆盖页码及任何未能处理的部分。请返回该 PDF 文件的下载链接。
        """
    }()
}

struct PaperPrompt: Codable, Identifiable {
    var id = UUID()
    var title: String
    var body: String
}

struct PaperPrompts: Codable {
    var translation = LibraryPaper.defaultTranslationPrompt
    var analyses = PaperAnalysis.allCases.map { PaperPrompt(title: $0.rawValue, body: $0.prompt) }
}

struct PaperLibrary {
    let root: URL
    private let fm = FileManager.default

    var directory: URL { root.appendingPathComponent("AI_paper", isDirectory: true) }
    private var storage: URL { root.appendingPathComponent("storage", isDirectory: true) }

    private var promptFile: URL { root.appendingPathComponent("PaperDrop/.state/prompts.json") }
    private var reviewPromptMigrationFile: URL { root.appendingPathComponent("PaperDrop/.state/academic-review-prompt-v1") }

    func readPrompts() throws -> PaperPrompts {
        do {
            var prompts = try JSONDecoder().decode(PaperPrompts.self, from: Data(contentsOf: promptFile))
            // Install the review prompt once. Re-seeding on every read made intentional
            // deletions appear to fail because the item returned as soon as the editor reopened.
            if !fm.fileExists(atPath: reviewPromptMigrationFile.path) {
                if !prompts.analyses.contains(where: { $0.title == PaperAnalysis.review.rawValue }),
                   let review = PaperPrompts().analyses.first(where: { $0.title == PaperAnalysis.review.rawValue }) {
                    prompts.analyses.append(review)
                    try savePrompts(prompts)
                }
                try fm.createDirectory(at: reviewPromptMigrationFile.deletingLastPathComponent(),
                                       withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
                try Data("1".utf8).write(to: reviewPromptMigrationFile, options: .atomic)
            }
            return prompts
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return PaperPrompts()
        }
    }

    func savePrompts(_ prompts: PaperPrompts) throws {
        let directory = promptFile.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(prompts).write(to: promptFile, options: .atomic)
    }

    func translationPrompt(downloadName: String) throws -> String {
        try readPrompts().translation + "\n\n请交付可下载的 PDF，文件名必须是 `\(downloadName)`。"
    }

    func papers() throws -> [LibraryPaper] {
        guard isRealDirectory(directory) else { throw PaperDropError("无法访问 AI_paper 目录。") }
        return try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                          options: [.skipsHiddenFiles]).compactMap { entry in
            if let pdf = Self.folderPDF(entry), validPDF(pdf) {
                return LibraryPaper(pdf: pdf, folder: entry)
            }
            guard entry.pathExtension.lowercased() == "pdf", validPDF(entry) else { return nil }
            return LibraryPaper(pdf: entry, folder: nil)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    static func folderPDF(_ folder: URL) -> URL? {
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return folder.appendingPathComponent("原文.pdf")
    }

    func organizeSelectedPDF(_ selection: URL) throws -> LibraryPaper {
        guard selection.isFileURL, selection.pathExtension.lowercased() == "pdf" else {
            throw PaperDropError("请选择 PDF 文件。")
        }
        let selected = selection.standardizedFileURL
        let target = selected.resolvingSymlinksInPath()
        let existing = try papers()
        if let entry = existing.first(where: { $0.pdf.path == selected.path })
            ?? existing.first(where: { $0.pdf.resolvingSymlinksInPath().path == target.path }) {
            return try organize(entry)
        }
        return try organize(LibraryPaper(pdf: target, folder: nil), keepSource: true)
    }

    func organize(_ paper: LibraryPaper, keepSource: Bool = false) throws -> LibraryPaper {
        guard isRealDirectory(directory), validPDF(paper.pdf) else {
            throw PaperDropError("原文 PDF 已移动或无法读取。")
        }
        if let folder = paper.folder {
            guard folder.deletingLastPathComponent().path == directory.path,
                  Self.folderPDF(folder)?.path == paper.pdf.path else {
                throw PaperDropError("论文文件夹位置无效。")
            }
            return paper
        }
        guard keepSource || paper.pdf.deletingLastPathComponent().path == directory.path else {
            throw PaperDropError("请在 AI_paper 中选择论文。")
        }

        let target = storageTarget(paper.pdf) ?? (keepSource && isStoredPDF(paper.pdf) ? paper.pdf : nil)
        var name = paper.title.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.utf8.count > 210 { name.removeLast() }
        if name.isEmpty || name.hasPrefix(".") { name = "论文 " + digestText(paper.title).prefix(8) }

        for index in 1...1000 {
            let suffix = index == 1 ? "" : " [\(index)]"
            let folder = directory.appendingPathComponent(name + suffix, isDirectory: true)
            let pdf = folder.appendingPathComponent("原文.pdf")
            let created = mkdir(folder.path, 0o755) == 0
            if !created {
                guard errno == EEXIST else { throw PaperDropError("无法创建论文文件夹。") }
                guard isRealDirectory(folder) else { continue }
                if let target {
                    guard storageTarget(pdf)?.path == target.path else { continue }
                } else {
                    guard keepSource, validPDF(pdf),
                          fm.contentsEqual(atPath: paper.pdf.path, andPath: pdf.resolvingSymlinksInPath().path) else { continue }
                    return LibraryPaper(pdf: pdf, folder: folder)
                }
            }
            do {
                if let target {
                    if created {
                        let key = target.deletingLastPathComponent().lastPathComponent
                        let relative = "../../storage/\(key)/\(target.lastPathComponent)"
                        try fm.createSymbolicLink(atPath: pdf.path, withDestinationPath: relative)
                    }
                    guard storageTarget(pdf)?.path == target.path else {
                        throw PaperDropError("无法验证 Zotero 原文软链接。")
                    }
                    if !keepSource {
                        guard storageTarget(paper.pdf)?.path == target.path, unlink(paper.pdf.path) == 0 else {
                            throw PaperDropError("原文软链接已变化，请刷新论文列表后重试。")
                        }
                    }
                } else {
                    guard isRegular(paper.pdf) else { throw PaperDropError("原文 PDF 已变化，请刷新论文列表。") }
                    if keepSource {
                        try fm.copyItem(at: paper.pdf, to: pdf)
                    } else {
                        try fm.moveItem(at: paper.pdf, to: pdf)
                    }
                }
                return LibraryPaper(pdf: pdf, folder: folder)
            } catch {
                // A completed nested link is kept so a retry can finish removing the loose link.
                if created { _ = rmdir(folder.path) }
                throw error
            }
        }
        throw PaperDropError("AI_paper 中同名论文文件夹过多。")
    }

    func uploadPDF(for paper: LibraryPaper) throws -> URL {
        guard let folder = paper.folder, isRealDirectory(directory),
              folder.deletingLastPathComponent().path == directory.path,
              Self.folderPDF(folder)?.path == paper.pdf.path else {
            throw PaperDropError("论文文件夹已移动，请刷新后重试。")
        }
        if let target = storageTarget(paper.pdf) { return target }
        guard isRegular(paper.pdf) else { throw PaperDropError("原文 PDF 已移动或无法读取。") }
        return paper.pdf
    }

    func readNote(for paper: LibraryPaper) throws -> String {
        guard let file = try noteFile(for: paper) else { return "" }
        return try String(contentsOf: file, encoding: .utf8)
    }

    func saveNote(_ note: String, for paper: LibraryPaper) throws {
        let existing = try noteFile(for: paper)
        guard let folder = paper.folder else { throw PaperDropError("请先整理此论文。") }
        let file = existing ?? folder.appendingPathComponent("笔记.md")
        try Data(note.utf8).write(to: file, options: .atomic)
    }

    private func noteFile(for paper: LibraryPaper) throws -> URL? {
        _ = try uploadPDF(for: paper)
        guard let folder = paper.folder else { throw PaperDropError("请先整理此论文。") }
        let file = folder.appendingPathComponent("笔记.md")
        var info = stat()
        if lstat(file.path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw PaperDropError("无法访问论文笔记。")
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw PaperDropError("笔记路径不是普通文件。")
        }
        return file
    }

    static func embeddedTitle(at file: URL) -> String? {
        let document = PDFDocument(url: file)
        let raw = document?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        let title = raw?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title?.isEmpty == false ? title : nil
    }

    func readTranslation(_ file: URL) throws -> String {
        guard isRegular(file), let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 16 * 1024 * 1024 else { throw PaperDropError("译文必须是 16 MB 以内的文本文件。") }
        let content = try String(contentsOf: file, encoding: .utf8)
        let start = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !start.isEmpty, !start.lowercased().hasPrefix("<!doctype html"),
              !start.lowercased().hasPrefix("<html") else {
            throw PaperDropError("请选择 ChatGPT 生成的 Markdown 或 UTF-8 文本译文。")
        }
        return content
    }

    func readPDFTranslation(_ file: URL) throws -> PDFDocument {
        guard isRegular(file) else { throw PaperDropError("译文 PDF 无法读取。") }
        return try decodeTranslationPDF(Data(contentsOf: file, options: .mappedIfSafe))
    }

    func saveTranslation(_ source: URL, for paper: LibraryPaper, replace: Bool) throws {
        _ = try uploadPDF(for: paper)
        guard let destination = paper.translationPDF else { throw PaperDropError("论文文件夹位置无效。") }
        guard isRegular(source) else { throw PaperDropError("译文 PDF 无法读取。") }
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        _ = try decodeTranslationPDF(data)
        var info = stat()
        if lstat(destination.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else { throw PaperDropError("译文路径已被占用。") }
            guard replace else { throw PaperDropError("已有 PDF 译文，请确认是否替换。") }
        }
        if replace {
            try data.write(to: destination, options: .atomic)
        } else {
            let temporary = destination.deletingLastPathComponent()
                .appendingPathComponent(".paperdrop-save-\(UUID().uuidString).pdf")
            defer { try? fm.removeItem(at: temporary) }
            try data.write(to: temporary, options: .atomic)
            try fm.moveItem(at: temporary, to: destination)
        }
    }

    func archiveDownloadedTranslation(_ source: URL, for paper: LibraryPaper, replace: Bool,
                                      trash: (URL) throws -> Void) throws {
        guard let destination = paper.translationPDF else { throw PaperDropError("论文文件夹位置无效。") }
        guard source.resolvingSymlinksInPath().path != destination.resolvingSymlinksInPath().path else { return }
        _ = try uploadPDF(for: paper)
        guard isRegular(source) else { throw PaperDropError("译文 PDF 无法读取。") }

        let identical = isRegular(destination) && fm.contentsEqual(atPath: source.path, andPath: destination.path)
        if identical {
            _ = try readPDFTranslation(destination)
        } else {
            if !replace && fm.fileExists(atPath: destination.path) {
                throw PaperDropError("已有不同的 PDF 译文。可用「导入译文」选择是否替换。")
            }
            try saveTranslation(source, for: paper, replace: replace)
        }
        guard isRegular(source), isRegular(destination),
              fm.contentsEqual(atPath: source.path, andPath: destination.path) else {
            throw PaperDropError("译文已归档，但下载文件发生变化，无法清理。")
        }
        do {
            try trash(source)
        } catch {
            throw PaperDropError("译文已归档，但下载副本无法移到废纸篓。\(error.localizedDescription)")
        }
    }

    private func decodeTranslationPDF(_ data: Data) throws -> PDFDocument {
        guard let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 else {
            throw PaperDropError("译文不是可打开的 PDF，请下载 ChatGPT 生成的 PDF 文件。")
        }
        return document
    }

    private func validPDF(_ url: URL) -> Bool {
        isRegular(url) || storageTarget(url) != nil
    }

    private func storageTarget(_ link: URL) -> URL? {
        guard (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil else { return nil }
        let target = link.resolvingSymlinksInPath()
        return isStoredPDF(target) ? target : nil
    }

    private func isStoredPDF(_ url: URL) -> Bool {
        url.deletingLastPathComponent().deletingLastPathComponent().path == storage.path && isRegular(url)
    }

    private func isRegular(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    private func isRealDirectory(_ url: URL) -> Bool { Self.folderPDF(url) != nil }
}


enum PaperAnalysis: String, CaseIterable, Identifiable {
    case results = "实验结果解析"
    case architecture = "主方法与架构拆解"
    case derivation = "公式推导"
    case pseudocode = "伪代码实现"
    case claims = "观点与结论提取"
    case field = "该领域解析"
    case review = "学术论文评审"

    var id: Self { self }

    var prompt: String {
        let instructions: String
        switch self {
        case .architecture:
            instructions = """
            聚焦论文的主方法，先指出它相对于最接近的基线新增或替换了哪一步，然后从输入到输出重建数据流，逐模块列出输入输出、维度、训练目标、梯度路径和模块依赖。分别追踪一次训练迭代和一次推理，指出两者的差异、瓶颈和复杂度。对关键机制给出最小例子，并说明哪些细节来自算法或图示，哪些是你为补齐流程作出的假设。
            """
        case .results:
            instructions = """
            逐项梳理研究问题、数据集与划分、对照基线、评价指标及其方向。用表格列出关键结果、样本量、方差或置信区间，以及相对和绝对提升的计算过程。核对比较条件是否一致，分别解释消融、失败案例和泛化结果。对同口径结果明确写出差值的分母与单位，区分百分点和百分比。分别判断效应大小、统计可靠性与实际意义，不从单次运行或缺少误差信息的结果推断显著性。
            """
        case .field:
            instructions = """
            先界定本文所在的细分领域：研究对象、典型任务、常用假设及与相邻领域的边界。以问题和技术路线绘制领域脉络，比较代表工作使用的监督信号、训练与推理成本、数据集、评价指标和适用场景。说明哪些问题已有较成熟的解法，哪些仍是瓶颈。定位本文继承了什么、具体推进了什么，以及仍需何种证据才能支持其领域影响。代表工作附可核实出处；如果只能依据所附论文，明确覆盖范围，避免把作者的叙述当成全领域共识。
            """
        case .claims:
            instructions = """
            用「主张—证据—成立条件—限制」结构列出核心观点，区分理论证明、经验结果、作者推测及你的推断。逐条定位关键图表、公式或章节，指出证据是否足以支持结论、可能的反例，以及论文未回答的问题。给每项主张单独列出证据强度、直接证据与间接证据、可证伪条件。检查摘要的措辞是否超出实验或定理的适用范围。
            """
        case .derivation:
            instructions = """
            先列符号、维度、假设和目标式。按公式编号从前提逐步推导，补足被省略的代数变形、概率分解或求导步骤，逐步说明使用的恒等式和成立条件。检验量纲、边界和特殊情形，并区分论文原有证明与补充推导。涉及梯度时写清求导变量和常量，遇到近似、上下界或等号条件时分别标注。缺少前提时标出断点和可验证的候选解释。
            """
        case .pseudocode:
            instructions = """
            用与编程语言和框架无关的伪代码重构核心算法。先列输入、输出、数据结构、变量维度和初始化；适用时分别写训练、推理或优化过程。用编号步骤明确循环、条件分支、状态更新、停止条件和异常输入处理。逐个将子过程对应到原文的公式、算法框或章节；论文省略的细节用占位调用并标注假设。最后用一个最小例子手工走一遍，检查输入如何变成输出，并说明时间与空间复杂度所依据的条件。
            """
        case .review:
            instructions = """
            请按严谨、建设性的同行评审标准评估论文。先完整阅读所附论文，再形成评价。对综述、理论、实证、系统和观点类论文按其类型调整重点；不要把论文没有承担的目标当作缺陷，也不要只做摘要。

            按以下 Markdown 结构输出：

            # 学术论文评审：〈论文标题〉
            ## 论文信息
            作者、发表 venue 或预印本状态、年份、领域、论文类型。无法确认的字段写“原文未提供/无法确认”。
            ## 执行摘要
            用 2–3 段概述问题、方法、主要发现及总体判断，明确论文做得好的部分和主要不足。
            ## 主要贡献
            按条列出作者声称的贡献，并判断每项是新方法、新数据/资源、新理论结果还是经验发现；区分作者主张与评审判断。
            ## 优点
            至少 3 项（若论文规模不适合则说明），每项给出具体依据、所在 PDF 页码/章节/图表/公式，以及其价值。
            ## 主要问题与局限
            按严重程度排序。逐项说明问题、论文中的证据位置、它如何影响结论或适用范围，以及可行的补救方式。关注方法正确性、实验设计与基线公平性、统计可靠性、可复现性、泛化性、计算/资源成本和伦理问题；只讨论有依据的方面。区分致命问题与可修正问题。
            ## 方法与证据评估
            用表格按“维度 | 评分（1–5） | 依据 | 证据位置”评估技术可靠性、创新性、实验设计、统计严谨性、可复现性、可扩展性。缺乏信息时标为“无法评估”，不要用虚假精确分数。
            ## 关键主张—证据核查
            列出关键主张、支持证据、成立条件和证据强度（强/中/弱）；核对摘要与结论是否超出结果支持范围。
            ## 与相关工作的关系
            先根据论文引用分析其定位。若当前聊天工具支持联网检索，再检索少量最相关的近期论文/综述以核对新颖性和遗漏工作；给出可核验的题名、作者、年份与链接/DOI，并区分检索结果与论文原文。若无法联网或无法核实，明确说明，不得虚构引用或声称完成了文献检索。
            ## 给作者的问题
            提出 3 个具体、可回答且能澄清真实疑点的问题。
            ## 次要问题
            列出表述、图表、符号或引用方面可修正的问题。
            ## 总体建议
            给出“接收/弱接收/边缘/弱拒/拒稿”之一、信心（高/中/低）和贡献等级（里程碑/显著/中等/有限/未达门槛），并用证据解释；这只是分析性参考，不代表真实 venue 决策。
            ## 可执行改进建议
            按优先级给出具体建议。

            评审原则：保持专业、客观和建设性；评价工作本身而非作者身份；每个关键判断尽量标注 PDF 页码、章节、公式、图或表；明确区分原文事实、外部资料和你的推断；没有证据就说明不确定，不编造数值、引文或缺陷。对于无法细查的证明、附录或实验，明确披露审阅限制。不要把未发表论文内容泄露或用于无关目的。
            """
        }
        return """
        请对所附论文做「\(rawValue)」，以简体中文在聊天中回答。关键事实标出 PDF 页码或章节、图表、公式编号。把论文所述和你的判断分开，资料缺失时明确指出，禁止补造数值、引文或结果。

        \(instructions)
        """
    }
}
