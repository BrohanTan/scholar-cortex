import CryptoKit
import Darwin
import Foundation

func digestText(_ text: String) -> String {
    hex(SHA256.hash(data: Data(text.utf8)))
}

private func hex(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

private struct FileStamp: Equatable {
    let device: Int32
    let inode: UInt64
    let size: Int64
    let seconds: Int
    let nanos: Int
    let changeSeconds: Int
    let changeNanos: Int

    init(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw PaperDropError("无法读取普通文件：\(url.lastPathComponent)")
        }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanos = info.st_mtimespec.tv_nsec
        changeSeconds = info.st_ctimespec.tv_sec
        changeNanos = info.st_ctimespec.tv_nsec
    }

    var mtime: Int64 {
        let milliseconds = Int64(seconds) * 1_000 + Int64(nanos) / 1_000_000
        return milliseconds >= 10_000_000_000 ? milliseconds : 0
    }
}

private struct Fingerprint {
    let stamp: FileStamp
    let md5: String
    let sha256: String

    init(_ url: URL) throws {
        stamp = try FileStamp(url)
        guard stamp.size < 4 * 1024 * 1024 * 1024 else {
            throw PaperDropError("PDF 必须小于 4 GB。")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let first = try file.read(upToCount: 1024) ?? Data()
        guard first.range(of: Data("%PDF-".utf8)) != nil else {
            throw PaperDropError("文件没有有效的 PDF 文件头。")
        }
        var md5Hasher = Insecure.MD5()
        var shaHasher = SHA256()
        md5Hasher.update(data: first)
        shaHasher.update(data: first)
        while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            md5Hasher.update(data: chunk)
            shaHasher.update(data: chunk)
        }
        guard try FileStamp(url) == stamp else {
            throw PaperDropError("文件在读取期间发生变化，请重新拖入。")
        }
        md5 = hex(md5Hasher.finalize())
        sha256 = hex(shaHasher.finalize())
    }
}

struct ZoteroPreviewCatalog {
    let server: String
    let collections: [ZoteroCollection]
    var papers: [URL: ZoteroPaperMetadata]
}

enum PaperImportOutcome {
    case imported(URL)
    case alreadyStored(URL)
}

