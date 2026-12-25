import Foundation

/// Finds the sound of an adaptive stream, to play it without fetching the picture.
public enum HLSMaster {
    /// The best audio playlist named by a master playlist, or nil when sound comes with the video.
    public static func audio(in text: String, base: URL) -> URL? {
        var renditions: [(group: String, isDefault: Bool, uri: String)] = []
        var best: (group: String, bandwidth: Int)?
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("#EXT-X-MEDIA:") {
                let values = attributes(line)
                guard values["TYPE"] == "AUDIO", let uri = values["URI"] else { continue }
                renditions.append((values["GROUP-ID"] ?? "", values["DEFAULT"] == "YES", uri))
            } else if line.hasPrefix("#EXT-X-STREAM-INF:") {
                let values = attributes(line)
                guard let group = values["AUDIO"] else { continue }
                // AAC-LC over HE-AAC, which is for the slowest connections; then the richest.
                let isLC = values["CODECS"]?.contains("mp4a.40.2") == true
                let bandwidth = (Int(values["BANDWIDTH"] ?? "") ?? 0) + (isLC ? 1 << 40 : 0)
                if bandwidth > best?.bandwidth ?? -1 { best = (group, bandwidth) }
            }
        }
        let group = renditions.filter { $0.group == best?.group }
        let chosen = group.first(where: \.isDefault) ?? group.first ?? renditions.last
        return chosen.flatMap { URL(string: $0.uri, relativeTo: base)?.absoluteURL }
    }

    /// `NAME=value,OTHER="quoted, with a comma"`
    private static func attributes(_ line: Substring) -> [String: String] {
        var result: [String: String] = [:]
        var rest = line[line.index(after: line.firstIndex(of: ":")!)...]
        while let equals = rest.firstIndex(of: "=") {
            let name = String(rest[..<equals])
            rest = rest[rest.index(after: equals)...]
            let isQuoted = rest.first == "\""
            if isQuoted { rest = rest.dropFirst() }
            let end = rest.firstIndex(of: isQuoted ? "\"" : ",") ?? rest.endIndex
            result[name] = String(rest[..<end])
            rest = rest[end...]
            if isQuoted { rest = rest.dropFirst() }
            if rest.first == "," { rest = rest.dropFirst() }
        }
        return result
    }
}
