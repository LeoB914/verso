import Foundation
import Testing
@testable import Verso

@MainActor
struct ProjectIgnoreTests {
    private func makeRegistry(_ folder: TemporaryFolder) -> ProjectRegistry {
        ProjectRegistry(
            registryFile: folder.url.appendingPathComponent("projects.json"),
            legacyConfigFile: folder.url.appendingPathComponent("config.json"),
            migrationMarker: folder.url.appendingPathComponent(".legacy-projects-imported")
        )
    }

    @Test func removedFoldersStayRemovedDuringDiscovery() async throws {
        let folder = try TemporaryFolder()
        try folder.write("Projects/Thesis/main.tex", "")
        let projects = folder.url.appendingPathComponent("Projects", isDirectory: true)
        let registry = makeRegistry(folder)
        await registry.discoverProjects(in: projects)
        let path = try #require(registry.entries.first?.path)
        #expect(registry.entries.count == 1)

        registry.remove(path)
        await registry.discoverProjects(in: projects)
        #expect(registry.entries.isEmpty)

        // The ignore list survives a reload, and opening the folder brings it back.
        let reloaded = makeRegistry(folder)
        await reloaded.discoverProjects(in: projects)
        #expect(reloaded.entries.isEmpty)
        reloaded.register(path)
        #expect(reloaded.entries.map(\.path) == [path])
    }
}
