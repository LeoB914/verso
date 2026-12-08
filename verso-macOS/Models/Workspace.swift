import AppKit
import Observation
import UniformTypeIdentifiers

/// An open file (tab).
@Observable
final class EditorDocument: Identifiable {
    var relPath: String
    let kind: FileKind
    var isDirty = false
    /// The file changed on disk while this tab had unsaved edits; saving is paused
    /// until the user keeps one version.
    var hasConflict = false
    /// The backing file disappeared or became unreadable outside Verso.
    var isMissing = false
    var fileError: String?

    @ObservationIgnored let storage = NSTextStorage()
    @ObservationIgnored let undoManager = UndoManager()
    @ObservationIgnored let highlighter = LatexHighlighter()
    @ObservationIgnored var savedText = ""
    @ObservationIgnored var format = TextFormat()
    @ObservationIgnored var selection = NSRange(location: 0, length: 0)
    /// Vertical scroll position of the editor (nil = never shown).
    @ObservationIgnored var scrollY: CGFloat?

    var id: String { relPath }
    var name: String { (relPath as NSString).lastPathComponent }
    var text: String { storage.string }

    init(relPath: String, kind: FileKind) {
        self.relPath = relPath
        self.kind = kind
        let ext = (relPath as NSString).pathExtension.lowercased()
        highlighter.enabled = ["tex", "ltx", "sty", "cls", "tikz", "bib", "dtx", "bbx", "cbx"].contains(ext)
        storage.delegate = highlighter
    }

    func load(text: String) {
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: text)
        storage.endEditing()
        highlighter.highlightAll(storage)
        savedText = text
        isDirty = false
        undoManager.removeAllActions()
    }

    /// Replace the content after an external change, keeping the cursor nearby.
    func reload(text: String) {
        guard !textEquals(text) else { return }
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: text)
        storage.endEditing()
        highlighter.highlightAll(storage)
        savedText = text
        isDirty = false
        hasConflict = false
        isMissing = false
        fileError = nil
        // Undo actions refer to the old text and must never run against reloaded content.
        undoManager.removeAllActions()
        selection = NSRange(location: min(selection.location, storage.length), length: 0)
    }

    func restyle() { highlighter.highlightAll(storage) }

    /// Whether the editor text equals `other`, including canonical Unicode equivalence.
    /// `NSString.compare` keeps the fast path without Swift `==`'s normalization cost.
    func textEquals(_ other: String) -> Bool { Self.same(storage.string, other) }

    nonisolated static func same(_ a: String, _ b: String) -> Bool {
        a.compare(b) == .orderedSame
    }
}

enum CompileState: Equatable {
    case idle
    case compiling
    case success(TimeInterval)
    case failed(String)
    case canceled

    var isCompiling: Bool { self == .compiling }
}

enum SaveOutcome: Equatable {
    case saved
    case conflict
    case missing
    case unreadable(String)
    case failed(String)
    case invalidPath

    var isUnresolved: Bool { self != .saved }
}

struct SaveAllResult {
    var outcomes: [String: SaveOutcome] = [:]
    var hasUnresolved: Bool { outcomes.values.contains(where: \.isUnresolved) }
    var unresolvedPaths: [String] { outcomes.filter { $0.value.isUnresolved }.map(\.key).sorted() }
}

enum SidebarTab: String, CaseIterable, Identifiable {
    case files, outline, search, git, references, symbols
    var id: String { rawValue }

    var title: String {
        switch self {
        case .files: "Files"
        case .outline: "Outline"
        case .search: "Search"
        case .git: "Git"
        case .references: "Refs"
        case .symbols: "Symbols"
        }
    }

    var symbol: String {
        switch self {
        case .files: "doc.text"
        case .outline: "list.bullet.indent"
        case .search: "magnifyingglass"
        case .git: "arrow.triangle.branch"
        case .references: "book"
        case .symbols: "sum"
        }
    }
}

nonisolated struct LabelInfo: Hashable {
    var key: String
    var file: String
    var line: Int
}

enum PaletteMode: String, Identifiable {
    case commands, files, sections
    var id: String { rawValue }
}

/// An open project: files, tabs, compile state, project index and UI state.
@Observable
final class Workspace {
    let root: URL
    var name: String
    var config: ProjectConfig
    var tree: FileNode
    var documents: [EditorDocument] = []
    var activePath: String?

    // Layout
    var sidebarVisible = true { didSet { persistUIState() } }
    var pdfVisible = true { didSet { persistUIState() } }
    var problemsVisible = false { didSet { persistUIState() } }
    var sidebarTab: SidebarTab = .files
    /// Outline sections whose subsections are hidden (`SectionNode.foldKeys(for:)`).
    var foldedSections: Set<String> = []

    // Compile
    var compileState: CompileState = .idle
    var logEntries: [LogEntry] = []
    var compileOutput = ""
    /// The last compile needed Biber, which is not installed.
    var biberMissing = false
    var pdfVersion = 0
    /// The visible PDF predates the current source or the last compile failed.
    var pdfIsStale = false
    /// Last snapshot problem; shown in the status bar until a snapshot succeeds.
    var historyWarning: String?
    var wordCount: TexcountResult?

    // Project index
    var outline: [SectionNode] = []
    var labels: [LabelInfo] = []
    var bibEntries: [BibEntry] = []
    var definitions: [DefinitionEntry] = []
    @ObservationIgnored var figureIncludes: [String: (file: String, line: Int)] = [:]
    @ObservationIgnored private let parseCache = FileParseCache()

    // Status / sheets
    var cursorLine = 1
    var cursorColumn = 1
    var palette: PaletteMode?
    var showHistory = false
    var showWordCount = false
    var showTableDialog = false
    var showCitePicker = false

    @ObservationIgnored weak var textView: LatexTextView?
    @ObservationIgnored let pdf = PDFController()
    @ObservationIgnored private var watcher: FileWatcher?
    @ObservationIgnored private var runner: CompileRunner?
    @ObservationIgnored private var pendingCompile = false
    @ObservationIgnored private var autosaveWork: [String: DispatchWorkItem] = [:]
    @ObservationIgnored private var autoCompileWork: DispatchWorkItem?
    @ObservationIgnored private var reindexWork: DispatchWorkItem?
    @ObservationIgnored private var reindexTask: Task<Void, Never>?
    @ObservationIgnored private var watcherWork: DispatchWorkItem?
    @ObservationIgnored private var snapshotTimer: Timer?
    @ObservationIgnored private var restoringState = true
    @ObservationIgnored private var reindexGeneration = 0

    private let settings = AppSettings.shared
    private var app: AppModel { AppModel.shared }

