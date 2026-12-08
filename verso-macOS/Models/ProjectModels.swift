import Foundation

/// Locations of app data (`~/Library/Application Support/Verso`).
nonisolated enum AppPaths {
    /// Tests (and the app instance hosting them) get throwaway folders instead of the user's data.
    static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    private static let base = isTesting
        ? FileManager.default.temporaryDirectory.appendingPathComponent("verso-tests-\(UUID().uuidString)", isDirectory: true)
        : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]

    static var supportDirectory: URL {
        let dir = base.appendingPathComponent("Verso", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var registryFile: URL { supportDirectory.appendingPathComponent("projects.json") }
    /// Settings file of Verso 1.0 (Electron), read once to take over its project list.
    static var legacyConfigFile: URL { supportDirectory.appendingPathComponent("config.json") }
    /// Written after the one-time 1.0 project-list import, so removed projects stay removed.
    static var legacyMigrationMarker: URL { supportDirectory.appendingPathComponent(".legacy-projects-imported") }
    static var userTemplatesDirectory: URL { supportDirectory.appendingPathComponent("templates", isDirectory: true) }
    static var historyDirectory: URL { supportDirectory.appendingPathComponent("history", isDirectory: true) }
}

/// Per-project configuration, stored in `<project>/.verso/project.json`.
struct ProjectConfig: Codable, Equatable {
    var mainFile: String = ""
    var compiler: Compiler = .pdflatex
    var shellEscape: Bool = false
    var spellLanguage: String = "en"
    var autoCompile: Bool = false
    var spellEnabled: Bool = true
    /// Set once the settings of Verso 1.0 were merged, so a later default value is not overwritten again.
    var migratedFromOpenLeaf: Bool = false

    init() {}

    /// Field-by-field decoding: an invalid value falls back to its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mainFile = (try? c.decode(String.self, forKey: .mainFile)) ?? ""
        compiler = (try? c.decode(Compiler.self, forKey: .compiler)) ?? .pdflatex
        shellEscape = (try? c.decode(Bool.self, forKey: .shellEscape)) ?? false
        let language = (try? c.decode(String.self, forKey: .spellLanguage)) ?? "en"
        spellLanguage = ["en", "de"].contains(language) ? language : "en"
        autoCompile = (try? c.decode(Bool.self, forKey: .autoCompile)) ?? false
        spellEnabled = (try? c.decode(Bool.self, forKey: .spellEnabled)) ?? true
        migratedFromOpenLeaf = (try? c.decode(Bool.self, forKey: .migratedFromOpenLeaf)) ?? false
    }

    /// Folder for project settings and build output inside every project.
    nonisolated static let directoryName = ".verso"

    static func configURL(root: URL) -> URL {
        root.appendingPathComponent(directoryName).appendingPathComponent("project.json")
    }

    static func buildDirectory(root: URL) -> URL {
        root.appendingPathComponent(directoryName).appendingPathComponent("build", isDirectory: true)
    }

    static func read(root: URL) -> ProjectConfig? {
        let current = decode(configURL(root: root))
        if current?.migratedFromOpenLeaf == true { return current }
        // Verso 1.0 (Electron) kept the same settings in .openleaf/project.json.
        let legacyURL = root.appendingPathComponent(".openleaf").appendingPathComponent("project.json")
        guard let legacy = decode(legacyURL) else { return current }

        // A .verso/project.json written by 1.1.0 has no migration marker. Keep values the
        // user changed there, take the rest from the 1.0 config, and remember the merge.
        var merged = legacy
        merged.migratedFromOpenLeaf = true
        if let current {
            let defaults = ProjectConfig()
            let detectedMain = detectMainFile(root: root)
            if !current.mainFile.isEmpty, current.mainFile != detectedMain {
                merged.mainFile = current.mainFile
            }
            if current.compiler != defaults.compiler { merged.compiler = current.compiler }
            if current.shellEscape != defaults.shellEscape { merged.shellEscape = current.shellEscape }
            if current.spellLanguage != defaults.spellLanguage { merged.spellLanguage = current.spellLanguage }
            if current.autoCompile != defaults.autoCompile { merged.autoCompile = current.autoCompile }
            if current.spellEnabled != defaults.spellEnabled { merged.spellEnabled = current.spellEnabled }
        }
        return merged
    }

    private static func decode(_ url: URL) -> ProjectConfig? {
        guard var data = try? Data(contentsOf: url) else { return nil }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { data.removeFirst(3) }
        return try? JSONDecoder().decode(ProjectConfig.self, from: data)
    }

    func write(root: URL) throws {
        let url = Self.configURL(root: root)
        try FileManager.default.createDirectory(at: Self.buildDirectory(root: root), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(self)
        data.append(0x0A)
        try data.write(to: url, options: .atomic)
    }

    /// Engine hinted by `% !TEX program` or by packages that require a Unicode engine.
    static func detectCompiler(root: URL, mainFile: String) -> Compiler? {
        guard !mainFile.isEmpty, let url = ProjectFiles.resolve(root: root, mainFile),
              let text = (try? String(contentsOf: url, encoding: .utf8))
                ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else { return nil }
        if let directive = text.range(of: #"% *!TEX (?:program|TS-program)\s*=\s*(xelatex|lualatex|pdflatex)"#,
                                      options: [.regularExpression, .caseInsensitive]) {
            let value = text[directive].lowercased()
            if value.contains("xelatex") { return .xelatex }
            if value.contains("lualatex") { return .lualatex }
            return .pdflatex
        }
        if text.range(of: #"\\usepackage(?:\[[^\]]*\])?\{(?:luacode|luatextra|luaotfload)\}"#,
                      options: .regularExpression) != nil { return .lualatex }
        if text.range(of: #"\\usepackage(?:\[[^\]]*\])?\{(?:fontspec|unicode-math)\}"#,
                      options: .regularExpression) != nil { return .xelatex }
        return nil
    }

    /// Pick the main `.tex` file: `main.tex`, then a file with `\documentclass`, then any `.tex`.
    static func detectMainFile(root: URL) -> String {
        let texFiles = ProjectFiles.collectFiles(root: root, maxDepth: 8) { $0.lowercased().hasSuffix(".tex") }
            .sorted { a, b in
                let da = a.split(separator: "/").count, db = b.split(separator: "/").count
                return da != db ? da < db : a.localizedStandardCompare(b) == .orderedAscending
            }
        if let main = texFiles.first(where: { ($0 as NSString).lastPathComponent.lowercased() == "main.tex" }) {
            return main
        }
        for file in texFiles {
            guard let url = ProjectFiles.resolve(root: root, file),
                  let content = try? String(contentsOf: url, encoding: .utf8) else { continue }
            if content.range(of: #"\\documentclass\s*[\[{]"#, options: .regularExpression) != nil {
                return file
            }
        }
        return texFiles.first ?? ""
    }
}

/// A known project shown on the dashboard.
struct RegistryEntry: Codable, Identifiable, Equatable {
    var path: String
    var name: String
    /// Milliseconds since 1970.
    var lastOpened: Double
    var tags: [String]
    var uiState: ProjectUIState?
    /// Set when the folder was discovered in the default project folder but never opened.
    var addedAt: Double? = nil

    var id: String { path }
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
    var lastOpenedDate: Date { Date(timeIntervalSince1970: lastOpened / 1000) }
    var activityDate: Date? {
        if lastOpened > 0 { return lastOpenedDate }
        return addedAt.map { Date(timeIntervalSince1970: $0 / 1000) }
    }
    var sortDate: Double { lastOpened > 0 ? lastOpened : (addedAt ?? 0) }
}

/// Layout and open tabs, persisted per project.
struct ProjectUIState: Codable, Equatable {
    var openTabs: [String]?
    var activeTab: String?
    var cursorLocation: Int?
    var sidebarVisible: Bool?
    var pdfVisible: Bool?
    var problemsVisible: Bool?
}

/// Project registry persisted as JSON in Application Support.
@Observable
final class ProjectRegistry {
    static let shared = ProjectRegistry()

    private(set) var entries: [RegistryEntry] = []
    /// Paths the user removed from the list; auto-discovery must not add them again.
    private var ignoredPaths: Set<String> = []

    private let registryFile: URL
    private let legacyConfigFile: URL
    private let migrationMarker: URL
    private var ignoredFile: URL { URL(fileURLWithPath: registryFile.path + ".ignored") }

    private init() {
        registryFile = AppPaths.registryFile
        legacyConfigFile = AppPaths.legacyConfigFile
        migrationMarker = AppPaths.legacyMigrationMarker
        load()
    }

    /// Isolated registry for tests.
    init(registryFile: URL, legacyConfigFile: URL, migrationMarker: URL) {
        self.registryFile = registryFile
        self.legacyConfigFile = legacyConfigFile
        self.migrationMarker = migrationMarker
        load()
    }

    func load() {
        let data = try? Data(contentsOf: registryFile)
        entries = data.flatMap { try? JSONDecoder().decode([RegistryEntry].self, from: $0) }.map(dedupe) ?? []
        ignoredPaths = ((try? Data(contentsOf: ignoredFile))
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) })
            .map(Set.init) ?? []
        entries.removeAll { ignoredPaths.contains($0.path) }
        guard !FileManager.default.fileExists(atPath: migrationMarker.path) else { return }

        // First start after updating from 1.0: merge its project list once. The marker keeps
        // projects removed later from coming back on the next start.
        let legacy = Self.legacyEntries(configFile: legacyConfigFile)
        if !legacy.isEmpty {
            entries = dedupe(entries + legacy)
            if persist() { try? Data().write(to: migrationMarker) }
        }
    }

    /// Projects from the `projects` key of Verso 1.0's `config.json` (its pane layout is dropped).
    static func legacyEntries(configFile: URL) -> [RegistryEntry] {
        struct Legacy: Decodable {
            struct Project: Decodable { var path: String; var name: String?; var lastOpened: Double?; var tags: [String]? }
            var projects: [Project]
        }
        guard let data = try? Data(contentsOf: configFile),
              let legacy = try? JSONDecoder().decode(Legacy.self, from: data) else { return [] }
        return legacy.projects.map {
            RegistryEntry(path: $0.path, name: $0.name ?? ($0.path as NSString).lastPathComponent,
                          lastOpened: $0.lastOpened ?? 0, tags: $0.tags ?? [], uiState: nil)
        }
    }

    @discardableResult
    private func persist() -> Bool {
        guard let data = try? JSONEncoder().encode(entries) else { return false }
        do {
            try data.write(to: registryFile, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func persistIgnored() {
        if let data = try? JSONEncoder().encode(ignoredPaths.sorted()) {
            try? data.write(to: ignoredFile, options: .atomic)
        }
    }

    /// Add project folders that appeared in the default project folder.
    func discoverProjects(in directory: URL) async {
        let folders = await Task.detached(priority: .utility) {
            Self.discoverableProjectFolders(in: directory)
        }.value
        var known = Set(entries.map(\.path))
        let now = Date().timeIntervalSince1970 * 1000
        var added = false
        for url in folders {
            let path = Self.canonical(url.path)
            guard !ignoredPaths.contains(path), known.insert(path).inserted else { continue }
            entries.append(RegistryEntry(path: path, name: (path as NSString).lastPathComponent,
                                         lastOpened: 0, tags: [], uiState: nil, addedAt: now))
            added = true
        }
        if added { persist() }
    }

    /// Every visible subfolder of the project folder is a project: `Open Folder…` accepts
    /// any folder too, so an empty or not-yet-TeX folder belongs on the dashboard as well.
    nonisolated static func discoverableProjectFolders(in directory: URL) -> [URL] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                    options: [.skipsHiddenFiles]) else { return [] }
        return urls.filter { url in
            var isDirectory: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func canonical(_ path: String) -> String { canonicalPath(path) }

    nonisolated static func canonicalPath(_ path: String) -> String {
        var url = URL(fileURLWithPath: path).standardizedFileURL
        url.resolveSymlinksInPath()
        var result = url.path
        while result.count > 1 && result.hasSuffix("/") { result.removeLast() }
        return result
    }

    private func dedupe(_ list: [RegistryEntry]) -> [RegistryEntry] {
        var seen: [String: Int] = [:]
        var result: [RegistryEntry] = []
        for var entry in list {
            entry.path = Self.canonical(entry.path)
            if let index = seen[entry.path] {
                if entry.lastOpened > result[index].lastOpened { result[index].lastOpened = entry.lastOpened }
                result[index].tags = Array(Set(result[index].tags + entry.tags)).sorted()
            } else {
                seen[entry.path] = result.count
                result.append(entry)
            }
        }
        return result
    }

    func register(_ path: String) {
        let canonical = Self.canonical(path)
        let now = Date().timeIntervalSince1970 * 1000
        if let index = entries.firstIndex(where: { $0.path == canonical }) {
            entries[index].lastOpened = now
        } else {
            entries.append(RegistryEntry(path: canonical, name: (canonical as NSString).lastPathComponent,
                                         lastOpened: now, tags: [], uiState: nil))
        }
        if ignoredPaths.remove(canonical) != nil { persistIgnored() }
        persist()
    }

    func remove(_ path: String) {
        let canonical = Self.canonical(path)
        entries.removeAll { $0.path == canonical }
        ignoredPaths.insert(canonical)
        persist()
        persistIgnored()
    }

    func setTags(_ path: String, tags: [String]) {
        let canonical = Self.canonical(path)
        guard let index = entries.firstIndex(where: { $0.path == canonical }) else { return }
        entries[index].tags = tags
        persist()
    }

    func uiState(for path: String) -> ProjectUIState? {
        entries.first(where: { $0.path == Self.canonical(path) })?.uiState
    }

    func saveUIState(_ state: ProjectUIState, for path: String) {
        let canonical = Self.canonical(path)
        guard let index = entries.firstIndex(where: { $0.path == canonical }) else { return }
        guard entries[index].uiState != state else { return }
        entries[index].uiState = state
        persist()
    }

    /// Point an entry at a new folder location (rename, move, "Locate…").
    func move(from oldPath: String, to newPath: String) {
        let old = Self.canonical(oldPath), new = Self.canonical(newPath)
        if let index = entries.firstIndex(where: { $0.path == old }) {
            entries[index].path = new
            entries[index].name = (new as NSString).lastPathComponent
        } else {
            register(new)
        }
        entries = dedupe(entries)
        if ignoredPaths.remove(old) != nil {
            ignoredPaths.insert(new)
            persistIgnored()
        }
        persist()
        HistoryStore.moveHistory(from: old, to: new)
    }

    func renameFolder(_ path: String, to newName: String) throws -> String {
        guard !newName.isEmpty, !newName.contains("/"), !newName.hasPrefix(".") else {
            throw VersoError("\"\(newName)\" is not a valid folder name.")
        }
        let newPath = ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(newName)
        guard !FileManager.default.fileExists(atPath: newPath) else {
            throw VersoError("\"\(newName)\" already exists.")
        }
        try FileManager.default.moveItem(atPath: path, toPath: newPath)
        move(from: path, to: newPath)
        return newPath
    }

    func duplicate(_ path: String) throws -> String {
        let parent = (path as NSString).deletingLastPathComponent
        let base = (path as NSString).lastPathComponent
        var candidate = "\(base) copy"
        var index = 1
        while FileManager.default.fileExists(atPath: (parent as NSString).appendingPathComponent(candidate)) {
            index += 1
            candidate = "\(base) copy \(index)"
        }
        let newPath = (parent as NSString).appendingPathComponent(candidate)
        try ProjectFiles.copyProjectFolder(from: URL(fileURLWithPath: path), to: URL(fileURLWithPath: newPath))
        let tags = entries.first(where: { $0.path == Self.canonical(path) })?.tags ?? []
        register(newPath)
        setTags(newPath, tags: tags)
        return newPath
    }

    func trash(_ path: String) throws {
        let canonical = Self.canonical(path)
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
        remove(path)
        // The folder is gone; if it is restored from the Trash, auto-discovery may show it again.
        if ignoredPaths.remove(canonical) != nil { persistIgnored() }
    }
}

/// Template metadata (`template.json`).
struct TemplateInfo: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var description: String
    var mainFile: String
    var compiler: Compiler
    var builtIn: Bool = true
    var directory: URL?

    enum CodingKeys: String, CodingKey { case id, name, description, mainFile, compiler }

    /// A valid, readable folder name for the New Project dialog.
    var defaultProjectName: String {
        if id == "blank" { return "Untitled Project" }
        if id == "sample-project" { return "Welcome to Verso" }
        let cleaned = name.replacingOccurrences(of: #"[/\\:]"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Untitled Project" : cleaned
    }
}

enum Templates {
    static var builtInDirectory: URL? {
        Bundle.main.url(forResource: "Templates", withExtension: "bundle")
    }

    static func list() -> [TemplateInfo] {
        var result: [TemplateInfo] = []
        let sources: [(URL?, Bool)] = [(builtInDirectory, true), (AppPaths.userTemplatesDirectory, false)]
        for (dir, builtIn) in sources {
            guard let dir, let items = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { continue }
            for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard let data = try? Data(contentsOf: item.appendingPathComponent("template.json")),
                      var info = try? JSONDecoder().decode(TemplateInfo.self, from: data) else { continue }
                info.id = item.lastPathComponent
                info.builtIn = builtIn
                info.directory = item
                result.append(info)
            }
        }
        // Blank first, the sample project last — like the original dialog order.
        return result.sorted { a, b in
            func rank(_ t: TemplateInfo) -> Int { t.id == "blank" ? 0 : (t.id == "sample-project" ? 2 : 1) }
            return rank(a) != rank(b) ? rank(a) < rank(b) : (a.builtIn && !b.builtIn)
        }
    }

    /// Copy a template into `<parent>/<name>`; returns the new project folder.
    static func instantiate(_ template: TemplateInfo, name: String, parent: URL) throws -> URL {
        guard !name.isEmpty, !name.contains("/"), !name.contains("\\") else {
            throw VersoError("The name cannot contain / or \\.")
        }
        guard let source = template.directory else { throw VersoError("Template not found.") }
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let target = parent.appendingPathComponent(name, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: target.path) else {
            throw VersoError("A project named \"\(name)\" already exists.")
        }
        try FileManager.default.copyItem(at: source, to: target)
        try? FileManager.default.removeItem(at: target.appendingPathComponent("template.json"))
        if ProjectConfig.read(root: target) == nil {
            var config = ProjectConfig()
            config.mainFile = template.mainFile
            config.compiler = template.compiler
            try? config.write(root: target)
        }
        return target
    }

    /// Save a project as a reusable user template (without build output and Git data).
    static func saveProject(_ root: URL, asTemplateNamed name: String) throws {
        let id = name.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        guard !id.isEmpty else { throw VersoError("Please enter a template name.") }
        let target = AppPaths.userTemplatesDirectory.appendingPathComponent(id, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: target.path) else {
            throw VersoError("A template named \"\(name)\" already exists.")
        }
        try FileManager.default.createDirectory(at: AppPaths.userTemplatesDirectory, withIntermediateDirectories: true)
        try ProjectFiles.copyProjectFolder(from: root, to: target)
        let config = ProjectConfig.read(root: root) ?? ProjectConfig()
        let manifest: [String: String] = [
            "id": id, "name": name,
            "description": "User template from \(root.lastPathComponent)",
            "mainFile": config.mainFile.isEmpty ? "main.tex" : config.mainFile,
            "compiler": config.compiler.rawValue,
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: target.appendingPathComponent("template.json"))
    }

    static func deleteUserTemplate(_ template: TemplateInfo) throws {
        guard !template.builtIn, let dir = template.directory else { return }
        try FileManager.default.trashItem(at: dir, resultingItemURL: nil)
    }
}

nonisolated struct VersoError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
