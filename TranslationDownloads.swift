import Foundation
import SwiftUI

@MainActor
final class TranslationDownloads: ObservableObject {
    private struct Job: Codable {
        let filename: String
        let folder: String
    }

    @Published private(set) var revision = 0
    @Published private(set) var statuses: [String: String] = [:]
    @Published private(set) var storageError: String?

    private let library: PaperLibrary
    private let directory: URL?
    private let record: URL
    private let trash: (URL) throws -> Void
    private let fm = FileManager.default
    private var jobs: [Job] = []
    private var bridges: [String: ChromePaperBridge] = [:]
    private var retryAfter: [URL: Date] = [:]
    private var watcher: Task<Void, Never>?

    init(library: PaperLibrary,
         directory: URL? = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first,
         trash: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        self.library = library
        self.directory = directory
        self.trash = trash
        record = library.root.appendingPathComponent("PaperDrop/.state/translation-downloads.json")
        do {
            if fm.fileExists(atPath: record.path) {
                jobs = try JSONDecoder().decode([Job].self, from: Data(contentsOf: record))
            }
        } catch {
            storageError = "无法读取待归档译文记录。\(error.localizedDescription)"
        }
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                self?.checkDownloads()
                do { try await Task.sleep(nanoseconds: 750_000_000) }
                catch { return }
            }
        }
    }

    deinit {
        watcher?.cancel()
        for bridge in bridges.values { bridge.close() }
    }

    func status(for paper: LibraryPaper) -> String? {
        guard let name = paper.folder?.lastPathComponent else { return nil }
        return statuses[name] ?? (jobs.contains { $0.folder == name } ? "等待 Chrome 下载译文" : nil)
    }

    func start(for paper: LibraryPaper, provider: PaperProvider) async throws -> URL {
        if let storageError { throw PaperDropError(storageError) }
        guard let folder = paper.folder else { throw PaperDropError("论文文件夹位置无效。") }
        let bridge = try ChromePaperBridge(paper: paper, library: library)
        do {
            let url = try await bridge.start(provider: provider)
            try Task.checkCancellation()
            let job = Job(filename: bridge.downloadName, folder: folder.lastPathComponent)
            try store(jobs + [job])
            bridges[job.filename] = bridge
            updateStatus("等待 Chrome 下载译文", for: job.folder)
            return url
        } catch {
            bridge.close()
            throw error
        }
    }

    func startAnalysis(_ analysis: PaperPrompt, for paper: LibraryPaper, provider: PaperProvider) async throws -> URL {
        let bridge = try ChromePaperBridge(paper: paper, library: library, analysis: analysis)
        do {
            let url = try await bridge.start(provider: provider)
            try Task.checkCancellation()
            Task {
                try? await Task.sleep(nanoseconds: 600_000_000_000)
                bridge.close()
            }
            return url
        } catch {
            bridge.close()
            throw error
        }
    }

    func importTranslation(_ source: URL, for paper: LibraryPaper, replace: Bool) throws {
        let parent = source.deletingLastPathComponent().resolvingSymlinksInPath().path
        if let downloads = directory?.resolvingSymlinksInPath().path,
           parent == downloads || parent.hasPrefix(downloads + "/") {
            if let job = jobs.first(where: { matches(source, job: $0) }),
               job.folder != paper.folder?.lastPathComponent {
                throw PaperDropError("这份下载对应「\(job.folder)」，请切换到该论文后再导入。")
            }
            try library.archiveDownloadedTranslation(source, for: paper, replace: replace, trash: trash)
            let remaining = jobs.filter {
                !($0.folder == paper.folder?.lastPathComponent && matches(source, job: $0))
            }
            if remaining.count != jobs.count { try store(remaining) }
        } else if let destination = paper.translationPDF,
                  fm.contentsEqual(atPath: destination.path, andPath: source.path) {
            _ = try library.readPDFTranslation(destination)
        } else {
            try library.saveTranslation(source, for: paper, replace: replace)
        }
        if let folder = paper.folder { updateStatus("译文已保存", for: folder.lastPathComponent) }
        revision += 1
    }

    func checkDownloads() {
        guard !jobs.isEmpty, let directory else { return }
        let files: [URL]
        do {
            files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                               options: [.skipsHiddenFiles])
        } catch {
            for job in jobs { updateStatus("无法读取「下载」目录。可手动导入译文。", for: job.folder) }
            return
        }

        var remaining = jobs
        var archived = false
        for job in jobs {
            let candidates = files.filter { matches($0, job: job) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            guard !candidates.isEmpty else { continue }
            guard !job.folder.isEmpty, job.folder != ".", job.folder != "..", !job.folder.contains("/") else { continue }
            let folder = library.directory.appendingPathComponent(job.folder, isDirectory: true)
            let paper = LibraryPaper(pdf: folder.appendingPathComponent("原文.pdf"), folder: folder)
            var finished = true
            for source in candidates {
                if let next = retryAfter[source], next > Date() {
                    finished = false
                    continue
                }
                do {
                    try library.archiveDownloadedTranslation(source, for: paper, replace: false, trash: trash)
                    retryAfter.removeValue(forKey: source)
                    archived = true
                } catch {
                    finished = false
                    retryAfter[source] = Date().addingTimeInterval(15)
                    updateStatus(error.localizedDescription, for: job.folder)
                }
            }
            if finished {
                remaining.removeAll { $0.filename == job.filename }
                updateStatus("译文已归档，下载副本已移到废纸篓", for: job.folder)
            }
        }
        if remaining.count != jobs.count {
            do { try store(remaining) }
            catch { storageError = error.localizedDescription }
        }
        if archived { revision += 1 }
    }

    private func store(_ updated: [Job]) throws {
        let data = try JSONEncoder().encode(updated)
        try data.write(to: record, options: .atomic)
        let pending = Set(updated.map(\.filename))
        for name in Array(bridges.keys) where !pending.contains(name) {
            bridges.removeValue(forKey: name)?.close()
        }
        jobs = updated
    }

    private func updateStatus(_ status: String, for folder: String) {
        if statuses[folder] != status { statuses[folder] = status }
    }

    private func matches(_ file: URL, job: Job) -> Bool {
        if file.lastPathComponent == job.filename { return true }
        let expected = job.filename as NSString
        guard file.pathExtension == expected.pathExtension else { return false }
        let prefix = expected.deletingPathExtension + " ("
        let stem = file.deletingPathExtension().lastPathComponent
        return stem.hasPrefix(prefix) && stem.hasSuffix(")")
            && Int(stem.dropFirst(prefix.count).dropLast()).map { $0 > 0 } == true
    }
}
