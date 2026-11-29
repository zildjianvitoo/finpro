//
//  main.swift
//  LyricSyncEval (Mac tool, not part of the app)
//
//  Measures how well the lyrics follow the song against labels: the time each lyric line really
//  starts, tapped by a person (label.html) or, for English songs, taken from the words the
//  on-device recognizer hears in the separated vocals. Compiled with the app's own lyric,
//  separation and preparation code by run.sh, so it measures what the app does.
//
//  Modes (paths are audio files; labels live in <song folder>/labels/<song name>.json):
//    lines <song>…      write <song name>.lines.json, the lyric lines the app finds, for label.html
//    asr-label <song>…  write labels from recognized words (English only)
//    words-label <song> <words.json>  write labels from words another recognizer heard (Whisper)
//    eval <song>…       compare the trimmer and the recording screen against the labels
//

import AVFoundation
import Foundation

// MARK: - Labels

struct LabelFile: Codable {
    struct Line: Codable { let text: String; let start: Double }
    let file: String
    let source: String
    let lines: [Line]
}

func labelURL(for song: URL, suffix: String = "json") -> URL {
    song.deletingLastPathComponent().appendingPathComponent("labels", isDirectory: true)
        .appendingPathComponent(song.deletingPathExtension().lastPathComponent + "." + suffix)
}

/// Whether a shown line is the labelled one: the same text, or its beginning (a line cut at the
/// part's end keeps only its first words; one missing its first words does not count).
func isLine(_ shown: String, _ label: String) -> Bool {
    let shown = normalized(shown), label = normalized(label)
    return !shown.isEmpty && label.hasPrefix(shown)
}

func normalized(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }
        .map(String.init).joined()
        .split(separator: " ").joined(separator: " ")
}

// MARK: - The app's lyrics for a file

func titleAndArtist(_ url: URL) async -> (String, String?) {
    let metadata = (try? await AVURLAsset(url: url).load(.commonMetadata)) ?? []
    func value(_ id: AVMetadataIdentifier) async -> String? {
        guard let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: id).first,
              let text = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        return text
    }
    let guess = SongTitleGuess.from(fileName: url.deletingPathExtension().lastPathComponent)
    guard let title = await value(.commonIdentifierTitle) else { return (guess.title, guess.artist) }
    return (title, await value(.commonIdentifierArtist) ?? guess.artist)
}

func appLyrics(_ url: URL, duration: Double) async throws -> SongLyrics? {
    let (title, artist) = await titleAndArtist(url)
    return try await LRCLibLyricsProvider().lyrics(title: title, artist: artist, duration: duration, audioURL: url)
}

// MARK: - Display rules (what each screen highlights at a song time)

/// Trimmer: the line whose time contains `time` (the app before the hold), or the last started
/// line held up to `lineHoldAfterEnd` into a break (the app after).
func trimmerLine(_ lines: [LyricLine], at time: Double) -> LyricLine? {
    #if TRIMMER_HOLD
    guard let index = lines.lastIndex(where: { $0.start <= time }) else { return nil }
    let line = lines[index]
    let nextStart = index + 1 < lines.count ? lines[index + 1].start : .infinity
    return time < max(line.end, min(nextStart, line.end + 3)) ? line : nil
    #else
    return lines.last { $0.start <= time && time < $0.end }
    #endif
}

/// Recording screen: the last line that has started (`Array+LyricLine.currentIndex`).
func recordingLine(_ lines: [LyricLine], at time: Double) -> LyricLine? {
    lines.last { $0.start <= time }
}

// MARK: - Scores

