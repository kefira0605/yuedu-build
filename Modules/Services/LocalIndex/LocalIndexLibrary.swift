import Foundation

/// 云库本地索引：把云盘上的「书库索引」读进内存，浏览和搜索都在本地完成。
/// 只有真正取书时才走网络——按索引里的真实路径，直接从云盘下载。
///
/// 索引会从云盘远程更新：覆盖上传 `index/index.json` 后，App 下次打开云库时会在后台替换。
struct LocalIndexBook: Codable, Hashable, Sendable {
    var title: String
    var author: String
    var status: String
    var path: String

    enum CodingKeys: String, CodingKey {
        case title = "t", author = "a", status = "c", path = "p"
    }

    /// `小说书库/已完结/C/书名 - 作者.txt` 的第三段，即字母分组。
    var letter: String {
        let parts = path.split(separator: "/")
        return parts.count >= 3 ? String(parts[2]).uppercased() : String(title.prefix(1)).uppercased()
    }
}

struct LocalIndexPayload: Codable, Sendable {
    var generatedAt: Int64?
    var count: Int?
    var books: [LocalIndexBook]

    enum CodingKeys: String, CodingKey {
        case generatedAt = "generated_at", count, books
    }
}

@MainActor
final class LocalIndexLibrary {
    static let shared = LocalIndexLibrary()

    static let connectionID = "builtin.lansod.localindex"
    static let displayName = "小蓝云库"
    /// 云库根地址：书从这里下载，索引也从这里取。
    static let cloudRoot = "https://pan.lansod.cn/dav/"
    /// 远程索引的两个候选地址，先找第一个，找不到再试第二个。
    static let remoteIndexURLs = [
        "https://pan.lansod.cn/dav/index/index.json",
        "https://pan.lansod.cn/dav/index.json"
    ]

    static let statuses = ["已完结", "未完结", "完结未知"]

    private(set) var books: [LocalIndexBook] = []
    private(set) var generatedAt: Date?
    private var loaded = false
    private var refreshing = false
    private var lastRefreshCheck: Date?

    /// 每页多少本。列表是虚拟的，翻页靠游标，不一次全塞给 UI。
    static let pageSize = 100

    private var cacheURL: URL {
        let directory = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return directory.appendingPathComponent("LocalCloudIndex.json")
    }

    // MARK: 读取

    /// 先读远程缓存（上次更新下来的），没有再用包里自带的种子。
    func loadIfNeeded() async {
        guard !loaded else { return }
        loaded = true
        if let payload = await Self.read(cacheURL) {
            apply(payload)
            return
        }
        if let payload = await Self.readBundle() {
            apply(payload)
        }
    }

    private func apply(_ payload: LocalIndexPayload) {
        books = payload.books
        generatedAt = payload.generatedAt.map { Date(timeIntervalSince1970: Double($0) / 1000) }
    }

    nonisolated private static func read(_ url: URL) async -> LocalIndexPayload? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decode(data)
    }

    nonisolated private static func readBundle() async -> LocalIndexPayload? {
        guard let url = Bundle.main.url(forResource: "LocalIndexSeed", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return decode(data)
    }

    nonisolated private static func decode(_ data: Data) -> LocalIndexPayload? {
        try? JSONDecoder().decode(LocalIndexPayload.self, from: data)
    }

    // MARK: 远程更新

    /// 打开云库时在后台调用：六小时内只查一次，免得每次进页面都拉几兆。
    func refreshInBackground(force: Bool = false) {
        guard !refreshing else { return }
        let interval: TimeInterval = force ? 0 : 6 * 3600
        if !force, let last = lastRefreshCheck, Date().timeIntervalSince(last) < interval { return }
        refreshing = true
        lastRefreshCheck = Date()
        Task { [weak self] in
            let payload = await Self.fetchRemote()
            guard let self else { return }
            self.refreshing = false
            guard let payload, !payload.books.isEmpty else { return }
            self.apply(payload)
            if let data = try? JSONEncoder().encode(payload) {
                try? data.write(to: self.cacheURL, options: .atomic)
            }
        }
    }

    nonisolated private static func fetchRemote() async -> LocalIndexPayload? {
        for raw in remoteIndexURLs {
            guard let url = URL(string: raw) else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse, http.statusCode == 200 else { continue }
            if let payload = decode(data), !payload.books.isEmpty { return payload }
        }
        return nil
    }

    // MARK: 浏览

    var isEmpty: Bool { books.isEmpty }

    func count(of status: String) -> Int {
        books.reduce(into: 0) { total, book in
            if book.status == status { total += 1 }
        }
    }

    /// 某个分卷里的字母分组，按字母排序；同组分不到字母的落在 `#`。
    func letters(of status: String) -> [(letter: String, count: Int)] {
        var counts: [String: Int] = [:]
        for book in books where book.status == status {
            counts[book.letter, default: 0] += 1
        }
        return counts.map { (letter: $0.key, count: $0.value) }
            .sorted { $0.letter == "#" ? false : ($1.letter == "#" ? true : $0.letter < $1.letter) }
    }

    func books(of status: String, letter: String) -> [LocalIndexBook] {
        books.filter { $0.status == status && $0.letter == letter }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    // MARK: 搜索

    /// 书名或作者里含全部关键词。打分只用来把「书名开头就是它」的排在前面。
    func search(_ query: String, limit: Int = 200) -> [LocalIndexBook] {
        let tokens = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return [] }
        var hits: [(score: Int, book: LocalIndexBook)] = []
        for book in books {
            let title = book.title.lowercased()
            let author = book.author.lowercased()
            guard tokens.allSatisfy({ title.contains($0) || author.contains($0) }) else { continue }
            let score: Int
            if title.hasPrefix(tokens[0]) { score = 0 } else if title.contains(tokens[0]) { score = 1 } else { score = 2 }
            hits.append((score, book))
        }
        return hits.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score < rhs.score }
            return lhs.book.title.localizedStandardCompare(rhs.book.title) == .orderedAscending
        }
        .prefix(limit)
        .map(\.book)
    }

    // MARK: 地址

    /// 索引里的相对路径 → 云盘上的下载地址。
    nonisolated static func fileURL(for path: String) -> URL {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        let encoded = path.split(separator: "/", omittingEmptySubsequences: false)
            .map { String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
            .joined(separator: "/")
        return URL(string: cloudRoot + encoded) ?? URL(string: cloudRoot)!
    }
}
