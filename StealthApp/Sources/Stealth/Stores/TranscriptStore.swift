import Foundation
import Combine

/// One finished transcript line, with speaker + timestamp.
struct TranscriptLine: Identifiable, Equatable {
    let id: UUID
    init(id: UUID = UUID(), speaker: Speaker, at: Date, content: String) {
        self.id = id; self.speaker = speaker; self.at = at; self.content = content
    }
    let speaker: Speaker
    let at: Date
    let content: String

    var clock: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: at)
    }
}

/// Observable two-sided transcript (You / Them), updated immutably.
@MainActor
final class TranscriptStore: ObservableObject {
    @Published private(set) var lines: [TranscriptLine] = []

    private(set) var archivedLines: [TranscriptLine] = []
    private(set) var fragmentRevisions: [TranscriptFragment] = []
    func archiveSnapshot(since: Date) -> [SessionLine] {
        archivedLines.filter { $0.at >= since }.map { SessionLine(from: $0, fragmentIDs: fragmentsByLine[$0.id, default: []].map(\.id)) }
    }

    /// In-progress (not-yet-final) text per speaker, shown dimmer while streaming.
    @Published private(set) var partialThem: String = ""
    @Published private(set) var partialYou: String = ""
    var hasContent: Bool { !lines.isEmpty || !partialThem.isEmpty || !partialYou.isEmpty }

    func setPartial(_ text: String, speaker: Speaker) {
        switch speaker {
        case .them, .room: partialThem = text
        case .you: partialYou = text
        }
    }

    func appendDelta(_ delta: String, speaker: Speaker) {
        switch speaker {
        case .them, .room: partialThem += delta
        case .you: partialYou += delta
        }
    }

    /// Discard the in-progress partial for a speaker without committing it.
    func clearPartial(_ speaker: Speaker) {
        switch speaker {
        case .them, .room: partialThem = ""
        case .you: partialYou = ""
        }
    }

    /// Commit the current partial for a speaker as a finished line.
    func commitPartial(_ speaker: Speaker, now: Date = Date()) {
        let text: String
        switch speaker {
        case .them, .room: text = partialThem; partialThem = ""
        case .you: text = partialYou; partialYou = ""
        }
        commit(text, speaker: speaker, now: now)
    }