struct Score {
    var startErrors: [Double] = []
    var shownSamples = 0, rightSamples = 0
    mutating func add(_ other: Score) {
        startErrors += other.startErrors
        shownSamples += other.shownSamples
        rightSamples += other.rightSamples
    }
    func percent(_ tolerance: Double) -> Double {
        startErrors.isEmpty ? .nan : 100 * Double(startErrors.filter { abs($0) <= tolerance }.count) / Double(startErrors.count)
    }
    var shown: Double { shownSamples == 0 ? .nan : 100 * Double(rightSamples) / Double(shownSamples) }
    var text: String {
        let sorted = startErrors.map(abs).sorted()
        let median = sorted.isEmpty ? Double.nan : sorted[sorted.count / 2]
        let signed = startErrors.sorted()
        let bias = signed.isEmpty ? Double.nan : signed[signed.count / 2]
        return String(format: "%3d lines | start ≤0.3 s %5.1f%%  ≤0.5 s %5.1f%%  median |err| %.2f s (early/late %+.2f) | right line shown %5.1f%%",
                      startErrors.count, percent(0.3), percent(0.5), median, bias, shown)
    }
}

/// Pairs each labelled line with the lyric line of the same text nearest in time (within 10 s).
func pairs(_ lines: [LyricLine], _ labels: [LabelFile.Line]) -> [(line: LyricLine, label: LabelFile.Line)] {
    var used = Set<Int>()
    var result: [(LyricLine, LabelFile.Line)] = []
    for label in labels {
        let candidates = lines.enumerated().filter { !used.contains($0.offset) && isLine($0.element.text, label.text)
            && abs($0.element.start - label.start) <= 10 }
        guard let best = candidates.min(by: { abs($0.element.start - label.start) < abs($1.element.start - label.start) }) else { continue }
        used.insert(best.offset)
        result.append((best.element, label))
    }
    return result
}

/// Start errors (lyric minus label), and whether the right line is shown during the first 2 s
/// (or until the next label) after each labelled start, inside `window` of the song.
func score(_ lines: [LyricLine], labels: [LabelFile.Line], window: ClosedRange<Double>,
           shownLine: ([LyricLine], Double) -> LyricLine?) -> Score {
    var score = Score()
    let inside = labels.filter { window.contains($0.start) }
    for (line, label) in pairs(lines, inside) { score.startErrors.append(line.start - label.start) }
    for (index, label) in inside.enumerated() {
        let next = index + 1 < inside.count ? inside[index + 1].start : window.upperBound
        let end = min(label.start + 2, next, window.upperBound)
        var time = label.start
        while time < end {
            score.shownSamples += 1
            if let shown = shownLine(lines, time), isLine(shown.text, label.text) { score.rightSamples += 1 }
            time += 0.05
        }
    }
    return score
}

// MARK: - Recording: the prepared part's lyrics, as the app builds them

func guideLines(_ lines: [LyricLine]) -> [LyricGuideNotesUseCase.Line] {
    lines.map { .init(start: $0.start, end: $0.end, wordWeights: $0.words.map { $0.end - $0.start }, words: $0.words.map(\.text)) }
}

func placed(_ lines: [LyricLine], _ guide: [[LyricGuideNotesUseCase.Word]], shift: Double) -> [LyricLine] {
    guard guide.count == lines.count else { return lines }
    return zip(lines, guide).map { line, sung in
        let words = sung.count == line.words.count ? zip(line.words, sung).map { LyricWord(text: $0.text, start: $1.start, end: $1.end) }
            : line.words.map { LyricWord(text: $0.text, start: $0.start + shift, end: $0.end + shift) }
        return LyricLine(id: line.id, text: line.text, start: line.start + shift, end: line.end + shift, words: words)
    }
}

func moved(_ lines: [LyricLine], by seconds: Double) -> [LyricLine] {
    lines.map { LyricLine(id: $0.id, text: $0.text, start: $0.start + seconds, end: $0.end + seconds,
                          words: $0.words.map { LyricWord(text: $0.text, start: $0.start + seconds, end: $0.end + seconds) }) }
}

/// The parts a user typically sings: the suggested chorus, the first verse, and one starting inside a phrase.
func parts(of song: SongLyrics, duration: Double) -> [(name: String, range: ClosedRange<Double>)] {
    var starts: [(String, Double)] = []
    if let chorus = song.chorus { starts.append(("chorus", max(0, song.lines[chorus.lowerBound].start - 1))) }
    starts.append(("verse", max(0, song.lines[0].start - 1)))
    let middle = song.lines[song.lines.count / 2]
    starts.append(("mid-phrase", middle.start + min(1, (middle.end - middle.start) / 3)))
    return starts.map { ($0.0, $0.1...min(duration - 0.5, $0.1 + 60)) }
}

