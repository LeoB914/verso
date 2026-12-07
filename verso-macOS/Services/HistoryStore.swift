import CryptoKit
import Foundation

/// A file that could not be included in a snapshot.
nonisolated struct SnapshotWarning: Codable, Identifiable, Hashable {
    var path: String
    var message: String
    var id: String { path + "|" + message }
}

/// A snapshot of all text files in a project.
nonisolated struct Snapshot: Codable, Identifiable, Hashable {
    var id: String
    /// Milliseconds since 1970.
    var timestamp: Double
    /// relPath → blob hash
    var files: [String: String]
    var images: [String: String]?
    /// Original encoding/line endings, so a restored file keeps its bytes.
    var formats: [String: TextFormat]?
    var warnings: [SnapshotWarning]?
    var label: String?
    var reason: String

    var date: Date { Date(timeIntervalSince1970: timestamp / 1000) }
}

nonisolated struct SnapshotResult {
    var snapshot: Snapshot?
    var warnings: [SnapshotWarning] = []
    var error: String?
    var succeeded: Bool { snapshot != nil && error == nil }
    func preserves(_ paths: Set<String>) -> Bool {
        !warnings.contains { paths.contains($0.path) }
    }
}

nonisolated struct RestoreResult {
    var restored: [String] = []
    var failures: [String: String] = [:]
    var warnings: [SnapshotWarning] = []
    var error: String?
    var succeeded: Bool { error == nil && failures.isEmpty }
}

