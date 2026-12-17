import Foundation

struct PaperDropError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct ZoteroCollection: Identifiable {
    var id: String { key }
    let key: String
    let name: String
    let parentKey: String?
    let path: String
}

struct ZoteroPaperMetadata {
    let attachmentKey: String
    let itemKey: String
    var title: String?
    let dateAdded: Date?
    var collections: [ZoteroCollection]
}

struct ZoteroPaperRecord {
    var key: String { metadata.attachmentKey }
    let filename: String
    let md5: String?
    let metadata: ZoteroPaperMetadata
}

struct ZoteroStoredAttachment {
    let key: String
    let filename: String
}

final class ZoteroClient: NSObject, URLSessionTaskDelegate {
    private struct Entry<T: Decodable>: Decodable { let data: T }
    private struct CollectionData: Decodable {
        let key: String
        let name: String
        let parentCollection: String?
        enum CodingKeys: String, CodingKey { case key, name, parentCollection }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            key = try values.decode(String.self, forKey: .key)
            name = try values.decode(String.self, forKey: .name)
            // Zotero represents a top-level collection with false.
            parentCollection = try? values.decode(String.self, forKey: .parentCollection)
        }
    }
    private struct Authorization: Codable { let key: String; let remember: Bool }
    private struct WriteResult<T: Decodable>: Decodable {
        struct Failure: Decodable { let message: String }
        let successful: [String: Entry<T>]
        let failed: [String: Failure]
    }
    private struct ItemData: Decodable {
        let key: String
        let itemType: String
        let version: Int?
        let dateAdded: String?
        let linkMode: String?
        let filename: String?
        let title: String?
        let parentItem: String?
        let md5: String?
        let contentType: String?
        let collections: [String]?
        let deleted: Int?
    }
    private struct Upload: Decodable {
        let exists: Int?
        let url: URL?
        let uploadKey: String?
    }

    private let base: URL
    private let state: URL
    private var serverID = ""
    private var apiKey: String?
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 300
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    init(state: URL, base: URL = URL(string: "http://127.0.0.1:23119")!) {
        self.state = state
        self.base = base
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func collections() async throws -> (String, [ZoteroCollection]) {
        let (data, response) = try await request("/api/users/0/collections?limit=100", pin: false)
        if response.statusCode == 403 {
            throw PaperDropError("请在 Zotero「设置 → 高级」开启允许此电脑上的其他应用与 Zotero 通信，然后重试。")
        }
        try check(response, data, expected: 200)
        guard let id = response.value(forHTTPHeaderField: "Zotero-Server-ID"), !id.isEmpty else {
            throw PaperDropError("需要 Zotero 10 或更高版本。")
        }
        if id != serverID {
            serverID = id
            apiKey = nil
        }
        let entries: [CollectionData] = try await readList("/api/users/0/collections", firstPage: (data, response))
        let byKey = Dictionary(entries.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let result = entries.map { entry -> ZoteroCollection in
            var names = [entry.name]
            var parent = entry.parentCollection
            var seen: Set<String> = [entry.key]
            while let key = parent, let ancestor = byKey[key], seen.insert(key).inserted {
                names.insert(ancestor.name, at: 0)
                parent = ancestor.parentCollection
            }
            return ZoteroCollection(key: entry.key, name: entry.name, parentKey: entry.parentCollection,
                                    path: names.joined(separator: " / "))
        }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return (id, result)
    }

    func createCollection(name: String, parent: ZoteroCollection?, server: String) async throws -> ZoteroCollection {
        var entry: [String: Any] = ["name": name, "parentCollection": false]
        if let parent { entry["parentCollection"] = parent.key }
        let body = try JSONSerialization.data(withJSONObject: [entry])
        let data = try await write("/api/users/0/collections", body: body,
                                   headers: ["Zotero-Server-ID": server], expected: 200)
        let result = try JSONDecoder().decode(WriteResult<CollectionData>.self, from: data)
        guard let created = result.successful["0"]?.data else {
            throw PaperDropError(result.failed["0"]?.message ?? "Zotero 未返回新建的分类。")
        }
        let path = parent.map { $0.path + " / " + created.name } ?? created.name
        return ZoteroCollection(key: created.key, name: created.name, parentKey: created.parentCollection, path: path)
    }

    func storedAttachments(server: String) async throws -> [ZoteroStoredAttachment] {
        guard server == serverID else { throw PaperDropError("Zotero 文库已变化，请重新拖入。") }
        return try await attachmentItems().compactMap { item in
            item.filename.map { ZoteroStoredAttachment(key: item.key, filename: $0) }
        }
    }

    func paperRecords() async throws -> (server: String, collections: [ZoteroCollection], records: [ZoteroPaperRecord]) {
        let (server, collections) = try await collections()
        let byKey = Dictionary(collections.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let attachments = try await attachmentItems()
        let parentKeys = Set(attachments.compactMap(\.parentItem)).sorted()
        var parents: [String: ItemData] = [:]
        for start in stride(from: 0, to: parentKeys.count, by: 50) {
            let batch = parentKeys[start..<min(start + 50, parentKeys.count)]
            let keys = Set(batch)
            let items: [ItemData] = try await readList("/api/users/0/items?itemKey=" + batch.joined(separator: ","))
            for item in items where keys.contains(item.key) && item.deleted != 1 {
                parents[item.key] = item
            }
        }
        let dateFormatter = ISO8601DateFormatter()
        let records: [ZoteroPaperRecord] = attachments.compactMap { attachment in
            guard let filename = attachment.filename else { return nil }
            let item = attachment.parentItem.flatMap { parents[$0] } ?? attachment
            let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let isFilename = item.itemType == "attachment" &&
                (title == filename || title == (filename as NSString).deletingPathExtension)
            let groups = (item.collections ?? []).compactMap { byKey[$0] }
            return ZoteroPaperRecord(filename: filename, md5: attachment.md5,
                                     metadata: ZoteroPaperMetadata(attachmentKey: attachment.key, itemKey: item.key,
                                         title: isFilename || title?.isEmpty == true ? nil : title,
                                         dateAdded: (item.dateAdded ?? attachment.dateAdded).flatMap(dateFormatter.date(from:)),
                                         collections: groups))
        }
        return (server, collections, records)
    }

    func movePaper(_ paper: ZoteroPaperMetadata, from source: String?, to destination: String,
                   server: String) async throws -> [String] {
        try await updateCollections(attachmentKey: paper.attachmentKey, expectedItemKey: paper.itemKey,
                                    from: source, to: destination, server: server)
    }

    func fileAttachment(_ key: String, in destination: String, server: String) async throws {
        _ = try await updateCollections(attachmentKey: key, expectedItemKey: nil,
                                        from: nil, to: destination, server: server)
    }

    private func updateCollections(attachmentKey: String, expectedItemKey: String?, from source: String?,
                                   to destination: String, server: String) async throws -> [String] {
        let headers = ["Zotero-Server-ID": server]
        let attachment = try await readItem(attachmentKey, headers: headers)
        let itemKey = attachment.parentItem ?? attachment.key
        guard attachment.itemType == "attachment", expectedItemKey == nil || itemKey == expectedItemKey else {
            throw PaperDropError("Zotero 附件的归属已变化，请刷新后重试。")
        }
        let item = attachment.parentItem == nil ? attachment : try await readItem(itemKey, headers: headers)
        let current = item.collections ?? []
        if expectedItemKey != nil, !(source.map(current.contains) ?? current.isEmpty) {
            throw PaperDropError("Zotero 分类已变化，请刷新后重试。")
        }
        guard let version = item.version else { throw PaperDropError("无法读取 Zotero 条目的版本。") }
        var updated = current.filter { $0 != source }
        if !updated.contains(destination) { updated.append(destination) }
        guard updated != current else { return current }
        guard server == serverID else { throw PaperDropError("Zotero 文库已变化，请刷新后重试。") }
        let body = try JSONSerialization.data(withJSONObject: ["version": version, "collections": updated])
        _ = try await write(itemPath(item.key), method: "PATCH", body: body, headers: headers, expected: 204)
        let confirmed = try await readItem(item.key, headers: headers).collections ?? []
        guard Set(confirmed) == Set(updated) else {
            throw PaperDropError("Zotero 返回的分类与本次调整不一致，请刷新后查看。")
        }
        return confirmed
    }

    private func readItem(_ key: String, headers: [String: String]) async throws -> ItemData {
        let (data, response) = try await request(itemPath(key), headers: headers)
        try check(response, data, expected: 200)
        let item = try JSONDecoder().decode(Entry<ItemData>.self, from: data).data
        guard item.key == key, item.deleted != 1 else {
            throw PaperDropError("Zotero 条目已移除，请刷新后重试。")
        }
        return item
    }

    private func attachmentItems() async throws -> [ItemData] {
        let items: [ItemData] = try await readList("/api/users/0/items?itemType=attachment")
        return items.filter { item in
            guard item.itemType == "attachment", item.deleted != 1,
                  item.linkMode == "imported_file" || item.linkMode == "imported_url",
                  let filename = item.filename, !filename.isEmpty else { return false }
            return item.contentType == "application/pdf" || (filename as NSString).pathExtension.lowercased() == "pdf"
        }
    }

    private func readList<T: Decodable>(_ path: String, firstPage: (Data, HTTPURLResponse)? = nil) async throws -> [T] {
        let query = path + (path.contains("?") ? "&" : "?") + "limit=100"
        var result: [T] = []
        while true {
            let (data, response): (Data, HTTPURLResponse)
            if result.isEmpty, let firstPage {
                (data, response) = firstPage
            } else {
                (data, response) = try await request(query + "&start=\(result.count)")
            }
            try check(response, data, expected: 200)
            let page = try JSONDecoder().decode([Entry<T>].self, from: data)
            result.append(contentsOf: page.map(\.data))
            guard !page.isEmpty, let total = response.value(forHTTPHeaderField: "Total-Results").flatMap(Int.init),
                  result.count < total else { return result }
        }
    }

    func ensureItem(key: String, collection: String, title: String, filename: String) async throws {
        let (data, response) = try await request(itemPath(key))
        let item: ItemData
        if response.statusCode == 404 {
            // Zotero 10.0.6 must read linkMode before it sets the attachment path.
            let body = try JSONSerialization.data(withJSONObject: [[
                "key": key, "version": 0, "itemType": "attachment",
                "linkMode": "imported_file", "title": title, "path": "storage:" + filename,
                "contentType": "application/pdf", "collections": [collection]
            ]], options: .sortedKeys)
            let result = try await write("/api/users/0/items", body: body, expected: 200)
            let write = try JSONDecoder().decode(WriteResult<ItemData>.self, from: result)
            guard let created = write.successful["0"]?.data else {
                throw PaperDropError(write.failed["0"]?.message ?? "Zotero 未返回已创建的附件。")
            }
            item = created
        } else {
            try check(response, data, expected: 200)
            item = try JSONDecoder().decode(Entry<ItemData>.self, from: data).data
        }
        guard item.key == key, item.itemType == "attachment", item.linkMode == "imported_file",
              item.deleted != 1, item.collections?.contains(collection) == true else {
            throw PaperDropError("待续传的 Zotero 条目已更改或已离开所选分类。")
        }
    }

    func upload(key: String, file: URL, filename: String, md5: String, size: Int64, mtime: Int64) async throws {
        let path = itemPath(key) + "/file"
        let headers = ["If-None-Match": "*"]
        let result = try await write(path, body: form([
            ("md5", md5), ("filename", filename), ("filesize", String(size)),
            ("mtime", String(mtime)), ("contentType", "application/pdf")
        ]), type: "application/x-www-form-urlencoded", headers: headers, expected: 200)
        let upload = try JSONDecoder().decode(Upload.self, from: result)
        if upload.exists == 1 { return }
        guard let url = upload.url, let token = upload.uploadKey, !token.isEmpty,
              token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              url.scheme == base.scheme, url.host == base.host, url.port == base.port,
              url.path == "/api/local/uploads/\(token)", url.query == nil, url.fragment == nil,
              url.user == nil, url.password == nil else {
            throw PaperDropError("Zotero 返回了无效的本地上传地址。")
        }
        var uploadRequest = URLRequest(url: url)
        uploadRequest.httpMethod = "POST"
        uploadRequest.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.upload(for: uploadRequest, fromFile: file)
        guard let http = response as? HTTPURLResponse else { throw PaperDropError("Zotero 上传响应无效。") }
        try check(http, data, expected: 201)
        _ = try await write(path, body: form([("upload", token)]), type: "application/x-www-form-urlencoded",
                            headers: headers, expected: 204)
    }

    func storedFile(key: String) async throws -> URL {
        let (data, response) = try await request(itemPath(key) + "/file/view/url")
        try check(response, data, expected: 200)
        guard let value = String(data: data, encoding: .utf8),
              // Zotero can leave brackets literal while escaping spaces. Escape only
              // the brackets so Foundation preserves existing percent escapes.
              let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)
                  .replacingOccurrences(of: "[", with: "%5B")
                  .replacingOccurrences(of: "]", with: "%5D")),
              url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else {
            throw PaperDropError("Zotero 未返回可用的本地附件路径。")
        }
        return url
    }

    private func itemPath(_ key: String) -> String { "/api/users/0/items/\(key)" }

    private func request(_ path: String, method: String = "GET", body: Data? = nil,
                         headers: [String: String] = [:], pin: Bool = true) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: URL(string: path, relativeTo: base)!)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("3", forHTTPHeaderField: "Zotero-API-Version")
        if pin { request.setValue(serverID, forHTTPHeaderField: "Zotero-Server-ID") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw PaperDropError("Zotero 的响应无效。") }
        return (data, http)
    }

    private func write(_ path: String, method: String = "POST", body: Data, type: String = "application/json",
                       headers: [String: String] = [:], expected: Int) async throws -> Data {
        var headers = headers
        headers["Content-Type"] = type
        let server = headers["Zotero-Server-ID"] ?? serverID
        guard server == serverID else { throw PaperDropError("Zotero 文库已变化，请刷新后重试。") }
        headers["Zotero-Server-ID"] = server
        let credential = state.appendingPathComponent("key-\(digestText(server)).json")
        if apiKey == nil, let data = try? Data(contentsOf: credential) {
            apiKey = try? JSONDecoder().decode(Authorization.self, from: data).key
        }
        if let apiKey {
            headers["Zotero-API-Key"] = apiKey
            let (data, response) = try await request(path, method: method, body: body, headers: headers)
            if response.statusCode != 401 {
                try check(response, data, expected: expected)
                return data
            }
            if serverID == server { self.apiKey = nil }
        }
        let authorization = try JSONSerialization.data(withJSONObject: ["appName": "Scholar Cortex"])
        let (data, response) = try await request("/api/local/authorize", method: "POST", body: authorization,
                                                 headers: ["Content-Type": "application/json", "Zotero-Server-ID": server])
        if response.statusCode == 403 { throw PaperDropError("Zotero 未授予写入权限。请在 Zotero 的授权窗口允许后重试。") }
        try check(response, data, expected: 200)
        let granted = try JSONDecoder().decode(Authorization.self, from: data)
        if granted.remember {
            try JSONEncoder().encode(granted).write(to: credential, options: .atomic)
            if serverID == server { apiKey = granted.key }
        }
        headers["Zotero-API-Key"] = granted.key
        let (result, written) = try await request(path, method: method, body: body, headers: headers)
        try check(written, result, expected: expected)
        return result
    }

    private func check(_ response: HTTPURLResponse, _ data: Data, expected: Int) throws {
        guard response.statusCode == expected else {
            let detail = String(decoding: data.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw PaperDropError("Zotero 返回 HTTP \(response.statusCode)。\(detail)")
        }
    }

    private func form(_ pairs: [(String, String)]) -> Data {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return Data(pairs.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&").utf8)
    }
}