/// Labels from heard words (text, start): a line is labelled where its first three words are
/// heard in a row (all of a shorter line), within 3 s of the synced time, in order. Repeated
/// phrases ("you better run") would otherwise land on the wrong repeat.
func labelsFromWords(_ heard: [(text: String, start: Double)], song: SongLyrics) -> [LabelFile.Line] {
    let tokens = heard.flatMap { word -> [(String, Double)] in
        word.text.split(separator: " ").map { (normalized(String($0)), word.start) }
    }.filter { !$0.0.isEmpty }
    var labels: [LabelFile.Line] = []
    var next = 0
    for line in song.lines {
        let words = normalized(line.text).split(separator: " ").map(String.init)
        guard let first = words.first else { continue }
        let needed = Array(words.prefix(3))
        var found: Int?
        var index = next
        while index < tokens.count, tokens[index].1 <= line.start + 3 {
            if tokens[index].0 == first, abs(tokens[index].1 - line.start) <= 3,
               index + needed.count <= tokens.count,
               zip(needed, tokens[index..<(index + needed.count)]).allSatisfy({ $0 == $1.0 }) {
                found = index
                break
            }
            index += 1
        }
        guard let found else { continue }
        labels.append(.init(text: line.text, start: tokens[found].1))
        next = found + 1
    }
    return labels
}

// MARK: - Main

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 3 else {
    print("usage: LyricSyncEval <CrepeTiny.mlmodelc> <HTDemucs.mlmodelc> <work dir> <lines|asr-label|eval> <song>…")
    exit(2)
}
let crepe = URL(fileURLWithPath: arguments[0]), demucs = URL(fileURLWithPath: arguments[1])
let work = URL(fileURLWithPath: arguments[2])
let mode = arguments[3]
let songs = arguments.dropFirst(4).map { URL(fileURLWithPath: $0) }
let separation = HTDemucsStemSeparationRepository(modelURL: demucs, directory: work.appendingPathComponent("separation"))

