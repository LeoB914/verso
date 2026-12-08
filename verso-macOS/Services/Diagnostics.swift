import AppKit
import Darwin
import Foundation

/// Local, user-shareable diagnostics. Nothing is collected or sent automatically.
enum Diagnostics {
    static func report() -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info?["CFBundleVersion"] as? String ?? "unknown"
        var lines = [
            "Verso: \(version) (\(build))",
            "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Architecture: \(architecture)",
        ]
        let model = AppModel.shared
        lines.append("TeX detected: \(model.texDetected ? "yes" : "no")")
        if !AppSettings.shared.customLatexmkPath.isEmpty {
            lines.append("Custom latexmk: \(AppSettings.shared.customLatexmkPath)")
        }
        for name in TexEnvironment.toolNames {
            if let tool = model.tex.tools[name] {
                lines.append("  \(name): \(tool.path) — \(tool.version ?? "unknown version")")
            }
        }
        if let workspace = model.workspace {
            lines.append("Project: \(workspace.name)")
            lines.append("Main file: \(workspace.config.mainFile.isEmpty ? "none" : workspace.config.mainFile)")
            lines.append("Engine: \(workspace.config.compiler.displayName)")
            lines.append("Shell escape: \(workspace.config.shellEscape ? "on" : "off")")
            if let warning = workspace.historyWarning { lines.append("History warning: \(warning)") }
        } else {
            lines.append("Project: none open")
        }
        return lines.joined(separator: "\n")
    }

    static func copyToPasteboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report(), forType: .string)
    }

    static func openIssueTracker() {
        copyToPasteboard()
        let url = URL(string: "https://github.com/LeoB914/verso/issues/new?body=Diagnostics%20are%20in%20the%20clipboard.%20Paste%20them%20here.")!
        NSWorkspace.shared.open(url)
    }

    private static var architecture: String {
        var info = utsname()
        uname(&info)
        return withUnsafePointer(to: &info.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { String(cString: $0) }
        }
    }
}