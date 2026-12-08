import Foundation

nonisolated struct SearchResult: Identifiable {
    var relPath: String
    var line: Int
    var column: Int
    var length: Int
    var preview: String
    var id: String { "\(relPath):\(line):\(column)" }
}

nonisolated struct SearchOutcome {
    var results: [SearchResult] = []
    var skipped: [String] = []
    var truncated = false
}

nonisolated struct ReplaceOutcome {
    var changed: [String] = []
    var failures: [String: String] = [:]
    var replacements = 0
}

/// Project-wide search and replace. Pure file/regex work, safe to run off the main thread.
nonisolated enum ProjectSearch {
    static func search(root: URL, files: [String], openTexts: [String: String],
                       pattern: String, options: NSRegularExpression.Options,
                       limit: Int = 2000) -> SearchOutcome {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return SearchOutcome()
        }
        var outcome = SearchOutcome()
        for file in files {
            let text: String
            if let open = openTexts[file] {
                text = open
            } else if let url = ProjectFiles.resolve(root: root, file),
                      let disk = try? ProjectFiles.readText(url) {
                text = disk.text
            } else {
                outcome.skipped.append(file)
                continue
            }
            for (index, line) in text.components(separatedBy: "\n").enumerated() {
                let ns = line as NSString
                for match in regex.matches(in: line, range: NSRange(location: 0, length: ns.length)) where match.range.length > 0 {
                    let previewStart = max(0, match.range.location - 40)
                    let preview = ns.substring(from: previewStart)
                    outcome.results.append(SearchResult(
                        relPath: file, line: index + 1,
                        column: match.range.location - previewStart + 1,
                        length: match.range.length,
                        preview: String(preview.prefix(160))))
                    if outcome.results.count >= limit {
                        outcome.truncated = true
                        return outcome
                    }
                }
            }
        }
        return outcome
    }

    static func replace(root: URL, files: [String], pattern: String,
                        options: NSRegularExpression.Options, replacement: String,
                        useRegex: Bool) -> ReplaceOutcome {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return ReplaceOutcome(failures: Dictionary(uniqueKeysWithValues: files.map { ($0, "Invalid regular expression") }))
        }
        let template = useRegex ? replacement : NSRegularExpression.escapedTemplate(for: replacement)
        var outcome = ReplaceOutcome()
        for file in files {
            do {
                guard let url = ProjectFiles.resolve(root: root, file) else {
                    outcome.failures[file] = "Path is outside the project."
                    continue
                }
                let content = try ProjectFiles.readText(url)
                let range = NSRange(location: 0, length: (content.text as NSString).length)
                let count = regex.numberOfMatches(in: content.text, range: range)
                let replaced = regex.stringByReplacingMatches(in: content.text, range: range, withTemplate: template)
                guard replaced != content.text else { continue }
                _ = try ProjectFiles.writeText(replaced, to: url, format: content.format)
                outcome.changed.append(file)
                outcome.replacements += count
            } catch {
                outcome.failures[file] = error.localizedDescription
            }
        }
        return outcome
    }
}