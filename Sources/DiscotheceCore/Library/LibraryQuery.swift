import Foundation

/// A collection copy prepared for display, search and filtering.
public struct LibraryEntry: Identifiable, Sendable, Equatable {
    public let item: CollectionItem
    public let artist: String
    public let artistSortKey: String
    public let labelLine: String
    public let formatSummary: String
    public let formatKinds: Set<FormatKind>
    /// The Digitized field's value (an ISO date) if set; nil if not digitized.
    public let digitized: String?
    private let haystack: String

    public var id: Int { item.instanceId }
    public var releaseId: Int { item.releaseId }
    public var title: String { item.basic.title }
    public var year: Int { item.basic.year }
    public var isDigitized: Bool { digitized != nil }

    public init(item: CollectionItem, digitizedFieldId: Int?, locallyDigitized: Set<Int> = []) {
        self.item = item
        artist = Naming.displayArtist(item.basic.artists)
        artistSortKey = Naming.artistSortKey(artist)
        labelLine = Naming.labelLine(item.basic.labels)
        formatSummary = Naming.formatSummary(item.basic.formats)
        formatKinds = FormatKind.kinds(of: item.basic.formats)
        let value = digitizedFieldId.flatMap { item.note($0) }?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value, !value.isEmpty {
            digitized = value
        } else if locallyDigitized.contains(item.instanceId) {
            digitized = String(localized: "exported")
        } else {
            digitized = nil
        }
        let labels = item.basic.labels.map { "\($0.name) \($0.catno)" }.joined(separator: " ")
        haystack = LibraryQuery.fold("\(artist) \(item.basic.title) \(labels)")
    }

    public func matches(_ foldedTerms: [String]) -> Bool {
        foldedTerms.allSatisfy { haystack.contains($0) }
    }
}

public struct LibraryQuery: Sendable, Equatable {
    public enum Status: String, CaseIterable, Sendable {
        case all, notDigitized, digitized
    }

    public enum Sort: String, CaseIterable, Sendable {
        case artist, title, year, dateAdded
    }

    public var text = ""
    public var status: Status = .all
    public var format: FormatKind?
    public var sort: Sort = .artist

    public init(text: String = "", status: Status = .all, format: FormatKind? = nil, sort: Sort = .artist) {
        self.text = text
        self.status = status
        self.format = format
        self.sort = sort
    }

    /// Case- and accent-insensitive, so "δεληβοριας" finds "Δεληβοριάς" and "beyonce" finds "Beyoncé".
    public static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    public func apply(to entries: [LibraryEntry]) -> [LibraryEntry] {
        let terms = Self.fold(text).split(whereSeparator: \.isWhitespace).map(String.init)
        let filtered = entries.filter { entry in
            switch status {
            case .all: break
            case .notDigitized: if entry.isDigitized { return false }
            case .digitized: if !entry.isDigitized { return false }
            }
            if let format, !entry.formatKinds.contains(format) { return false }
            return terms.isEmpty || entry.matches(terms)
        }
        return filtered.sorted(by: sortOrder)
    }

    private func sortOrder(_ a: LibraryEntry, _ b: LibraryEntry) -> Bool {
        func byArtist() -> Bool {
            if a.artistSortKey != b.artistSortKey { return a.artistSortKey.localizedStandardCompare(b.artistSortKey) == .orderedAscending }
            if a.year != b.year { return a.year < b.year }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
        switch sort {
        case .artist:
            return byArtist()
        case .title:
            let order = a.title.localizedStandardCompare(b.title)
            return order == .orderedSame ? byArtist() : order == .orderedAscending
        case .year:
            return a.year == b.year ? byArtist() : a.year > b.year
        case .dateAdded:
            return (a.item.dateAdded ?? "") > (b.item.dateAdded ?? "")
        }
    }
}