    var activeDocument: EditorDocument? { documents.first { $0.relPath == activePath } }
    var buildDirectory: URL { ProjectConfig.buildDirectory(root: root) }
    var pdfURL: URL? {
        guard !config.mainFile.isEmpty else { return nil }
        let base = ((config.mainFile as NSString).lastPathComponent as NSString).deletingPathExtension
        let url = buildDirectory.appendingPathComponent(base + ".pdf")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
    var dirtyCount: Int { documents.filter(\.isDirty).count }

    // MARK: Lifecycle

    init(root: URL) throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            throw VersoError("The folder \(root.path) does not exist.")
        }
        self.root = root
        name = root.lastPathComponent
        let existingConfig = ProjectConfig.read(root: root)
        var config = existingConfig ?? {
            var fresh = ProjectConfig()
            fresh.compiler = AppSettings.shared.defaultCompiler
            fresh.shellEscape = AppSettings.shared.shellEscapeDefault
            return fresh
        }()
        if config.mainFile.isEmpty || !FileManager.default.fileExists(atPath: root.appendingPathComponent(config.mainFile).path) {
            config.mainFile = ProjectConfig.detectMainFile(root: root)
        }
        if existingConfig == nil, let detected = ProjectConfig.detectCompiler(root: root, mainFile: config.mainFile) {
            config.compiler = detected
        }
        try? config.write(root: root)
        self.config = config
        tree = ProjectFiles.tree(root: root)
    }

    /// Called once after the workspace became the app's current project.
    func start() {
        ProjectRegistry.shared.register(root.path)
        watcher = FileWatcher(path: root.path) { [weak self] events in self?.filesChanged(events) }
        restoreUIState()
        reindex()
        refreshWordCount()
        takeSnapshot(reason: "Opened project")
        let root = self.root
        Task.detached(priority: .background) { HistoryStore.prune(root: root) }
        snapshotTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.takeSnapshot(reason: HistoryStore.autoReason) }
        }
    }

    func close() {
        saveAll()
        persistUIState()
        runner?.cancel()
        watcher?.stop()
        watcher = nil
        snapshotTimer?.invalidate()
        autoCompileWork?.cancel()
        reindexWork?.cancel()
        reindexTask?.cancel()
        autosaveWork.values.forEach { $0.cancel() }
    }

    private func restoreUIState() {
        let state = ProjectRegistry.shared.uiState(for: root.path)
        sidebarVisible = state?.sidebarVisible ?? true
        pdfVisible = state?.pdfVisible ?? true
        problemsVisible = state?.problemsVisible ?? false
        for path in state?.openTabs ?? [] where FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) {
            openFile(path, activate: false)
        }
        if let active = state?.activeTab, documents.contains(where: { $0.relPath == active }) {
            activePath = active
            if let location = state?.cursorLocation, let doc = activeDocument {
                doc.selection = NSRange(location: min(location, doc.storage.length), length: 0)
            }
        } else if !config.mainFile.isEmpty {
            openFile(config.mainFile)
        } else {
            activePath = documents.first?.relPath
        }
        restoringState = false
        persistUIState()
    }

    func persistUIState() {
        guard !restoringState else { return }
        let state = ProjectUIState(openTabs: documents.map(\.relPath), activeTab: activePath,
                                   cursorLocation: activeDocument?.selection.location,
                                   sidebarVisible: sidebarVisible, pdfVisible: pdfVisible, problemsVisible: problemsVisible)
        ProjectRegistry.shared.saveUIState(state, for: root.path)
    }

    // MARK: Files & tabs

    func url(for relPath: String) -> URL? { ProjectFiles.resolve(root: root, relPath) }

    func refreshTree() {
        tree = ProjectFiles.tree(root: root)
    }

    func refreshTreeAsync() async {
        let root = self.root
        let tree = await Task.detached(priority: .utility) {
            ProjectFiles.tree(root: root)
        }.value
        self.tree = tree
    }

    @discardableResult
    func openFile(_ relPath: String, activate: Bool = true) -> EditorDocument? {
        if let existing = documents.first(where: { $0.relPath == relPath }) {
            if activate { activePath = relPath }
            return existing
        }
        guard let url = url(for: relPath), FileManager.default.fileExists(atPath: url.path) else { return nil }
        let kind = FileKind.of(relPath)
        if kind == .binary {
            NSWorkspace.shared.open(url)
            return nil
        }
        let document = EditorDocument(relPath: relPath, kind: kind)
        if kind == .text {
            do {
                let file = try ProjectFiles.readText(url)
                document.load(text: file.text)
                document.format = file.format
            } catch {
                app.showError("Could not open \(relPath): \(error.localizedDescription)")
                return nil
            }
        }
        documents.append(document)
        if activate { activePath = relPath }
        persistUIState()
        return document
    }

    func activate(_ relPath: String) {
        activePath = relPath
        persistUIState()
    }

    /// Move a tab to `index` (drag and drop in the tab bar).
    func moveTab(_ relPath: String, to index: Int) {
        guard let from = documents.firstIndex(where: { $0.relPath == relPath }) else { return }
        let document = documents.remove(at: from)
        documents.insert(document, at: min(max(index, 0), documents.count))
        if from != index { persistUIState() }
    }

    func closeTab(_ relPath: String) async {
        guard let index = documents.firstIndex(where: { $0.relPath == relPath }) else { return }
        let document = documents[index]
        if document.isDirty {
            var confirmedDiscard = false
            if settings.autosaveEnabled {
                save(document)
            } else {
                let alert = NSAlert()
                alert.messageText = "Do you want to save the changes to \(document.name)?"
                alert.informativeText = "Your changes will be lost if you don't save them."
                alert.addButton(withTitle: "Save")
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Don't Save")
                switch alert.runModal() {
                case .alertFirstButtonReturn: save(document)
                case .alertSecondButtonReturn: return
                default: confirmedDiscard = true
                }
            }
            // Saving can be refused (file changed on disk) — never drop the edits silently.
            if document.isDirty {
                if !confirmedDiscard {
                    guard Prompt.confirm("\(document.name) could not be saved.",
                                         message: document.hasConflict ? "The file was changed on disk by another program. Closing discards your unsaved edits (they stay in Version History)." : "Closing discards your unsaved edits.",
                                         confirm: "Close Without Saving", destructive: true) else { return }
                }
                let snapshot = await takeSnapshotNowAsync(reason: "Before closing unsaved tab")
                guard snapshot.succeeded else {
                    app.showError("Could not preserve the unsaved changes: \(snapshot.error ?? "unknown error"). The tab was not closed.")
                    return
                }
                guard snapshot.preserves([document.relPath]) else {
                    app.showError("The safety snapshot could not include \(document.relPath). The tab was not closed.")
                    return
                }
            }
        }
        documents.remove(at: index)
        if activePath == relPath {
            activePath = documents.isEmpty ? nil : documents[max(0, index - 1)].relPath
        }
        persistUIState()
    }

    func closeOtherTabs(_ relPath: String) async {
        for document in documents where document.relPath != relPath { await closeTab(document.relPath) }
    }

    /// Save a tab. Refuses (and flags a conflict) when another program changed,
    /// deleted or made the file unreadable, unless `force` is set.
    @discardableResult
    func save(_ document: EditorDocument, force: Bool = false) -> SaveOutcome {
        guard document.kind == .text else { return .saved }
        guard let url = url(for: document.relPath) else { return .invalidPath }
        autosaveWork[document.relPath]?.cancel()
        if !force {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                document.isMissing = true
                document.hasConflict = true
                return .missing
            }
            do {
                let disk = try ProjectFiles.readText(url)
                if !EditorDocument.same(disk.text, document.savedText) {
                    document.hasConflict = true
                    document.fileError = nil
                    return .conflict
                }
            } catch {
                document.hasConflict = true
                document.fileError = error.localizedDescription
                return .unreadable(error.localizedDescription)
            }
        }
        let text = document.text
        do {
            let written = try ProjectFiles.writeText(text, to: url, format: document.format)
            if document.format.latin1 && !written.latin1 {
                app.showError("\(document.relPath) contains characters that Latin-1 cannot store, so it was saved as UTF-8. Update \\usepackage[latin1]{inputenc} if the document uses it.")
            }
            document.format = written
            document.savedText = text
            document.isDirty = false
            document.hasConflict = false
            document.isMissing = false
            document.fileError = nil
            return .saved
        } catch {
            document.fileError = error.localizedDescription
            app.showError("Could not save \(document.relPath): \(error.localizedDescription)")
            return .failed(error.localizedDescription)
        }
    }

    /// Conflict resolution: overwrite the file on disk with the editor's text.
    func keepMyVersion(_ document: EditorDocument) {
        save(document, force: true)
    }

    /// Conflict resolution: replace the editor's text with the file on disk.
    /// The unsaved edits are kept in a snapshot first.
    func loadDiskVersion(_ document: EditorDocument) async {
        guard let url = url(for: document.relPath), let file = try? ProjectFiles.readText(url) else {
            app.showError("Could not read \(document.relPath) from disk.")
            return
        }
        let snapshot = await takeSnapshotNowAsync(reason: "Before loading external changes")
        guard snapshot.succeeded else {
            app.showError("Could not preserve the current state: \(snapshot.error ?? "unknown error"). The file was not reloaded.")
            return
        }
        guard snapshot.preserves([document.relPath]) else {
            app.showError("The safety snapshot could not include \(document.relPath). The file was not reloaded.")
            return
        }
        document.format = file.format
        document.reload(text: file.text)
        document.isMissing = false
        document.fileError = nil
        scheduleReindex()
    }

    func saveActive() {
        if let document = activeDocument { save(document) }
    }

    @discardableResult
    func saveAll() -> SaveAllResult {
        var result = SaveAllResult()
        for document in documents where document.isDirty {
            result.outcomes[document.relPath] = save(document)
        }
        return result
    }

    /// Called by the editor after every text change.
    func documentDidChange(_ document: EditorDocument) {
        let dirty = !document.textEquals(document.savedText)
        if document.isDirty != dirty { document.isDirty = dirty }
        if dirty, pdfURL != nil { pdfIsStale = true }
        if dirty && settings.autosaveEnabled {
            autosaveWork[document.relPath]?.cancel()
            let work = DispatchWorkItem { [weak self, weak document] in
                guard let self, let document, document.isDirty else { return }
                self.save(document)
            }
            autosaveWork[document.relPath] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(max(200, settings.autosaveDelayMs)), execute: work)
        }
        if config.autoCompile { scheduleAutoCompile() }
        scheduleReindex()
    }

    // MARK: File operations

    func createFile(named name: String, in directory: String) {
        let relPath = directory.isEmpty ? name : "\(directory)/\(name)"
        guard let url = url(for: relPath) else { return }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            app.showError("\"\(name)\" already exists.")
            return
        }
        do {
            try ProjectFiles.writeText("", to: url)
            refreshTree()
            openFile(relPath)
        } catch {
            app.showError(error.localizedDescription)
        }
    }

    func createFolder(named name: String, in directory: String) {
        let relPath = directory.isEmpty ? name : "\(directory)/\(name)"
        guard let url = url(for: relPath) else { return }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            refreshTree()
        } catch {
            app.showError(error.localizedDescription)
        }
    }

    func rename(_ relPath: String, to newName: String) {
        guard !newName.isEmpty, !newName.contains("/") else { return }
        let parent = (relPath as NSString).deletingLastPathComponent
        move(relPath, to: parent.isEmpty ? newName : "\(parent)/\(newName)")
    }

    /// Move a file or folder into another folder ("" = project root), keeping its name.
    func move(_ relPath: String, into folder: String) {
        let name = (relPath as NSString).lastPathComponent
        let newRel = folder.isEmpty ? name : "\(folder)/\(name)"
        // Nothing to do in place, and a folder cannot go into itself.
        guard newRel != relPath, folder != relPath, !folder.hasPrefix(relPath + "/") else { return }
        if let target = url(for: newRel), FileManager.default.fileExists(atPath: target.path) {
            app.showError("\"\(name)\" already exists in \(folder.isEmpty ? "the project folder" : folder).")
            return
        }
        move(relPath, to: newRel)
    }

    /// Rename or move on disk (never overwrites) and carry open tabs and the main file along.
    private func move(_ relPath: String, to newRel: String) {
        guard let from = url(for: relPath), let to = url(for: newRel) else { return }
        func moved(_ path: String) -> String? {
            if path == relPath { return newRel }
            return path.hasPrefix(relPath + "/") ? newRel + path.dropFirst(relPath.count) : nil
        }
        do {
            saveAll()
            try FileManager.default.moveItem(at: from, to: to)
            for document in documents { if let path = moved(document.relPath) { document.relPath = path } }
            if let active = activePath, let path = moved(active) { activePath = path }
            let main = moved(config.mainFile)
            refreshTree()
            if let main { setMainFile(main) } else { reindex() }
            persistUIState()
        } catch {
            app.showError(error.localizedDescription)
        }
    }

    func trash(_ relPath: String) async {
        guard let url = url(for: relPath) else { return }
        if settings.confirmBeforeDelete {
            let alert = NSAlert()
            alert.messageText = "Move \"\((relPath as NSString).lastPathComponent)\" to the Trash?"
            alert.addButton(withTitle: "Move to Trash")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let affected = documents.filter { $0.relPath == relPath || $0.relPath.hasPrefix(relPath + "/") }
        if affected.contains(where: \.isDirty) {
            let snapshot = await takeSnapshotNowAsync(reason: "Before moving files to the Trash")
            guard snapshot.succeeded else {
                app.showError("Could not preserve unsaved changes: \(snapshot.error ?? "unknown error"). Nothing was moved to the Trash.")
                return
            }
            guard snapshot.preserves(Set(affected.map(\.relPath))) else {
                app.showError("The safety snapshot could not include all affected files. Nothing was moved to the Trash.")
                return
            }
        }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            for document in affected {
                document.isDirty = false
                await closeTab(document.relPath)
            }
            refreshTree()
        } catch {
            app.showError(error.localizedDescription)
        }
    }

    func setMainFile(_ relPath: String) {
        config.mainFile = relPath
        saveConfig()
        reindex()
    }

    func saveConfig() {
        try? config.write(root: root)
    }

    /// Copy files (Finder drop / import) into a project folder.
    func importFiles(_ urls: [URL], into directory: String) {
        guard let target = url(for: directory) else { return }
        for source in urls {
            var destination = target.appendingPathComponent(source.lastPathComponent)
            var counter = 1
            while FileManager.default.fileExists(atPath: destination.path) {
                counter += 1
                let base = source.deletingPathExtension().lastPathComponent
                let ext = source.pathExtension
                destination = target.appendingPathComponent(ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)")
            }
            do { try FileManager.default.copyItem(at: source, to: destination) } catch { app.showError(error.localizedDescription) }
        }
        refreshTree()
    }

    func reveal(_ relPath: String) {
        if let url = url(for: relPath) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    /// Export the compiled PDF to a user-chosen location.
    func exportPDF() {
        guard let pdfURL else { return }
        if pdfIsStale {
            guard Prompt.confirm("The PDF may be out of date.",
                                 message: "The source changed or the last compile failed. Export this PDF anyway?",
                                 confirm: "Export") else { return }
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (name.isEmpty ? "Verso" : name) + ".pdf"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try Data(contentsOf: pdfURL).write(to: destination, options: .atomic)
        } catch {
            app.showError("Could not export the PDF: \(error.localizedDescription)")
        }
    }

    /// Image picker for "Insert image": copies into `figures/` when needed, inserts a figure block.
    func insertImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .pdf, .gif, .tiff]
        panel.directoryURL = root
        guard panel.runModal() == .OK, let picked = panel.url else { return }
        var relPath: String
        let rootPath = root.standardizedFileURL.path + "/"
        if picked.standardizedFileURL.path.hasPrefix(rootPath) {
            relPath = String(picked.standardizedFileURL.path.dropFirst(rootPath.count))
        } else {
            let figures = root.appendingPathComponent("figures")
            try? FileManager.default.createDirectory(at: figures, withIntermediateDirectories: true)
            var destination = figures.appendingPathComponent(picked.lastPathComponent)
            var counter = 1
            while FileManager.default.fileExists(atPath: destination.path) {
                counter += 1
                let base = picked.deletingPathExtension().lastPathComponent
                let ext = picked.pathExtension
                destination = figures.appendingPathComponent(ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)")
            }
            do {
                try FileManager.default.copyItem(at: picked, to: destination)
                relPath = "figures/\(destination.lastPathComponent)"
            } catch {
                app.showError("Could not copy the image: \(error.localizedDescription)")
                return
            }
            refreshTree()
        }
        // \includegraphics resolves paths from the main file's folder.
        let mainDir = (config.mainFile as NSString).deletingLastPathComponent
        let withoutExt = ProjectFiles.relativePath(from: mainDir, to: (relPath as NSString).deletingPathExtension)
        let base = (withoutExt as NSString).lastPathComponent
        textView?.insertSnippet("""
        \\begin{figure}[ht]
          \\centering
          \\includegraphics[width=\\linewidth]{\(withoutExt)}
          \\caption{${1:\(base)}}
          \\label{fig:\(base)}
        \\end{figure}

        """)
    }

    @ObservationIgnored private var pendingEvents: [FileEvent] = []

    private func filesChanged(_ events: [FileEvent]) {
        let buildPath = buildDirectory.resolvingSymlinksInPath().path
        let gitPath = root.appendingPathComponent(".git").resolvingSymlinksInPath().path
        let relevant = events.filter { !$0.path.hasPrefix(buildPath) && !$0.path.hasPrefix(gitPath) }
        guard !relevant.isEmpty else { return }
        pendingEvents += relevant
        watcherWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let events = self.pendingEvents
            self.pendingEvents = []
            let structural = events.contains(where: \.changesStructure)
            if structural {
                Task { await self.refreshTreeAsync(); self.scheduleReindex() }
            }
            let rootPath = self.root.resolvingSymlinksInPath().path
            let touched = Set(events.map(\.path))
            let rescanAll = events.contains(where: \.mustRescan)
            for document in self.documents where document.kind == .text {
                let url = self.url(for: document.relPath)
                let exists = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
                let relevant = rescanAll || touched.contains(rootPath + "/" + document.relPath)
                    || (structural && !exists)
                guard relevant else { continue }
                guard let url, exists else {
                    document.isMissing = true
                    if document.isDirty { document.hasConflict = true }
                    continue
                }
                do {
                    let file = try ProjectFiles.readText(url)
                    document.isMissing = false
                    document.fileError = nil
                    guard !EditorDocument.same(file.text, document.savedText) else { continue }
                    if document.isDirty {
                        document.hasConflict = true
                    } else {
                        document.format = file.format
                        document.reload(text: file.text)
                    }
                } catch {
                    document.isMissing = true
                    document.fileError = error.localizedDescription
                    if document.isDirty { document.hasConflict = true }
                }
            }
            if !structural { self.scheduleReindex() }
        }
        watcherWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    // MARK: Compile

    func setCompiler(_ compiler: Compiler) {
        config.compiler = compiler
        saveConfig()
    }

    func setAutoCompile(_ enabled: Bool) {
        config.autoCompile = enabled
        saveConfig()
        if enabled { scheduleAutoCompile() } else { autoCompileWork?.cancel() }
    }

    private func scheduleAutoCompile() {
        autoCompileWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.config.autoCompile else { return }
            Task { await self.compile() }
        }
        autoCompileWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(min(max(settings.autoCompileDelayMs, 500), 10_000)), execute: work)
    }

    func compile(fresh: Bool = false) async {
        if compileState.isCompiling {
            pendingCompile = true
            return
        }
        if !app.texDetected { await app.detectTex() }
        guard let latexmk = app.tex.tools["latexmk"] else {
            compileState = .failed("latexmk not found")
            app.showTexMissing()
            return
        }
        let saveResult = saveAll()
        guard !saveResult.hasUnresolved else {
            compileState = .failed("Unresolved file conflicts")
            pdfIsStale = pdfURL != nil
            let names = saveResult.unresolvedPaths.joined(separator: ", ")
            app.showError("Compilation paused because these files could not be saved safely: \(names). Resolve the conflicts, then compile again.")
            return
        }
        if config.mainFile.isEmpty { config.mainFile = ProjectConfig.detectMainFile(root: root); saveConfig() }
        guard !config.mainFile.isEmpty, let mainURL = url(for: config.mainFile),
              FileManager.default.fileExists(atPath: mainURL.path) else {
            compileState = .failed("No main .tex file")
            return
        }
        try? FileManager.default.createDirectory(at: buildDirectory, withIntermediateDirectories: true)
        compileState = .compiling
        let started = Date()
        var arguments: [String] = []
        if fresh { arguments.append("-gg") }
        // -f: like Overleaf, keep going past errors (bad .bib entry, typo) so reruns still
        // resolve the table of contents, references and citations.
        arguments += [config.compiler.latexmkFlag, "-f", "-synctex=1", "-interaction=nonstopmode", "-file-line-error"]
        if config.shellEscape { arguments.append("-shell-escape") }
        arguments += ["-outdir=\(buildDirectory.path)", mainURL.path]

        let runner = CompileRunner()
        self.runner = runner
        let outcome = await runner.run(executable: latexmk.path, arguments: arguments,
                                       cwd: mainURL.deletingLastPathComponent(),
                                       timeout: TimeInterval(min(max(settings.compileTimeoutSeconds, 10), 600)))
        self.runner = nil
        compileOutput = outcome.output
        biberMissing = BiblatexBackend.biberMissing(output: outcome.output)

        if outcome.canceled {
            compileState = .canceled
            pdfIsStale = pdfURL != nil
            pendingCompile = false
            return
        }
        let base = mainURL.deletingPathExtension().lastPathComponent
        let logURL = buildDirectory.appendingPathComponent(base + ".log")
        let mainDir = (config.mainFile as NSString).deletingLastPathComponent
        let root = self.root
        let consoleOutput = outcome.output
        let status = outcome.status
        logEntries = await Task.detached(priority: .userInitiated) {
            let log = (try? String(contentsOf: logURL, encoding: .utf8))
                ?? (try? String(contentsOf: logURL, encoding: .isoLatin1)) ?? ""
            var entries = LogParser.parse(log)
            if log.isEmpty || status != 0 {
                // Biber / latexmk problems only show up on the console.
                for entry in LogParser.parse(consoleOutput) where entry.level == .error
                    && !entries.contains(where: { $0.message == entry.message }) {
                    entries.append(entry)
                }
            }
            // Paths in the log are relative to the main file's folder; make them project-relative.
            return entries.map { entry in
                var entry = entry
                if let file = entry.file {
                    if file.hasPrefix("/") {
                        let rootPath = root.standardizedFileURL.path + "/"
                        entry.file = file.hasPrefix(rootPath) ? String(file.dropFirst(rootPath.count)) : file
                    } else if !mainDir.isEmpty {
                        entry.file = (mainDir as NSString).appendingPathComponent(file)
                    }
                }
                return entry
            }
        }.value
        let errors = logEntries.filter { $0.level == .error }.count
        let pdfExists = pdfURL.map { url in
            ((try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast) >= started.addingTimeInterval(-1)
        } ?? false

        if outcome.timedOut {
            compileState = .failed("Timed out after \(settings.compileTimeoutSeconds) s")
            problemsVisible = true
        } else if outcome.status == 0 && pdfURL != nil {
            compileState = .success(Date().timeIntervalSince(started))
            pdfIsStale = false
            pdfVersion += 1
            takeSnapshot(reason: "Compiled")
            refreshWordCount()
        } else {
            compileState = .failed(errors > 0 ? "\(errors) error\(errors == 1 ? "" : "s")" : "Compilation failed")
            pdfIsStale = pdfURL != nil
            problemsVisible = true
            if pdfExists { pdfVersion += 1 }
        }
        if pendingCompile {
            pendingCompile = false
            Task { await compile() }
        }
    }

    /// The project file whose `\usepackage{biblatex}` can switch to `backend=bibtex` (main file
    /// first), with its rewritten text; nil if there is none or the style only works with Biber.
    func biblatexBibtexSwitch() -> (relPath: String, text: String, format: TextFormat)? {
        let texFiles = ProjectFiles.collectFiles(root: root) { ["tex", "ltx"].contains(($0 as NSString).pathExtension.lowercased()) }
        for file in [config.mainFile] + texFiles.filter({ $0 != config.mainFile }) {
            guard let url = url(for: file), let disk = try? ProjectFiles.readText(url),
                  let switched = BiblatexBackend.switchToBibtex(disk.text) else { continue }
            return (file, switched, disk.format)
        }
        return nil
    }

    /// Apply `biblatexBibtexSwitch()` and recompile from scratch.
    func switchBiblatexToBibtex() async {
        let saveResult = saveAll()
        guard !saveResult.hasUnresolved else {
            app.showError("Resolve the file conflicts before switching the bibliography backend.")
            return
        }
        guard let change = biblatexBibtexSwitch(), let url = url(for: change.relPath) else { return }
        // The snapshot must hold the file before it is rewritten.
        let snapshot = await takeSnapshotNowAsync(reason: "Before switching biblatex to BibTeX")
        guard snapshot.succeeded else {
            app.showError("Could not preserve the current state: \(snapshot.error ?? "unknown error"). The bibliography backend was not changed.")
            return
        }
        guard snapshot.preserves([change.relPath]) else {
            app.showError("The safety snapshot could not include \(change.relPath). The bibliography backend was not changed.")
            return
        }
        do {
            _ = try ProjectFiles.writeText(change.text, to: url, format: change.format)
        } catch {
            app.showError("Could not switch the bibliography backend: \(error.localizedDescription)")
            return
        }
        reloadOpenDocuments([change.relPath])
        biberMissing = false
        cleanBuild()
    }

    func cancelCompile() {
        runner?.cancel()
        pendingCompile = false
    }

    /// Delete the build directory and compile again.
    func cleanBuild() {
        try? FileManager.default.removeItem(at: buildDirectory)
        Task { await compile(fresh: true) }
    }

    func markers(for relPath: String) -> [Int: LogLevel] {
        var result: [Int: LogLevel] = [:]
        for entry in logEntries where entry.file == relPath && entry.level != .info {
            guard let line = entry.line else { continue }
            if result[line] != .error { result[line] = entry.level }
        }
        return result
    }

    func refreshWordCount() {
        guard let texcount = app.tex.tools["texcount"], let mainURL = url(for: config.mainFile),
              FileManager.default.fileExists(atPath: mainURL.path) else { return }
        Task {
            let result = await ProcessRunner.run(texcount.path, ["-inc", "-sum", "-utf8", "-brief", mainURL.path],
                                                 cwd: mainURL.deletingLastPathComponent(), timeout: 15)
            self.wordCount = TexcountResult.parseBrief(result.output)
        }
    }

    // MARK: SyncTeX

    /// Source → PDF for the cursor position.
    func syncToPDF() {
        guard let synctex = app.tex.tools["synctex"], let pdfURL, let document = activeDocument,
              let fileURL = url(for: document.relPath), let textView else { return }
        let location = textView.selectedRange().location
        let line = textView.lineNumber(at: location)
        if !pdfVisible { pdfVisible = true }
        Task {
            let result = await ProcessRunner.run(synctex.path, ["view", "-i", "\(line):0:\(fileURL.path)", "-o", pdfURL.path],
                                                 cwd: buildDirectory, timeout: 10)
            if let view = SynctexParser.parseView(result.output) {
                self.pdf.reveal(page: view.page, x: view.x, y: view.y, width: view.width, height: view.height)
            } else {
                NSSound.beep()
            }
        }
    }

    /// PDF → source for a click in the PDF (1-based page, PDF points from the top-left).
    func syncFromPDF(page: Int, x: Double, y: Double) {
        guard let synctex = app.tex.tools["synctex"], let pdfURL else { return }
        Task {
            let result = await ProcessRunner.run(synctex.path, ["edit", "-o", "\(page):\(x):\(y):\(pdfURL.path)"],
                                                 cwd: buildDirectory, timeout: 10)
            guard let edit = SynctexParser.parseEdit(result.output) else { NSSound.beep(); return }
            var file = edit.file
            if !file.hasPrefix("/") {
                let mainDir = root.appendingPathComponent((self.config.mainFile as NSString).deletingLastPathComponent)
                file = mainDir.appendingPathComponent(file).standardizedFileURL.path
            }
            file = URL(fileURLWithPath: file).standardizedFileURL.path
            let rootPath = self.root.standardizedFileURL.path + "/"
            guard file.hasPrefix(rootPath) else { return }
            let relPath = String(file.dropFirst(rootPath.count))
            // A click on a figure kept in its own file lands on its \input, not inside the TikZ code.
            if let include = self.figureIncludes[relPath] {
                self.jump(to: include.file, line: include.line)
            } else {
                self.jump(to: relPath, line: edit.line)
            }
        }
    }

    /// Open a file and move the cursor to a line.
    func jump(to relPath: String, line: Int, column: Int = 0) {
        guard openFile(relPath) != nil else { return }
        // The editor swaps documents asynchronously after activation.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activePath == relPath else { return }
            self.textView?.goToLine(line, column: column)
        }
    }

    // MARK: Project index

    private func scheduleReindex() {
        reindexWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reindex() }
        reindexWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// Current content of a project file (open buffer wins over disk).
    func content(of relPath: String) -> String? {
        if let document = documents.first(where: { $0.relPath == relPath }), document.kind == .text { return document.text }
        guard let url = url(for: relPath) else { return nil }
        return try? ProjectFiles.readText(url).text
    }

    /// Rebuild labels, macros, outline and bibliography. Reading and parsing run in the
    /// background; only the open buffers are captured on the main thread.
    func reindex() {
        var openTexts: [String: String] = [:]
        for document in documents where document.kind == .text { openTexts[document.relPath] = document.text }
        reindexGeneration += 1
        let generation = reindexGeneration
        let root = self.root, mainFile = config.mainFile, activePath = self.activePath, cache = parseCache
        let files = tree.files { ProjectIndex.indexedExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
        reindexTask?.cancel()
        reindexTask = Task { [weak self] in
            let index = await Task.detached(priority: .userInitiated) {
                ProjectIndex.build(root: root, mainFile: mainFile, fallbackFile: activePath, openTexts: openTexts,
                                   files: files, cache: cache)
            }.value
            // A newer reindex may have started meanwhile; only the latest result counts.
            guard let self, !Task.isCancelled, self.reindexGeneration == generation else { return }
            self.labels = index.labels
            self.definitions = index.definitions
            self.outline = index.outline
            self.bibEntries = index.bibEntries
            self.figureIncludes = index.figureIncludes
        }
    }

    /// Completion candidates for the editor.
    func completions(before: String, location: Int) -> CompletionResult? {
        func result(_ match: String, _ items: [CompletionItem], prefix: String) -> CompletionResult? {
            let lowered = prefix.lowercased()
            var filtered = items.filter { lowered.isEmpty || $0.label.lowercased().hasPrefix(lowered) }
            if filtered.count < 50, !lowered.isEmpty {
                filtered += items.filter { !$0.label.lowercased().hasPrefix(lowered) && $0.label.lowercased().contains(lowered) }
            }
            guard !filtered.isEmpty else { return nil }
            // Hide the popup when the only candidate is exactly what was typed.
            if filtered.count == 1, filtered[0].label == prefix, filtered[0].insert == prefix { return nil }
            return CompletionResult(from: location - (match as NSString).length, items: Array(filtered.prefix(200)))
        }
        func lastGroup(_ regex: NSRegularExpression) -> String? {
            regex.groups(in: before)?[1]
        }
        // Everything below completes a command or its argument.
        guard before.contains("\\") else { return nil }

        if let partial = lastGroup(Completion.environment) {
            let user = definitions.filter { $0.kind == .environment }
                .map { CompletionItem(label: $0.name, detail: "user-defined", insert: $0.name, kind: .environment) }
            return result(partial, user + Completion.environments, prefix: partial)
        }
        if let partial = lastGroup(Completion.reference) {
            let items = labels.map { CompletionItem(label: $0.key, detail: "\($0.file):\($0.line)", insert: $0.key, kind: .label) }
            return result(partial, items, prefix: partial)
        }
        if let inside = lastGroup(Completion.citation) {
            let partial = inside.components(separatedBy: ",").last?.trimmingCharacters(in: .whitespaces) ?? ""
            let items = bibEntries.map { CompletionItem(label: $0.key, detail: String($0.summary.prefix(80)), insert: $0.key, kind: .citation) }
            return result(partial, items, prefix: partial)
        }
        if let partial = lastGroup(Completion.package) {
            return result(partial, Completion.packages, prefix: partial)
        }
        if let partial = lastGroup(Completion.file) {
            let graphics = before.range(of: #"\\includegraphics(?:\[[^\]]*\])?\{[^}]*$"#, options: .regularExpression) != nil
            let bib = before.range(of: #"\\(?:addbibresource|bibliography)\{[^}]*$"#, options: .regularExpression) != nil
            let files = tree.files { name in
                let ext = (name as NSString).pathExtension.lowercased()
                if graphics { return FileKind.imageExtensions.contains(ext) || ext == "pdf" }
                if bib { return ext == "bib" }
                return ext == "tex"
            }
            let items = files.map { path -> CompletionItem in
                let label = bib && before.contains("\\bibliography{") ? (path as NSString).deletingPathExtension
                    : (path.hasSuffix(".tex") ? String(path.dropLast(4)) : path)
                return CompletionItem(label: label, detail: path, insert: label, kind: .file)
            }
            return result(partial, items, prefix: partial)
        }
        if let command = lastGroup(Completion.command) {
            // A bare backslash only completes once a letter follows.
            guard command.count >= 2 else { return nil }
            let user = definitions.filter { $0.kind != .environment }.map { definition -> CompletionItem in
                let args = definition.argCount > 0 ? (1...definition.argCount).map { "{${\($0)}}" }.joined() : ""
                return CompletionItem(label: "\\" + definition.name,
                                      detail: "user-defined" + (definition.argCount > 0 ? ", \(definition.argCount) arg\(definition.argCount == 1 ? "" : "s")" : ""),
                                      insert: "\\" + definition.name + args, kind: .user)
            }
            return result(command, user + Completion.commands, prefix: command)
        }
        return nil
    }

    // MARK: History

    func dirtyOverrides() -> [String: String] {
        var result: [String: String] = [:]
        for document in documents where document.isDirty && document.kind == .text { result[document.relPath] = document.text }
        return result
    }

    func dirtyFormats() -> [String: TextFormat] {
        var result: [String: TextFormat] = [:]
        for document in documents where document.isDirty && document.kind == .text { result[document.relPath] = document.format }
        return result
    }

    private func applySnapshotResult(_ result: SnapshotResult) {
        if let error = result.error {
            historyWarning = error
        } else if !result.warnings.isEmpty {
            historyWarning = "Last snapshot skipped \(result.warnings.count) file\(result.warnings.count == 1 ? "" : "s")."
        } else {
            historyWarning = nil
        }
    }

    /// Snapshot synchronously — use before the app itself rewrites files, so the
    /// snapshot is guaranteed to hold the state before the change.
    @discardableResult
    func takeSnapshotNow(reason: String, label: String? = nil) -> SnapshotResult {
        let result = HistoryStore.createResult(root: root, reason: reason, label: label,
                                               overrides: dirtyOverrides(), formatOverrides: dirtyFormats())
        applySnapshotResult(result)
        return result
    }

    /// Same safety barrier as `takeSnapshotNow`, but the file IO runs off the main thread.
    func takeSnapshotNowAsync(reason: String, label: String? = nil) async -> SnapshotResult {
        let root = self.root
        let overrides = dirtyOverrides()
        let formats = dirtyFormats()
        let result = await Task.detached(priority: .userInitiated) {
            HistoryStore.createResult(root: root, reason: reason, label: label,
                                      overrides: overrides, formatOverrides: formats)
        }.value
        applySnapshotResult(result)
        return result
    }

    func takeSnapshot(reason: String, label: String? = nil) {
        let root = self.root
        let overrides = dirtyOverrides()
        let formats = dirtyFormats()
        Task.detached(priority: .utility) { [weak self] in
            let result = HistoryStore.createResult(root: root, reason: reason, label: label,
                                                   overrides: overrides, formatOverrides: formats)
            Task { @MainActor [weak self] in self?.applySnapshotResult(result) }
        }
    }

    /// Reload open, unmodified buffers after the app itself rewrote files (restore, replace all).
    func reloadOpenDocuments(_ relPaths: [String]) {
        for document in documents where relPaths.contains(document.relPath) {
            guard let url = url(for: document.relPath),
                  FileManager.default.fileExists(atPath: url.path),
                  let file = try? ProjectFiles.readText(url) else {
                document.isMissing = true
                if document.isDirty { document.hasConflict = true }
                continue
            }
            document.format = file.format
            document.isMissing = false
            document.fileError = nil
            document.reload(text: file.text)
        }
        reindex()
    }
}

/// Project index (labels, macros, outline, bibliography), built off the main thread.
nonisolated struct ProjectIndex {
    var labels: [LabelInfo] = []
    var definitions: [DefinitionEntry] = []
    var outline: [SectionNode] = []
    var bibEntries: [BibEntry] = []
    /// Files that hold only a figure (TikZ, pgfplots, …) → the `\input` line that includes them.
    var figureIncludes: [String: (file: String, line: Int)] = [:]

    static let indexedExtensions: Set<String> = ["tex", "ltx", "sty", "cls", "tikz", "bib"]

    /// A file that only wraps a figure/TikZ picture (plus comments and layout commands).
    /// Prose around a figure makes it a normal chapter, not a figure file.
    private static let figureIndicator = #"\\begin\{(?:tikzpicture|circuitikz|axis|figure\*?|subfigure|wrapfigure)\}|\\includegraphics(?:\[[^\]]*\])?\{[^}]*\}"#

    private static func isFigureOnly(_ text: String, file: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if (file as NSString).pathExtension.lowercased() == "tikz" { return true }
        guard text.range(of: figureIndicator, options: .regularExpression) != nil else { return false }
        var rest = text.replacingOccurrences(of: #"(?m)(?<!\\)%.*$"#, with: "", options: .regularExpression)
        let patterns = [
            #"\\begin\{tikzpicture\}[\s\S]*?\\end\{tikzpicture\}"#,
            #"\\begin\{circuitikz\}[\s\S]*?\\end\{circuitikz\}"#,
            #"\\begin\{axis\}[\s\S]*?\\end\{axis\}"#,
            #"\\begin\{figure\*?\}[\s\S]*?\\end\{figure\*?\}"#,
            #"\\begin\{subfigure\}[\s\S]*?\\end\{subfigure\}"#,
            #"\\begin\{wrapfigure\}[\s\S]*?\\end\{wrapfigure\}"#,
            #"\\includegraphics(?:\[[^\]]*\])?\{[^}]*\}"#,
            #"\\caption(?:\[[^\]]*\])?\{[^}]*\}"#,
            #"\\label\{[^}]*\}"#,
            #"\\centering\b"#,
            #"\\documentclass(?:\[[^\]]*\])?\{[^}]*\}"#,
            #"\\usepackage(?:\[[^\]]*\])?\{[^}]*\}"#,
            #"\\begin\{document\}|\\end\{document\}"#,
        ]
        for pattern in patterns {
            rest = rest.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// `openTexts` (relPath → text) overrides the disk content of open tabs. `files` (from
    /// the file tree) saves a walk over the disk; `cache` skips files that did not change.
    static func build(root: URL, mainFile: String, fallbackFile: String?, openTexts: [String: String],
                      files: [String]? = nil, cache: FileParseCache = FileParseCache()) -> ProjectIndex {
        struct Parsed {
            var structure: DocumentStructure
            var isFigure: Bool
        }
        func parse(_ text: String, file: String) -> Parsed {
            let structure = LatexStructure.parse(text)
            let ext = (file as NSString).pathExtension.lowercased()
            let isFigure = ["tex", "ltx", "tikz"].contains(ext) && Self.isFigureOnly(text, file: file)
            return Parsed(structure: structure, isFigure: isFigure)
        }
        /// Open buffers are parsed as they are; files on disk only when they changed.
        func cached<T>(_ relPath: String, _ make: @escaping (String) -> T) -> T? {
            if let text = openTexts[relPath] { return make(text) }
            guard let url = ProjectFiles.resolve(root: root, relPath) else { return nil }
            return cache.value(for: url) { (try? ProjectFiles.readText(url).text).map(make) }
        }
        var index = ProjectIndex()
        let all = files ?? ProjectFiles.collectFiles(root: root) { indexedExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
        let texFiles = all.filter { (($0 as NSString).pathExtension.lowercased()) != "bib" }
        var definitions = Set<DefinitionEntry>()
        var structures: [String: DocumentStructure] = [:]
        var figureFiles = Set<String>()
        var ambiguousFigures = Set<String>()
        for file in texFiles {
            if Task.isCancelled { return index }
            guard let parsed = cached(file, { parse($0, file: file) }) else { continue }
            let structure = parsed.structure
            structures[file] = structure
            if parsed.isFigure { figureFiles.insert(file) }
            for reference in structure.references where reference.kind == .label {
                index.labels.append(LabelInfo(key: reference.key, file: file, line: reference.line))
            }
            definitions.formUnion(structure.definitions)
        }
        index.definitions = Array(definitions)

        // Outline in document order, following \input / \include from the main file.
        var visited = Set<String>()
        func resolveInput(_ key: String, from file: String) -> String? {
            var target = key
            if (target as NSString).pathExtension.isEmpty { target += ".tex" }
            // TeX resolves ordinary inputs against the compilation directory (the main
            // file's folder). Fall back to the including file for project conventions.
            let mainDir = (mainFile as NSString).deletingLastPathComponent
            let includeDir = (file as NSString).deletingLastPathComponent
            var candidates = [mainDir.isEmpty ? target : "\(mainDir)/\(target)", target]
            if !includeDir.isEmpty { candidates.append("\(includeDir)/\(target)") }
            var seen = Set<String>()
            return candidates.map { ($0 as NSString).standardizingPath }
                .first { seen.insert($0).inserted && structures[$0] != nil }
        }
        func visit(_ file: String) {
            if Task.isCancelled { return }
            guard !visited.contains(file), let structure = structures[file] else { return }
            visited.insert(file)
            let inputs = structure.references.filter { $0.kind == .input }
            var sectionIndex = 0, inputIndex = 0
            while sectionIndex < structure.sections.count || inputIndex < inputs.count {
                let nextSection = sectionIndex < structure.sections.count ? structure.sections[sectionIndex].position : Int.max
                let nextInput = inputIndex < inputs.count ? inputs[inputIndex].position : Int.max
                if nextSection < nextInput {
                    var section = structure.sections[sectionIndex]
                    section.file = file
                    index.outline.append(section)
                    sectionIndex += 1
                } else {
                    if let target = resolveInput(inputs[inputIndex].key, from: file) {
                        if figureFiles.contains(target), !ambiguousFigures.contains(target) {
                            // The same figure file included twice cannot be told apart from
                            // SyncTeX's file path, so leave the click inside the figure file.
                            if index.figureIncludes[target] != nil {
                                index.figureIncludes.removeValue(forKey: target)
                                ambiguousFigures.insert(target)
                            } else {
                                index.figureIncludes[target] = (file, inputs[inputIndex].line)
                            }
                        }
                        visit(target)
                    }
                    inputIndex += 1
                }
            }
        }
        if !mainFile.isEmpty { visit(mainFile) }
        if index.outline.isEmpty, let file = fallbackFile, structures[file] != nil { visit(file) }

        for file in all where file.lowercased().hasSuffix(".bib") {
            if Task.isCancelled { return index }
            if let entries = cached(file, { BibParser.parse($0, file: file) }) { index.bibEntries += entries }
        }
        return index
    }
}

/// Completion patterns and built-in candidates, built once instead of on every keystroke.
private enum Completion {
    static let environment = NSRegularExpression(#"\\(?:begin|end)\{([^}]*)$"#)
    static let reference = NSRegularExpression(#"\\(?:ref|eqref|autoref|cref|Cref|pageref|vref|nameref)\{([^}]*)$"#)
    static let citation = NSRegularExpression(#"\\[a-zA-Z]*cite[a-zA-Z]*\*?(?:\[[^\]]*\])*\{([^}]*)$"#)
    static let package = NSRegularExpression(#"\\(?:usepackage|RequirePackage)(?:\[[^\]]*\])?\{(?:[^}]*,)?([^},]*)$"#)
    static let file = NSRegularExpression(#"\\(?:input|include|subfile|includegraphics|addbibresource|bibliography)(?:\[[^\]]*\])?\{([^}]*)$"#)
    static let command = NSRegularExpression(#"(\\[a-zA-Z]*)$"#)

    static let environments = LatexData.environments.map {
        CompletionItem(label: $0.label, detail: $0.detail, insert: $0.label, kind: .environment)
    }
    static let packages = LatexData.packages.map { CompletionItem(label: $0, detail: "package", insert: $0, kind: .package) }
    static let commands = LatexData.commands.map {
        CompletionItem(label: $0.label, detail: $0.detail, insert: $0.apply ?? $0.label, kind: .command)
    }
}

/// Parse results of files on disk, reused while a file's modification date and size stay the same.
nonisolated final class FileParseCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: (stamp: String, value: Any)] = [:]

    /// `compute` runs only when the file changed since the last call.
    func value<T>(for url: URL, compute: () -> T?) -> T? {
        guard let stamp = ProjectFiles.fileStamp(for: url) else { return nil }
        lock.lock()
        let cached = entries[url.path]
        lock.unlock()
        if let cached, cached.stamp == stamp, let value = cached.value as? T { return value }
        guard let value = compute() else { return nil }
        lock.lock()
        entries[url.path] = (stamp, value)
        lock.unlock()
        return value
    }
}
