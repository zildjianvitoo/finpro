//
//  SongArtist.swift
//  finpro
//
//  Whether two artist credits name the same performer, however they are written ("Peabo Bryson &
//  Regina Belle", "Regina Belle feat. Peabo Bryson", "ZAYN; Zhavia"): used to keep the lyrics of
//  the version the file is and to notice when Shazam names another performer than the lyrics.
//

import Foundation

nonisolated enum SongArtist {
    /// Separators between the names in one credit.
    private static let separators = #"\s*(?:&|,|;|/|\+|\bfeat\.?|\bft\.?|\bfeaturing\b|\bwith\b|\band\b|\bdan\b|\bx\b|\bvs\.?)\s*"#

    /// The performer names in `credit`, case and accents ignored.
    static func names(in credit: String) -> Set<String> {
        let folded = credit.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let parts = folded.replacingOccurrences(of: separators, with: "|", options: .regularExpression)
            .split(separator: "|")
            .map { $0.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined() }
            .filter { !$0.isEmpty }
        return Set(parts)
    }

    /// True when the credits share a performer.
    static func same(_ a: String, _ b: String) -> Bool {
        let first = names(in: a), second = names(in: b)
        return !first.isEmpty && !first.isDisjoint(with: second)
    }
}
