import Foundation

/// How Discogs names are shown in the app and written into tags. Same rules as the Android app.
public enum Naming {
    /// "Nirvana (2)" → "Nirvana". Discogs numbers artists and labels that share a name.
    public static func stripDisambiguation(_ name: String) -> String {
        name.replacingOccurrences(of: #"\s+\(\d+\)$"#, with: "", options: .regularExpression)
    }

    /// Joins artists the way Discogs shows them: the name variation (ANV) if set, each followed
    /// by its join word. "," joins become ", "; others get spaces ("A & B", "A Feat. B").
    public static func displayArtist(_ artists: [DiscogsArtist]) -> String {
        var out = ""
        for (i, artist) in artists.enumerated() {
            let name = artist.anv.trimmingCharacters(in: .whitespaces).isEmpty ? artist.name : artist.anv
            out += stripDisambiguation(name).trimmingCharacters(in: .whitespaces)
            if i < artists.count - 1 {
                let join = artist.join.trimmingCharacters(in: .whitespaces)
                out += (join.isEmpty || join == ",") ? ", " : " \(join) "
            }
        }
        return out.isEmpty ? String(localized: "Unknown artist") : out
    }

    /// Sort key: case-insensitive, ignoring a leading "The ".
    public static func artistSortKey(_ artist: String) -> String {
        var key = artist.lowercased()
        if key.hasPrefix("the ") { key.removeFirst(4) }
        return key.trimmingCharacters(in: .whitespaces)
    }

    /// e.g. [2×Vinyl, LP, Album] + [7", Single] → "2×Vinyl, LP, Album + 7", Single".
    public static func formatSummary(_ formats: [DiscogsFormat]) -> String {
        formats.map { f in
            let name = f.quantity > 1 ? "\(f.quantity)×\(f.name)" : f.name
            return ([name] + f.descriptions).filter { !$0.isEmpty }.joined(separator: ", ")
        }.joined(separator: " + ")
    }

    /// "Inner Ear · INN 227L" style label line: first label and its catalogue number.
    public static func labelLine(_ labels: [DiscogsLabel]) -> String {
        guard let first = labels.first else { return "" }
        let name = stripDisambiguation(first.name)
        let catno = first.catno.trimmingCharacters(in: .whitespaces)
        return catno.isEmpty || catno.lowercased() == "none" ? name : "\(name) · \(catno)"
    }
}

/// The physical formats the library filter offers.
public enum FormatKind: String, CaseIterable, Sendable, Codable {
    case lp, twelveInch, sevenInch, boxSet, other

    public var label: String {
        switch self {
        case .lp: return "LP"
        case .twelveInch: return "12\""
        case .sevenInch: return "7\""
        case .boxSet: return String(localized: "Box set")
        case .other: return String(localized: "Other")
        }
    }

    /// Every kind a release counts as (a box of LPs is both `.boxSet` and `.lp`).
    public static func kinds(of formats: [DiscogsFormat]) -> Set<FormatKind> {
        var kinds = Set<FormatKind>()
        for f in formats {
            let descriptions = Set(f.descriptions)
            if f.name == "Box Set" || descriptions.contains("Box Set") { kinds.insert(.boxSet) }
            if f.name == "Vinyl" {
                if descriptions.contains("LP") { kinds.insert(.lp) }
                if descriptions.contains("12\"") && !descriptions.contains("LP") { kinds.insert(.twelveInch) }
                if descriptions.contains("7\"") { kinds.insert(.sevenInch) }
                if descriptions.isDisjoint(with: ["LP", "12\"", "7\""]) { kinds.insert(.other) }
            } else if f.name != "Box Set" && f.name != "All Media" {
                kinds.insert(.other)
            }
        }
        return kinds.isEmpty ? [.other] : kinds
    }
}
