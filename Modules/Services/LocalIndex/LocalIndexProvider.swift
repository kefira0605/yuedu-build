import Foundation

/// 云库浏览入口：把本地索引当成一个 OPDS 书库接进现成的浏览界面。
/// 分卷（已完结 / 未完结 / 完结未知）→ 字母 → 分页列出书名，点一下就从云盘下载入库。
/// 搜索走 `searchURL` + `feed`，和其它书库一样出现在统一搜索里，但答案在内存里算出来。
@MainActor
final class LocalIndexProvider: OPDSFeedProviding {
    static let shared = LocalIndexProvider()

    private var library: LocalIndexLibrary { .shared }

    var instance: SourceInstanceKey { SourceInstanceKey(type: .opds, id: LocalIndexLibrary.connectionID) }
    var displayName: String { LocalIndexLibrary.displayName }
    var availability: ProviderAvailability { .available }
    var rootURL: URL? { URL(string: "localindex://root") }

    func capabilities() async -> CollectionCapabilities {
        CollectionCapabilities(search: .asYouType, paginates: true)
    }

    // MARK: 浏览

    func browse(_ location: CollectionLocation?, after cursor: CollectionCursor?) async throws -> CollectionPage {
        await library.loadIfNeeded()
        if let location {
            if location.id.hasPrefix("status:") {
                return lettersPage(status: String(location.id.dropFirst("status:".count)))
            }
            if location.id.hasPrefix("list:") {
                return listPage(id: location.id, cursor: cursor)
            }
        }
        library.refreshInBackground()
        return rootPage()
    }

    private func rootPage() -> CollectionPage {
        guard !library.isEmpty else {
            let placeholder = CollectionLocation(id: "status:已完结", title: localized("索引尚未就绪"))
            return CollectionPage(entries: [.location(placeholder)], next: nil)
        }
        var entries: [CollectionEntry] = []
        for status in LocalIndexLibrary.statuses {
            let count = library.count(of: status)
            guard count > 0 else { continue }
            entries.append(.location(CollectionLocation(id: "status:\(status)",
                                                       title: "\(status) · \(count.formatted()) \(localized("本"))")))
        }
        return CollectionPage(entries: entries, next: nil)
    }

    private func lettersPage(status: String) -> CollectionPage {
        var entries: [CollectionEntry] = []
        for group in library.letters(of: status) {
            entries.append(.location(CollectionLocation(id: "list:\(status):\(group.letter)",
                                                       title: "\(group.letter) · \(group.count.formatted()) \(localized("本"))")))
        }
        return CollectionPage(entries: entries, next: nil)
    }

    private func listPage(id: String, cursor: CollectionCursor?) -> CollectionPage {
        let parts = id.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3 else { return CollectionPage(entries: [], next: nil) }
        let offset = cursor.flatMap { Int($0.value) } ?? 0
        let all = library.books(of: parts[1], letter: parts[2])
        guard offset < all.count else { return CollectionPage(entries: [], next: nil) }
        let slice = all[offset..<min(offset + LocalIndexLibrary.pageSize, all.count)]
        var entries: [CollectionEntry] = []
        for book in slice { entries.append(item(for: book)) }
        let next = offset + slice.count < all.count ? CollectionCursor(value: String(offset + slice.count)) : nil
        return CollectionPage(entries: entries, next: next)
    }

    // MARK: 搜索

    func searchURL(query: String, search: OPDSSearch?) async throws -> URL? {
        var components = URLComponents()
        components.scheme = "localindex"
        components.host = "search"
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        return components.url
    }

    func feed(_ url: URL, isSearch: Bool) async throws -> OPDSFeed {
        await library.loadIfNeeded()
        if isSearch,
           let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
               .queryItems?.first(where: { $0.name == "q" })?.value, !query.isEmpty {
            library.refreshInBackground()
            let hits = library.search(query)
            return OPDSFeed(title: "\(LocalIndexLibrary.displayName) · \(query)",
                            entries: hits.map(makeEntry))
        }
        let locations = rootPage().entries
        var entries: [OPDSEntry] = []
        for entry in locations {
            if case .location(let place) = entry {
                var components = URLComponents()
                components.scheme = "localindex"
                components.host = "status"
                components.queryItems = [URLQueryItem(name: "id", value: place.id)]
                entries.append(OPDSEntry(id: place.id, title: place.title, navigationURL: components.url))
            }
        }
        return OPDSFeed(title: LocalIndexLibrary.displayName, entries: entries)
    }

    // MARK: 条目

    private func makeEntry(_ book: LocalIndexBook) -> OPDSEntry {
        OPDSEntry(
            id: "localindex:\(book.path)",
            title: book.title,
            author: book.author.isEmpty ? nil : book.author,
            acquisitions: [OPDSAcquisition(url: LocalIndexLibrary.fileURL(for: book.path),
                                           type: "text/plain",
                                           rel: "http://opds-spec.org/acquisition")],
            language: "zh",
            category: book.status
        )
    }

    private func item(for book: LocalIndexBook) -> CollectionEntry {
        let entry = makeEntry(book)
        let record = SourceRecord.derived(from: entry, connectionID: instance.id, connectionKind: .opds)
        let summary = WorkSummary.opds(entry, record: record, connectionID: instance.id)
        return .item(record, summary, .opdsEntry(entry, connectionID: instance.id))
    }
}