    /// Commit a complete transcribed line.
    func commit(_ line: String, speaker: Speaker, now: Date = Date()) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let entry = TranscriptLine(speaker: speaker, at: now, content: trimmed)
        lineIndexByID[entry.id] = archivedLines.count
        archivedLines.append(entry)
        lines = Array(archivedLines.suffix(Config.transcriptLineLimit))
    }

    /// The user's own preview saved when the far end started talking. `text` is the part still
    /// waiting for its final; `settled` is what earlier finals already confirmed on the same line.
    private var protectedPreview: (id: UUID, text: String, at: Date, settled: String)?

    func preserveOwnPreview(_ text: String, at now: Date = Date()) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        if let saved = protectedPreview {
            if now.timeIntervalSince(saved.at) < 12, Self.settles(saved.text, into: value), let index = lineIndex(for: saved.id) {
                archivedLines[index] = TranscriptLine(id: archivedLines[index].id, speaker: .you, at: archivedLines[index].at,
                                                      content: Self.joined(saved.settled, value))
                protectedPreview = (saved.id, value, now, saved.settled)
                lines = Array(archivedLines.suffix(Config.transcriptLineLimit))
                clearPartial(.you)
                return
            }
            protectedPreview = nil
            retireUnconfirmedRest(saved)
        }
        commit(value, speaker: .you, now: now)
        protectedPreview = archivedLines.last.map { ($0.id, value, now, "") }
        clearPartial(.you)
    }

    /// A saved rest that will not be confirmed (a different preview was saved, its 12 s expired,
    /// or the next final did not settle it) leaves its line with only the confirmed part. Only
    /// while the line still shows exactly the provisional text: a later revision is kept.
    private func retireUnconfirmedRest(_ saved: (id: UUID, text: String, at: Date, settled: String)) {
        guard !saved.settled.isEmpty, let index = lineIndex(for: saved.id) else { return }
        let line = archivedLines[index]
        guard line.content == Self.joined(saved.settled, saved.text) else { return }
        archivedLines[index] = TranscriptLine(id: line.id, speaker: line.speaker, at: line.at, content: saved.settled)
        lines = Array(archivedLines.suffix(Config.transcriptLineLimit))
    }

    /// Whether `text` is the recognizer's settled version of a saved `preview`, possibly continued.
    /// Between preview and final the recognizer revises words and punctuation ("毕业位于" →
    /// "毕位于", "质量我看" → "质量，我看"), so an exact prefix test kept both as separate lines.
    /// Letters and digits only; most of the preview must reappear, in order, at the final's start.
    nonisolated private static func normalized(_ value: String) -> [Character] {
        value.lowercased().filter { $0.isLetter || $0.isNumber }.map { $0 }
    }
    nonisolated static func settles(_ preview: String, into text: String) -> Bool {
        let p = normalized(preview), f = normalized(text)
        guard !p.isEmpty, !f.isEmpty else { return false }
        if f.starts(with: p) { return true }
        // The same stretch of the final, with room for a few inserted characters.
        let window = Array(f.prefix(p.count + max(2, p.count / 5)))
        var previous = [Int](repeating: 0, count: window.count + 1)
        for a in p {
            var current = [Int](repeating: 0, count: window.count + 1)
            for (j, b) in window.enumerated() {
                current[j + 1] = a == b ? previous[j] + 1 : max(previous[j + 1], current[j])
            }
            previous = current
        }
        let common = previous[window.count]
        // Short previews must reappear whole; longer ones may differ in a fifth of their characters.
        return p.count < 6 ? common == p.count : Double(common) >= 0.8 * Double(p.count)
    }

    /// The rest of `preview` when `final` settles only its beginning: Apple's recognizer may
    /// finalize the first part of a long preview and keep revising the remainder. Nil when the
    /// final is not the preview's opening, or leaves nothing of it.
    nonisolated static func remainder(of preview: String, after final: String) -> String? {
        let consumed = normalized(final).count, total = normalized(preview).count
        guard consumed > 0, total > consumed, settles(final, into: preview) else { return nil }
        var seen = 0, index = preview.startIndex
        while index < preview.endIndex, seen < consumed {
            if preview[index].isLetter || preview[index].isNumber { seen += 1 }
            index = preview.index(after: index)
        }
        let tail = preview[index...].drop { $0.isWhitespace || $0.isPunctuation }
        return normalized(String(tail)).isEmpty ? nil : String(tail)
    }
    /// Joins recognized pieces of one line; Latin words keep a space between them.
    nonisolated static func joined(_ head: String, _ tail: String) -> String {
        guard let last = head.last, let first = tail.first else { return head + tail }
        let latin = { (c: Character) in c.isASCII && (c.isLetter || c.isNumber || c.isPunctuation) }
        return latin(last) && latin(first) && !last.isWhitespace && !first.isWhitespace ? head + " " + tail : head + tail
    }

    /// Recent transcript (speaker-labelled) for suggestion requests.
    func recentContext(now: Date = Date()) -> String {
        let cutoff = now.addingTimeInterval(-Config.suggestionContextWindow)
        let recent = lines.filter { $0.at >= cutoff }
        let chosen = recent.isEmpty ? Array(lines.suffix(4)) : recent
        return chosen.map { "\($0.speaker.rawValue): \($0.content)" }.joined(separator: "\n")
    }

    private var lastFragmentEnd: [Speaker: Int] = [:]
    private var fragmentsByLine: [UUID: [TranscriptFragment]] = [:]
    private var fragmentLine: [String: UUID] = [:]
    private var latestRevisionByID: [String: TranscriptFragment] = [:]
    private var lineIndexByID: [UUID: Int] = [:]

    private func lineIndex(for id: UUID) -> Int? {
        if let index = lineIndexByID[id], index < archivedLines.count, archivedLines[index].id == id {
            return index
        }
        return archivedLines.lastIndex(where: { $0.id == id })
    }

    func ingest(_ fragment: TranscriptFragment) {
        if latestRevisionByID[fragment.id] != fragment {
            latestRevisionByID[fragment.id] = fragment
            fragmentRevisions.append(fragment)
        }
        defer { lines = Array(archivedLines.suffix(Config.transcriptLineLimit)) }
        if let lineID = fragmentLine[fragment.id], let index = lineIndex(for: lineID),
           var parts = fragmentsByLine[lineID], let part = parts.firstIndex(where: { $0.id == fragment.id }) {
            parts[part] = fragment; fragmentsByLine[lineID] = parts
            let old = archivedLines[index]
            archivedLines[index] = TranscriptLine(id: old.id, speaker: old.speaker, at: old.at, content: parts.map(\.text).joined())
            return
        }
        if fragment.speaker == .you, let saved = protectedPreview {
            protectedPreview = nil
            let final = fragment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if fragment.receivedAt.timeIntervalSince(saved.at) < 12, !final.isEmpty, let index = lineIndex(for: saved.id) {
                let line = archivedLines[index]
                let continuing = !saved.settled.isEmpty
                func bind(_ content: String) {
                    archivedLines[index] = TranscriptLine(id: line.id, speaker: .you, at: line.at, content: content)
                    fragmentsByLine[line.id] = continuing ? (fragmentsByLine[line.id] ?? []) + [fragment] : [fragment]
                    fragmentLine[fragment.id] = line.id
                    lastFragmentEnd[.you] = fragment.endMS
                }
                if Self.settles(saved.text, into: final) {
                    bind(Self.joined(saved.settled, final))
                    return
                }
                // Only the beginning was finalized: show it with the rest of the preview, and let
                // the next final settle that rest on this same line instead of starting a new one.
                if let rest = Self.remainder(of: saved.text, after: final) {
                    let settled = Self.joined(saved.settled, final)
                    bind(Self.joined(settled, rest))
                    protectedPreview = (line.id, rest, fragment.receivedAt, settled)
                    return
                }
                // The recognizer rewrote the rest. Still the same utterance when it follows the
                // confirmed part within the usual 1600 ms, even if a far-end line was committed
                // after this one meanwhile: replace the stale rest on the original line.
                if continuing, let end = lastFragmentEnd[.you], fragment.startMS >= end, fragment.startMS - end < 1600 {
                    bind(Self.joined(saved.settled, final))
                    return
                }
            }
            // Not continued on this line: drop the provisional rest, so the final below is not
            // shown next to a stale copy of it.
            retireUnconfirmedRest(saved)
        }
        if let last = archivedLines.last, last.speaker == fragment.speaker,
           let end = lastFragmentEnd[fragment.speaker], fragment.startMS >= end,
           fragment.startMS - end < 1600, last.content.count < 1800 {
            archivedLines[archivedLines.count - 1] = TranscriptLine(id: last.id, speaker: last.speaker, at: last.at, content: last.content + fragment.text)
        } else {
            let entry = TranscriptLine(speaker: fragment.speaker, at: fragment.receivedAt, content: fragment.text)
            lineIndexByID[entry.id] = archivedLines.count
            archivedLines.append(entry)
        }
        if let id = archivedLines.last?.id {
            fragmentsByLine[id, default: []].append(fragment); fragmentLine[fragment.id] = id
        }
        lastFragmentEnd[fragment.speaker] = fragment.endMS
    }

    func clear() {
        protectedPreview = nil
        fragmentsByLine = [:]; fragmentLine = [:]
        latestRevisionByID = [:]; lineIndexByID = [:]
        lastFragmentEnd = [:]
        archivedLines = []; fragmentRevisions = []
        lines = []
        partialThem = ""
        partialYou = ""
    }
}