switch mode {
case "lines":
    for url in songs {
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        guard let song = try await appLyrics(url, duration: duration) else { print("\(url.lastPathComponent): no lyrics"); continue }
        let out = labelURL(for: url, suffix: "lines.json")
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        let file = LabelFile(file: url.lastPathComponent, source: "\(song.matchedArtist) - \(song.matchedTitle) (LRCLIB)",
                             lines: song.lines.map { .init(text: $0.text, start: $0.start) })
        try JSONEncoder().encode(file).write(to: out)
        print("\(url.lastPathComponent): \(song.lines.count) lines → \(out.path)")
    }

case "asr-label":
    for url in songs {
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        guard let song = try await appLyrics(url, duration: duration) else { print("\(url.lastPathComponent): no lyrics"); continue }
        let stems = try await separation.separateStems(from: url, trimRange: 0...(duration - 0.5))
        let heard = await SpeechTranscriberWordRecognition().recognizeWords(in: stems.vocalGuideURL,
                                                                            lyrics: song.lines.map(\.text).joined(separator: " "))
        let labels = labelsFromWords(heard.map { ($0.text, $0.startTime) }, song: song)
        let out = labelURL(for: url)
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(LabelFile(file: url.lastPathComponent, source: "asr", lines: labels)).write(to: out)
        print("\(url.lastPathComponent): \(labels.count) of \(song.lines.count) lines labelled from \(heard.count) heard words → \(out.path)")
    }

case "words-label":
    // words-label <song> <words.json>: words heard by another recognizer (e.g. Whisper), as
    // [{"text": …, "start": …}] on the song's timeline.
    let url = songs[0]
    let duration = try await AVURLAsset(url: url).load(.duration).seconds
    guard let song = try await appLyrics(url, duration: duration) else { print("\(url.lastPathComponent): no lyrics"); exit(1) }
    struct Heard: Decodable { let text: String; let start: Double }
    let heard = try JSONDecoder().decode([Heard].self, from: Data(contentsOf: songs[1]))
    let labels = labelsFromWords(heard.map { ($0.text, $0.start) }, song: song)
    let out = labelURL(for: url)
    try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(LabelFile(file: url.lastPathComponent, source: "whisper", lines: labels)).write(to: out)
    print("\(url.lastPathComponent): \(labels.count) of \(song.lines.count) lines labelled from \(heard.count) heard words → \(out.path)")

case "eval":
    let prepare = PrepareSongUseCase(separation: separation, analysis: CrepeAnalysisRepository(modelURL: crepe), fallbackAnalysis: nil,
                                     transposition: AudioTranspositionRepositoryImpl(cacheDirectory: work.appendingPathComponent("transposed")),
                                     wordRecognition: SpeechTranscriberWordRecognition())
    let range = VocalRange(lowestMIDI: 48, highestMIDI: 72)
    var allTrimmer = Score(), allRecording = Score()
    for url in songs {
        guard let data = try? Data(contentsOf: labelURL(for: url)),
              let labelFile = try? JSONDecoder().decode(LabelFile.self, from: data) else {
            print("=== \(url.lastPathComponent): no labels"); continue
        }
        let labels = labelFile.lines.sorted { $0.start < $1.start }
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        guard let song = try await appLyrics(url, duration: duration) else { print("=== \(url.lastPathComponent): no lyrics"); continue }
        print("=== \(url.lastPathComponent) (labels: \(labelFile.source), \(labels.count) lines; lyrics: \(song.matchedArtist) - \(song.matchedTitle))")
        var trimmer = Score(), recording = Score()
        for (name, trim) in parts(of: song, duration: duration) {
            let part = score(song.lines, labels: labels, window: trim, shownLine: trimmerLine)
            let cut = song.lines.compactMap { $0.clipped(to: trim) }
            #if RECUT_AFTER_BACKOFF
            let choices = try await prepare.executeChoices(audioURL: url, trimRange: trim, vocalRange: range, lyricLines: guideLines(cut),
                lyricLinesForTrim: { range in guideLines(song.lines.compactMap { $0.clipped(to: range) }) }, recommendationLimit: 1)
            let preparedStart = trim.lowerBound - choices.clipStartShift
            let main = choices.clipStartShift > 0 ? song.lines.compactMap { $0.clipped(to: preparedStart...trim.upperBound) } : cut
            #else
            let choices = try await prepare.executeChoices(audioURL: url, trimRange: trim, vocalRange: range, lyricLines: guideLines(cut),
                                                           recommendationLimit: 1)
            let preparedStart = trim.lowerBound - choices.clipStartShift
            let main = moved(cut, by: choices.clipStartShift)
            #endif
            // On the song's timeline, so it compares with the labels.
            let final = moved(placed(main, choices.guideWords, shift: choices.lyricLineShift), by: preparedStart)
            let sung = score(final, labels: labels, window: preparedStart...trim.upperBound, shownLine: recordingLine)
            let lost = labels.filter { (preparedStart...trim.upperBound).contains($0.start) }.count - pairs(final, labels.filter {
                (preparedStart...trim.upperBound).contains($0.start) }).count
            print(String(format: "  %-10@ %5.1f–%5.1f s  backoff %.2f s  shift %+.2f s%@", name as NSString, trim.lowerBound, trim.upperBound,
                         choices.clipStartShift, choices.lyricLineShift, (lost > 0 ? " — \(lost) labelled line(s) missing" : "") as NSString))
            print("     trimmer   " + part.text)
            print("     recording " + sung.text)
            trimmer.add(part); recording.add(sung)
        }
        print("  SONG trimmer   " + trimmer.text)
        print("  SONG recording " + recording.text)
        allTrimmer.add(trimmer); allRecording.add(recording)
    }
    print("ALL trimmer   " + allTrimmer.text)
    print("ALL recording " + allRecording.text)

default:
    print("unknown mode \(mode)")
    exit(2)
}