/// Snapshot history, independent of Git: `history/<projectId>/index.json` plus
/// gzip blobs addressed by sha256.
nonisolated enum HistoryStore {
    static let autoReason = "Auto snapshot"
    private static let textExtensions = FileKind.textExtensions
    private static let imageExtensions = FileKind.imageExtensions
    private static let lock = NSLock()
    /// "path|size|modification date" → blob hash of images already stored, so a snapshot
    /// does not read, encode and hash every unchanged image again (guarded by `lock`).
    private static var imageDigests: [String: String] = [:]

    static func projectId(_ root: String) -> String {
        let digest = SHA256.hash(data: Data(root.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    static func directory(_ root: String) -> URL {
        AppPaths.historyDirectory.appendingPathComponent(projectId(root), isDirectory: true)
    }

    private static func blobs(_ root: String) -> URL { directory(root).appendingPathComponent("blobs", isDirectory: true) }
    private static func indexURL(_ root: String) -> URL { directory(root).appendingPathComponent("index.json") }

    static func list(_ root: String) -> [Snapshot] {
        guard let data = try? Data(contentsOf: indexURL(root)) else { return [] }
        return (try? JSONDecoder().decode([Snapshot].self, from: data)) ?? []
    }

    private static func writeIndex(_ root: String, _ snapshots: [Snapshot]) throws {
        try FileManager.default.createDirectory(at: directory(root), withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshots).write(to: indexURL(root), options: .atomic)
    }

    static func hash(_ content: String) -> String {
        SHA256.hash(data: Data(content.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func storeBlob(_ root: String, _ content: String) throws -> String {
        let digest = hash(content)
        let url = blobs(root).appendingPathComponent(digest + ".gz")
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: blobs(root), withIntermediateDirectories: true)
            try Gzip.compress(Data(content.utf8)).write(to: url, options: .atomic)
        }
        return digest
    }

    private static func readBlobData(_ root: String, _ hash: String) -> Data? {
        guard let data = try? Data(contentsOf: blobs(root).appendingPathComponent(hash + ".gz")) else { return nil }
        return Gzip.decompress(data)
    }

    static func readBlob(_ root: String, _ hash: String) -> String? {
        guard let raw = readBlobData(root, hash) else { return nil }
        return String(bytes: raw, encoding: .utf8)
    }

    private static func isImage(_ relPath: String) -> Bool {
        imageExtensions.contains((relPath as NSString).pathExtension.lowercased())
    }

    /// Files that belong to a project snapshot. Hidden build/VCS folders stay out,
    /// while the project config and common dotfiles are included explicitly.
    private static func trackedFiles(root: URL) -> [String] {
        var files = ProjectFiles.collectFiles(root: root) { name in
            let ext = (name as NSString).pathExtension.lowercased()
            return textExtensions.contains(ext) || imageExtensions.contains(ext) || name == "latexmkrc"
        }
        for extra in [".verso/project.json", ".latexmkrc", ".gitignore"] {
            guard !files.contains(extra),
                  let url = ProjectFiles.resolve(root: root, extra),
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            files.append(extra)
        }
        return files.sorted()
    }

    /// Create a snapshot. `overrides` carries unsaved editor content (relPath → text).
    @discardableResult
    static func create(root: URL, reason: String, label: String? = nil,
                       overrides: [String: String] = [:],
                       formatOverrides: [String: TextFormat] = [:]) -> Snapshot? {
        createResult(root: root, reason: reason, label: label,
                     overrides: overrides, formatOverrides: formatOverrides).snapshot
    }

    /// Create a snapshot and report skipped files or a failed write instead of
    /// returning a snapshot that only looks complete.
    static func createResult(root: URL, reason: String, label: String? = nil,
                             overrides: [String: String] = [:],
                             formatOverrides: [String: TextFormat] = [:],
                             allowEmpty: Bool = false) -> SnapshotResult {
        lock.lock()
        defer { lock.unlock() }
        let key = ProjectRegistry.canonicalPath(root.path)
        var warnings: [SnapshotWarning] = []
        var files: [String: String] = [:]
        var formats: [String: TextFormat] = [:]
        var imagePaths: [String] = []

        for rel in trackedFiles(root: root) {
            guard let url = ProjectFiles.resolve(root: root, rel) else { continue }
            if isImage(rel) { imagePaths.append(rel); continue }
            do {
                let file = try ProjectFiles.readText(url)
                guard file.text.utf16.count <= 2_000_000 else {
                    warnings.append(SnapshotWarning(path: rel, message: "Skipped: more than 2,000,000 characters"))
                    continue
                }
                files[rel] = file.text
                formats[rel] = file.format
            } catch {
                warnings.append(SnapshotWarning(path: rel, message: "Skipped: \(error.localizedDescription)"))
            }
        }
        for (rel, content) in overrides {
            guard ProjectFiles.resolve(root: root, rel) != nil else {
                return SnapshotResult(snapshot: nil, warnings: warnings,
                                      error: "Could not preserve \(rel): the path is outside the project.")
            }
            files[rel] = content
            if let format = formatOverrides[rel] {
                formats[rel] = format
            } else if formats[rel] == nil, let url = ProjectFiles.resolve(root: root, rel),
                      let format = try? ProjectFiles.readText(url).format {
                formats[rel] = format
            }
        }

        var stored: [String: String] = [:]
        for (rel, content) in files {
            do { stored[rel] = try storeBlob(key, content) }
            catch { return SnapshotResult(snapshot: nil, warnings: warnings, error: "Could not store \(rel): \(error.localizedDescription)") }
        }
        var storedImages: [String: String] = [:]
        for rel in imagePaths {
            guard let url = ProjectFiles.resolve(root: root, rel) else { continue }
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                let size = attributes[.size] as? Int ?? 0
                guard size <= 10_000_000 else {
                    warnings.append(SnapshotWarning(path: rel, message: "Skipped: image is larger than 10 MB"))
                    continue
                }
                guard let fileStamp = ProjectFiles.fileStamp(for: url) else { continue }
                let stamp = url.path + "|" + fileStamp
                if let digest = imageDigests[stamp],
                   FileManager.default.fileExists(atPath: blobs(key).appendingPathComponent(digest + ".gz").path) {
                    storedImages[rel] = digest
                    continue
                }
                let data = try Data(contentsOf: url)
                let digest = try storeBlob(key, data.base64EncodedString())
                imageDigests[stamp] = digest
                storedImages[rel] = digest
            } catch {
                warnings.append(SnapshotWarning(path: rel, message: "Skipped: \(error.localizedDescription)"))
            }
        }

        guard !stored.isEmpty || !storedImages.isEmpty else {
            return allowEmpty
                ? SnapshotResult(snapshot: nil, warnings: warnings, error: nil)
                : SnapshotResult(snapshot: nil, warnings: warnings, error: "No project files could be read.")
        }
        var snapshots = list(key)
        // Periodic, on-open and after-compile snapshots only record actual changes.
        if [autoReason, "Opened project", "Compiled"].contains(reason), label == nil, let latest = snapshots.last,
           latest.files == stored, (latest.images ?? [:]) == storedImages, latest.formats == formats {
            return SnapshotResult(snapshot: latest, warnings: warnings, error: nil)
        }
        let now = Date().timeIntervalSince1970 * 1000
        let id = String(Int(now), radix: 36) + "-" + String(format: "%06x", Int.random(in: 0..<0xFFFFFF))
        let snapshot = Snapshot(id: id, timestamp: now, files: stored, images: storedImages,
                                formats: formats, warnings: warnings.isEmpty ? nil : warnings,
                                label: label, reason: reason)
        snapshots.append(snapshot)
        do {
            try writeIndex(key, snapshots)
        } catch {
            return SnapshotResult(snapshot: nil, warnings: warnings,
                                  error: "Could not write the snapshot index: \(error.localizedDescription)")
        }
        return SnapshotResult(snapshot: snapshot, warnings: warnings, error: nil)
    }

    static func contents(root: URL, snapshot: Snapshot) -> [String: String] {
        contentsResult(root: root, snapshot: snapshot).contents
    }

    static func contentsResult(root: URL, snapshot: Snapshot) -> (contents: [String: String], failures: [String: String]) {
        let key = ProjectRegistry.canonicalPath(root.path)
        var result: [String: String] = [:]
        var failures: [String: String] = [:]
        for (rel, hash) in snapshot.files {
            if let content = readBlob(key, hash) { result[rel] = content }
            else { failures[rel] = "Snapshot data is missing or corrupt." }
        }
        return (result, failures)
    }

    /// Restore files from a snapshot (all when `only` is nil). The current state is
    /// snapshotted first. A whole-project restore also moves tracked files that did
    /// not exist in the snapshot to the Trash.
    @discardableResult
    static func restore(root: URL, snapshot: Snapshot, only: String? = nil,
                        overrides: [String: String] = [:],
                        formatOverrides: [String: TextFormat] = [:]) -> [String] {
        restoreResult(root: root, snapshot: snapshot, only: only,
                      overrides: overrides, formatOverrides: formatOverrides).restored
    }

    static func restoreResult(root: URL, snapshot: Snapshot, only: String? = nil,
                              overrides: [String: String] = [:],
                              formatOverrides: [String: TextFormat] = [:]) -> RestoreResult {
        let key = ProjectRegistry.canonicalPath(root.path)
        let (contents, contentFailures) = contentsResult(root: root, snapshot: snapshot)
        guard contentFailures.isEmpty else {
            return RestoreResult(restored: [], failures: contentFailures, warnings: [],
                                 error: "The snapshot is incomplete. No files were changed.")
        }
        var imageContents: [String: Data] = [:]
        for (rel, hash) in snapshot.images ?? [:] where only == nil || only == rel {
            guard let encoded = readBlob(key, hash), let data = Data(base64Encoded: encoded) else {
                return RestoreResult(restored: [], failures: [rel: "Snapshot data is missing or corrupt."],
                                     warnings: [], error: "The snapshot is incomplete. No files were changed.")
            }
            imageContents[rel] = data
        }
        if let only, contents[only] == nil, imageContents[only] == nil {
            return RestoreResult(restored: [], failures: [only: "Not present in this snapshot."],
                                 warnings: [], error: "The selected file is not in this snapshot.")
        }

        let backup = createResult(root: root, reason: "Before restore", overrides: overrides,
                                  formatOverrides: formatOverrides, allowEmpty: true)
        guard backup.error == nil else {
            return RestoreResult(restored: [], failures: [:], warnings: backup.warnings,
                                 error: "Could not save the current state first: \(backup.error ?? "unknown error"). No files were changed.")
        }
        let affected: Set<String>
        if let only {
            affected = [only]
        } else {
            affected = Set(trackedFiles(root: root)).union(contents.keys).union(imageContents.keys)
        }
        let blockingWarnings = backup.warnings.filter { affected.contains($0.path) }
        guard blockingWarnings.isEmpty else {
            let names = blockingWarnings.map(\.path).sorted().joined(separator: ", ")
            return RestoreResult(restored: [], failures: [:], warnings: backup.warnings,
                                 error: "The safety snapshot could not include: \(names). No files were changed.")
        }

        var restored: [String] = []
        var failures: [String: String] = [:]
        for (rel, content) in contents where only == nil || only == rel {
            guard let url = ProjectFiles.resolve(root: root, rel) else {
                failures[rel] = "Path is outside the project."
                continue
            }
            do {
                let existing = try? ProjectFiles.readText(url)
                if existing?.text == content { continue }
                let format = snapshot.formats?[rel] ?? existing?.format ?? TextFormat()
                _ = try ProjectFiles.writeText(content, to: url, format: format)
                restored.append(rel)
            } catch {
                failures[rel] = error.localizedDescription
            }
        }
        for (rel, data) in imageContents {
            guard let url = ProjectFiles.resolve(root: root, rel) else {
                failures[rel] = "Path is outside the project."
                continue
            }
            do {
                if let existing = try? Data(contentsOf: url), existing == data { continue }
                try data.write(to: url, options: .atomic)
                restored.append(rel)
            } catch {
                failures[rel] = error.localizedDescription
            }
        }

        if only == nil {
            let keep = Set(contents.keys).union(imageContents.keys)
            let unpreserved = Set(backup.warnings.map(\.path))
            // Snapshots written by older versions did not record images or project
            // config. Do not treat those untracked files as deletions.
            let legacy = snapshot.formats == nil && snapshot.images == nil
            for rel in trackedFiles(root: root) where !keep.contains(rel) {
                if legacy && (isImage(rel) || rel.hasPrefix(".verso/")
                              || rel == ".latexmkrc" || rel == ".gitignore") { continue }
                guard !unpreserved.contains(rel) else {
                    failures[rel] = "Not removed: the safety snapshot could not include this file."
                    continue
                }
                guard let url = ProjectFiles.resolve(root: root, rel) else { continue }
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    restored.append(rel)
                } catch {
                    failures[rel] = error.localizedDescription
                }
            }
        }
        return RestoreResult(restored: restored, failures: failures, warnings: backup.warnings, error: nil)
    }

    /// Retention: keep labelled snapshots, everything from the last 7 days, then one per day for 90 days.
    static func prune(root: URL) {
        lock.lock()
        defer { lock.unlock() }
        let key = ProjectRegistry.canonicalPath(root.path)
        let snapshots = list(key)
        let now = Date().timeIntervalSince1970 * 1000
        let day = 86_400_000.0
        var keep: [Snapshot] = []
        var lastPerDay: [String: Snapshot] = [:]
        let formatter = ISO8601DateFormatter()
        for snapshot in snapshots {
            let age = (now - snapshot.timestamp) / day
            if snapshot.label != nil || age <= 7 { keep.append(snapshot); continue }
            if age <= 97 {
                let dayKey = String(formatter.string(from: snapshot.date).prefix(10))
                if let previous = lastPerDay[dayKey], previous.timestamp >= snapshot.timestamp { continue }
                lastPerDay[dayKey] = snapshot
            }
        }
        keep.append(contentsOf: lastPerDay.values)
        keep.sort { $0.timestamp < $1.timestamp }
        guard keep.count < snapshots.count else { return }
        try? writeIndex(key, keep)
        var referenced = Set<String>()
        for snapshot in keep {
            referenced.formUnion(snapshot.files.values)
            referenced.formUnion((snapshot.images ?? [:]).values)
        }
        for blob in (try? FileManager.default.contentsOfDirectory(atPath: blobs(key).path)) ?? [] {
            if !referenced.contains(blob.replacingOccurrences(of: ".gz", with: "")) {
                try? FileManager.default.removeItem(at: blobs(key).appendingPathComponent(blob))
            }
        }
    }

    /// History follows a project when its folder is renamed or located again.
    static func moveHistory(from oldPath: String, to newPath: String) {
        let from = directory(oldPath), to = directory(newPath)
        guard from != to, FileManager.default.fileExists(atPath: from.path),
              !FileManager.default.fileExists(atPath: to.path) else { return }
        try? FileManager.default.moveItem(at: from, to: to)
    }
}

/// Minimal gzip (RFC 1952) wrapper around the system DEFLATE implementation.
nonisolated enum Gzip {
    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data { crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }

    static func compress(_ data: Data) throws -> Data {
        let deflated = try (data as NSData).compressed(using: .zlib) as Data
        var out = Data([0x1F, 0x8B, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0x03])
        out.append(deflated)
        var crc = crc32(data).littleEndian
        var size = UInt32(truncatingIfNeeded: data.count).littleEndian
        out.append(Data(bytes: &crc, count: 4))
        out.append(Data(bytes: &size, count: 4))
        return out
    }

    static func decompress(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var index = 10
        if flags & 0x04 != 0 {
            guard index + 2 <= bytes.count else { return nil }
            index += 2 + Int(bytes[index]) | (Int(bytes[index + 1]) << 8)
        }
        if flags & 0x08 != 0 { while index < bytes.count && bytes[index] != 0 { index += 1 }; index += 1 }
        if flags & 0x10 != 0 { while index < bytes.count && bytes[index] != 0 { index += 1 }; index += 1 }
        if flags & 0x02 != 0 { index += 2 }
        guard index < bytes.count - 8 else { return nil }
        let body = Data(bytes[index..<(bytes.count - 8)])
        guard let raw = try? (body as NSData).decompressed(using: .zlib) as Data else { return nil }
        let trailer = Array(bytes[(bytes.count - 8)...])
        let expectedCRC = UInt32(trailer[0]) | UInt32(trailer[1]) << 8 | UInt32(trailer[2]) << 16 | UInt32(trailer[3]) << 24
        let expectedSize = UInt32(trailer[4]) | UInt32(trailer[5]) << 8 | UInt32(trailer[6]) << 16 | UInt32(trailer[7]) << 24
        guard crc32(raw) == expectedCRC,
              UInt32(truncatingIfNeeded: raw.count) == expectedSize else { return nil }
        return raw
    }
}