actor PaperImporter {
    private static let keyAlphabet = "23456789ABCDEFGHIJKLMNPQRSTUVWXYZ"
    private struct StoredPDF {
        let key: String
        let file: URL
        let fingerprint: Fingerprint
        var pending: URL? = nil
    }

    private let root: URL
    private let storage: URL
    private let links: URL
    private let project: URL
    private let state: URL
    private let zotero: ZoteroClient
    private let verifyLibrary: (URL) throws -> Void
    private let trash: (URL) throws -> Void
    private let fm = FileManager.default

    init(root: URL, base: URL = URL(string: "http://127.0.0.1:23119")!,
         verifyLibrary: @escaping (URL) throws -> Void = verifyZoteroLibrary,
         trash: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        self.root = root.resolvingSymlinksInPath()
        storage = self.root.appendingPathComponent("storage", isDirectory: true)
        links = self.root.appendingPathComponent("AI_paper", isDirectory: true)
        project = self.root.appendingPathComponent("PaperDrop", isDirectory: true)
        state = project.appendingPathComponent(".state", isDirectory: true)
        zotero = ZoteroClient(state: state, base: base)
        self.verifyLibrary = verifyLibrary
        self.trash = trash
    }

    func organizeForTranslation(_ pdf: URL) throws -> LibraryPaper {
        let lock = try acquireImportLock()
        defer { close(lock) }
        return try PaperLibrary(root: root).organizeSelectedPDF(pdf)
    }

    func organizeForTranslation(_ paper: LibraryPaper) throws -> LibraryPaper {
        let lock = try acquireImportLock()
        defer { close(lock) }
        return try PaperLibrary(root: root).organize(paper)
    }

    func previewCatalog(for papers: [LibraryPaper]) async throws -> ZoteroPreviewCatalog {
        try verifyLibrary(root)
        let (server, collections, records) = try await zotero.paperRecords()
        let byKey = Dictionary(records.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let byDigest = Dictionary(grouping: records.compactMap { record in record.md5.map { ($0, record) } },
                                  by: { $0.0 })
        var result: [URL: ZoteroPaperMetadata] = [:]
        for paper in papers {
            try Task.checkCancellation()
            let target = paper.pdf.resolvingSymlinksInPath()
            let folder = target.deletingLastPathComponent()
            let record: ZoteroPaperRecord?
            if folder.deletingLastPathComponent().path == storage.path {
                record = byKey[folder.lastPathComponent]
            } else if let fingerprint = try? Fingerprint(target), let candidates = byDigest[fingerprint.md5] {
                // Older originals may be copies. Compare with the stored file before using its metadata.
                let matches = candidates.map { $0.1 }.filter { record in
                    guard record.key.count == 8, record.key.allSatisfy({ Self.keyAlphabet.contains($0) }),
                          !record.filename.contains("/"), record.filename != ".", record.filename != ".." else { return false }
                    let stored = storage.appendingPathComponent(record.key).appendingPathComponent(record.filename)
                    return fm.contentsEqual(atPath: target.path, andPath: stored.path)
                }
                record = matches.count == 1 ? matches.first : nil
            } else {
                record = nil
            }
            if var metadata = record?.metadata {
                metadata.title = metadata.title ?? PaperLibrary.embeddedTitle(at: target)
                result[paper.id] = metadata
            }
        }
        return ZoteroPreviewCatalog(server: server, collections: collections, papers: result)
    }

    func movePreviewPaper(_ paper: LibraryPaper, metadata: ZoteroPaperMetadata, from source: String?,
                          to destination: String, server: String) async throws -> [ZoteroCollection] {
        let lock = try acquireImportLock()
        defer { close(lock) }
        let (currentServer, collections) = try await self.collections()
        guard server == currentServer, collections.contains(where: { $0.key == destination }) else {
            throw PaperDropError("Zotero 文库或目标分类已变化，请刷新后重试。")
        }
        let stored = try await zotero.storedFile(key: metadata.attachmentKey)
        try requireStoragePath(stored, key: metadata.attachmentKey)
        let target = paper.pdf.resolvingSymlinksInPath()
        guard target.path == stored.path || fm.contentsEqual(atPath: target.path, andPath: stored.path) else {
            throw PaperDropError("当前 PDF 与 Zotero 附件的对应关系已变化，请刷新后重试。")
        }
        let updated = Set(try await zotero.movePaper(metadata, from: source, to: destination, server: server))
        return collections.filter { updated.contains($0.key) }
    }

    func collections() async throws -> (String, [ZoteroCollection]) {
        try verifyLibrary(root)
        return try await zotero.collections()
    }

    func createCollection(name: String, parentKey: String?, server: String) async throws -> ZoteroCollection {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw PaperDropError("请输入分类名称。") }
        let lock = try acquireImportLock()
        defer { close(lock) }
        let (currentServer, collections) = try await self.collections()
        let parent = collections.first { $0.key == parentKey }
        guard server == currentServer, parentKey == nil || parent != nil else {
            throw PaperDropError("Zotero 文库或上级分类已变化，请刷新后重试。")
        }
        let matches = collections.filter { $0.parentKey == parentKey && $0.name == name }
        if let existing = matches.first {
            guard matches.count == 1 else { throw PaperDropError("已有多个同名分类，请从列表中选择。") }
            return existing
        }
        return try await zotero.createCollection(name: name, parent: parent, server: server)
    }

    func completeExisting(_ urls: [URL], server: String) async throws -> [(URL, Result<URL?, Error>)] {
        let lock = try acquireImportLock()
        defer { close(lock) }
        let attachments = try await zotero.storedAttachments(server: server)
        var results: [(URL, Result<URL?, Error>)] = []
        for url in urls {
            do {
                let original = try sourceFile(url)
                let fingerprint = try Fingerprint(original)
                let completed = try await finishExisting(original, fingerprint: fingerprint, attachments: attachments)
                results.append((url, .success(completed)))
            } catch {
                results.append((url, .failure(error)))
            }
        }
        return results
    }

    func importPaper(_ url: URL, collection: ZoteroCollection, server: String) async throws -> PaperImportOutcome {
        let original = try sourceFile(url)
        let source = original.resolvingSymlinksInPath()
        let lock = try acquireImportLock()
        defer { close(lock) }
        let fingerprint = try Fingerprint(source)
        try await validateDestination(collection, server: server)
        let attachments = try await zotero.storedAttachments(server: server)
        if let match = try await findStoredPDF(source, fingerprint: fingerprint, attachments: attachments) {
            let link = try finish(original, fingerprint: fingerprint, stored: match.file,
                                  saved: match.fingerprint, key: match.key)
            return .alreadyStored(link)
        }

        let stored = try await storeNewPDF(source, fingerprint: fingerprint,
                                          title: original.deletingPathExtension().lastPathComponent,
                                          collection: collection, server: server)
        let link = try finish(original, fingerprint: fingerprint, stored: stored.file,
                              saved: stored.fingerprint, key: stored.key)
        if let record = stored.pending { try? fm.removeItem(at: record) }
        return .imported(link)
    }

    func importPreviewPaper(_ paper: LibraryPaper, collection: ZoteroCollection, server: String) async throws -> LibraryPaper {
        let lock = try acquireImportLock()
        defer { close(lock) }
        try await validateDestination(collection, server: server)
        let library = PaperLibrary(root: root)
        let organized = try library.organize(paper)
        let source = try library.uploadPDF(for: organized)
        let fingerprint = try Fingerprint(source)
        let attachments = try await zotero.storedAttachments(server: server)
        let stored: StoredPDF
        if let match = try await findStoredPDF(source, fingerprint: fingerprint,
                                               attachments: attachments, requireUnique: true) {
            try await zotero.fileAttachment(match.key, in: collection.key, server: server)
            stored = match
        } else {
            stored = try await storeNewPDF(source, fingerprint: fingerprint, title: organized.title,
                                           collection: collection, server: server)
        }
        guard try library.uploadPDF(for: organized).path == source.path,
              try FileStamp(source) == fingerprint.stamp, try FileStamp(stored.file) == stored.fingerprint.stamp else {
            throw PaperDropError("原件或 Zotero 附件在导入期间发生变化。")
        }
        if source.path != stored.file.path {
            let pending = organized.pdf.deletingLastPathComponent().appendingPathComponent(".paperdrop-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: pending) }
            let target = "../../storage/\(stored.key)/\(stored.file.lastPathComponent)"
            try fm.createSymbolicLink(atPath: pending.path, withDestinationPath: target)
            guard pending.resolvingSymlinksInPath().path == stored.file.path,
                  try library.uploadPDF(for: organized).path == source.path,
                  try FileStamp(source) == fingerprint.stamp, try FileStamp(stored.file) == stored.fingerprint.stamp,
                  rename(pending.path, organized.pdf.path) == 0 else {
                throw PaperDropError("无法在原文件夹中关联 Zotero 附件，请重试。")
            }
        }
        if let record = stored.pending { try? fm.removeItem(at: record) }
        return organized
    }

    private func validateDestination(_ collection: ZoteroCollection, server: String) async throws {
        let (currentServer, collections) = try await self.collections()
        guard currentServer == server, collections.contains(where: { $0.key == collection.key }) else {
            throw PaperDropError("Zotero 文库或分类已变化，请重新选择。")
        }
    }

    private func storeNewPDF(_ source: URL, fingerprint: Fingerprint, title: String,
                             collection: ZoteroCollection, server: String) async throws -> StoredPDF {
        let filename = usableFilename(title + ".pdf")
        let identity = [server, collection.key, source.path, fingerprint.sha256].joined(separator: "\u{0}")
        let record = state.appendingPathComponent("pending-\(digestText(identity))")
        let key: String
        if fm.fileExists(atPath: record.path) {
            key = try String(contentsOf: record, encoding: .utf8)
            guard key.count == 8, key.allSatisfy({ Self.keyAlphabet.contains($0) }) else {
                throw PaperDropError("本地续传记录无效。")
            }
        } else {
            key = String((0..<8).map { _ in Self.keyAlphabet.randomElement()! })
            try Data(key.utf8).write(to: record, options: .atomic)
        }

        try await zotero.ensureItem(key: key, collection: collection.key, title: title, filename: filename)
        var stored = try await zotero.storedFile(key: key)
        try requireStoragePath(stored, key: key)
        if !fm.fileExists(atPath: stored.path) {
            guard try FileStamp(source) == fingerprint.stamp else {
                throw PaperDropError("原件已变化，请重新拖入。")
            }
            try await zotero.upload(key: key, file: source, filename: filename, md5: fingerprint.md5,
                                    size: fingerprint.stamp.size, mtime: fingerprint.stamp.mtime)
            stored = try await zotero.storedFile(key: key)
            try requireStoragePath(stored, key: key)
        }

        let saved = try Fingerprint(stored)
        guard saved.sha256 == fingerprint.sha256 else {
            throw PaperDropError("Zotero 附件和原件内容不同。")
        }
        return StoredPDF(key: key, file: stored, fingerprint: saved, pending: record)
    }

    private func sourceFile(_ url: URL) throws -> URL {
        guard url.isFileURL, url.pathExtension.lowercased() == "pdf" else {
            throw PaperDropError("请选择 Finder 中的本地 PDF 文件。")
        }
        let original = url.standardizedFileURL
        let source = original.resolvingSymlinksInPath()
        _ = try FileStamp(original)
        guard ![storage, links, project].contains(where: { contains($0, source) }) else {
            throw PaperDropError("此文件已位于 Zotero 管理目录，无法作为原件导入。")
        }

        return original
    }

    private func acquireImportLock() throws -> Int32 {
        try requireDirectory(storage)
        try requireDirectory(project)
        if !fm.fileExists(atPath: links.path) {
            try fm.createDirectory(at: links, withIntermediateDirectories: false)
        }
        try requireDirectory(links)
        if mkdir(state.path, 0o700) != 0, errno != EEXIST {
            throw PaperDropError("无法创建本地导入记录目录。")
        }
        try requireDirectory(state)
        var stateInfo = stat()
        guard lstat(state.path, &stateInfo) == 0, stateInfo.st_uid == getuid(), stateInfo.st_mode & 0o077 == 0 else {
            throw PaperDropError("本地导入记录目录必须仅当前用户可访问。")
        }

        let lock = open(state.appendingPathComponent("import.lock").path, O_WRONLY | O_CREAT | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw PaperDropError("无法锁定导入记录。") }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            close(lock)
            throw PaperDropError("已有一个论文导入任务在运行。")
        }
        return lock
    }

    private func finishExisting(_ original: URL, fingerprint: Fingerprint,
                                attachments: [ZoteroStoredAttachment]) async throws -> URL? {
        guard let match = try await findStoredPDF(original, fingerprint: fingerprint, attachments: attachments) else {
            return nil
        }
        return try finish(original, fingerprint: fingerprint, stored: match.file,
                          saved: match.fingerprint, key: match.key)
    }

    private func findStoredPDF(_ source: URL, fingerprint: Fingerprint, attachments: [ZoteroStoredAttachment],
                               requireUnique: Bool = false) async throws -> StoredPDF? {
        let existingLinks = try linkedStoragePaths()
        var match: StoredPDF?
        var ambiguous = false
        for attachment in attachments {
            guard attachment.key.count == 8, attachment.key.allSatisfy({ Self.keyAlphabet.contains($0) }),
                  attachment.filename != ".", attachment.filename != "..",
                  !attachment.filename.contains("/"), !attachment.filename.contains("\\") else { continue }
            let file = storage.appendingPathComponent(attachment.key, isDirectory: true)
                .appendingPathComponent(attachment.filename)
            guard let stamp = try? FileStamp(file), stamp.size == fingerprint.stamp.size else { continue }
            try requireStoragePath(file, key: attachment.key)
            let saved = try Fingerprint(file)
            guard saved.sha256 == fingerprint.sha256 else { continue }

            let candidate = StoredPDF(key: attachment.key, file: file, fingerprint: saved)
            if source.path == file.path {
                match = candidate
                ambiguous = false
                break
            }
            if requireUnique, let first = match, first.key != candidate.key { ambiguous = true }
            if match == nil { match = candidate }
            if !requireUnique, existingLinks[file.path] != nil {
                match = candidate
                break
            }
        }
        guard !ambiguous else {
            throw PaperDropError("Zotero 中有多个内容相同的附件，无法确定应归类哪一个。")
        }
        guard let match else { return nil }
        let stored = try await zotero.storedFile(key: match.key)
        try requireStoragePath(stored, key: match.key)
        guard stored.path == match.file.path else {
            throw PaperDropError("Zotero 附件的位置已变化，请重新拖入。")
        }
        return match
    }

    private func finish(_ original: URL, fingerprint: Fingerprint, stored: URL, saved: Fingerprint,
                        key: String) throws -> URL {
        guard try FileStamp(original) == fingerprint.stamp, try FileStamp(stored) == saved.stamp else {
            throw PaperDropError("原件或 Zotero 附件在导入期间发生变化。")
        }
        let filename = usableFilename(original.lastPathComponent)
        let pendingLink = try linkedStoragePaths()[stored.path]
            ?? makeLink(filename: filename, stored: stored, key: key)
        let link: URL
        if pendingLink.deletingLastPathComponent().path == links.path {
            link = try PaperLibrary(root: root).organize(LibraryPaper(pdf: pendingLink, folder: nil)).pdf
        } else {
            link = pendingLink
        }
        guard link.resolvingSymlinksInPath().path == stored.path,
              try FileStamp(original) == fingerprint.stamp, try FileStamp(stored) == saved.stamp else {
            throw PaperDropError("软链接或 PDF 在导入期间发生变化，请重新拖入。")
        }
        try trash(original)
        return link
    }

    private func linkedStoragePaths() throws -> [String: URL] {
        var result: [String: URL] = [:]
        for entry in try fm.contentsOfDirectory(at: links, includingPropertiesForKeys: nil) {
            let link = PaperLibrary.folderPDF(entry) ?? entry
            guard (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil else { continue }
            let target = link.resolvingSymlinksInPath()
            if contains(storage, target) {
                result[target.path] = link
            }
        }
        return result
    }

    private func usableFilename(_ name: String) -> String {
        let stem = (name as NSString).deletingPathExtension
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        let cleaned = stem.components(separatedBy: forbidden).joined(separator: "_")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var short = ""
        for character in cleaned {
            guard short.utf8.count + String(character).utf8.count <= 200 else { break }
            short.append(character)
        }
        return (short.isEmpty ? "论文" : short) + ".pdf"
    }

    private func requireStoragePath(_ file: URL, key: String) throws {
        let parent = file.deletingLastPathComponent().standardizedFileURL
        let expected = storage.appendingPathComponent(key, isDirectory: true)
        guard parent.path == expected.path, parent.resolvingSymlinksInPath().path == expected.path else {
            throw PaperDropError("Zotero 返回的文件不在预期的 storage/\(key) 目录。")
        }
    }

    private func requireDirectory(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw PaperDropError("需要可访问的真实目录：\(url.path)")
        }
    }

    private func contains(_ directory: URL, _ file: URL) -> Bool {
        let prefix = directory.path.precomposedStringWithCanonicalMapping.lowercased() + "/"
        return file.path.precomposedStringWithCanonicalMapping.lowercased().hasPrefix(prefix)
    }

    private func makeLink(filename: String, stored: URL, key: String) throws -> URL {
        let target = "../storage/\(key)/\(stored.lastPathComponent)"
        let stem = (filename as NSString).deletingPathExtension
        for index in 0..<1000 {
            let suffix = index == 0 ? "" : index == 1 ? " [\(key)]" : " [\(key)-\(index)]"
            let link = links.appendingPathComponent(stem + suffix + ".pdf")
            if symlink(target, link.path) == 0 { return link }
            let status = errno
            guard status == EEXIST else {
                throw PaperDropError("无法创建 AI_paper 软链接（错误 \(status)）。")
            }
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) == target {
                return link
            }
        }
        throw PaperDropError("AI_paper 中有太多同名文件。")
    }
}

func verifyZoteroLibrary(_ root: URL) throws {
    func pids(_ arguments: [String]) throws -> Set<String> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-t", "-nP"] + arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Set(String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init))
    }
    let listeners = try pids(["-a", "-iTCP:23119", "-sTCP:LISTEN"])
    guard !listeners.isEmpty else { throw PaperDropError("请先打开 Zotero，再试一次。") }
    let database = root.appendingPathComponent("zotero.sqlite")
    let library = try pids([database.path])
    guard !listeners.isDisjoint(with: library) else {
        throw PaperDropError("运行中的 Zotero 使用了其他数据目录。请检查 Zotero「设置 → 高级」中的数据目录。")
    }
}
