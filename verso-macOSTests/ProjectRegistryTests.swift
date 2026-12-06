import Foundation
import Testing
@testable import Verso

@MainActor
struct ProjectRegistryTests {
    private func makeRegistry(_ folder: TemporaryFolder) -> ProjectRegistry {
        ProjectRegistry(
            registryFile: folder.url.appendingPathComponent("projects.json"),
            legacyConfigFile: folder.url.appendingPathComponent("config.json"),
            migrationMarker: folder.url.appendingPathComponent(".legacy-projects-imported")
        )
    }

    @Test func discoversEveryVisibleSubfolderInTheDefaultDirectory() async throws {
        let folder = try TemporaryFolder()
        try folder.write("Projects/Thesis/main.tex", "")
        try folder.write("Projects/Nested/.verso/project.json", "{}")
        try folder.write("Projects/Notes/readme.txt", "")
        try folder.write("Projects/.Hidden/main.tex", "")
        try folder.write("Projects/Loose.tex", "")
        let registry = makeRegistry(folder)
        let projects = folder.url.appendingPathComponent("Projects", isDirectory: true)

        await registry.discoverProjects(in: projects)
        #expect(registry.entries.map(\.name) == ["Nested", "Notes", "Thesis"])
        #expect(registry.entries.allSatisfy { $0.lastOpened == 0 && $0.addedAt != nil })

        // A second scan must not duplicate entries.
        await registry.discoverProjects(in: projects)
        #expect(registry.entries.count == 3)
    }
}
