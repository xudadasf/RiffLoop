import Combine
import Foundation

@MainActor
final class ScoreMaterialNames: ObservableObject {
    static let shared = ScoreMaterialNames()
    @Published private(set) var revision = 0

    struct Edit {
        let url: URL
        let material: ScoreSequenceMaterial
        let generation: UUID
        let previousName: String?
    }

    private let defaults: UserDefaults
    private let storageKey = "scoreWorkspace.materialDisplayNames.v1"
    // The physical name and digest also identify saved progress after a copy is removed.
    private var aliases: [String: [String: String]]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        aliases = defaults.dictionary(forKey: storageKey) as? [String: [String: String]] ?? [:]
    }

    func displayName(for material: ScoreSequenceMaterial) -> String {
        aliases[material.name]?[material.sourceDigest] ?? material.name
    }

    func displayNames(for urls: [URL],
                      digest: (URL) async throws -> String = { try await ScoreRegionsStore(source: $0).materialDigest() }) async -> [URL: String] {
        var result: [URL: String] = [:]
        for url in urls {
            if Task.isCancelled { break }
            let name = url.lastPathComponent
            if aliases[name] != nil, let hash = try? await digest(url) {
                result[url] = aliases[name]?[hash] ?? name
            } else {
                result[url] = name
            }
        }
        return result
    }

    static func sorted(_ urls: [URL], by names: [URL: String]) -> [URL] {
        urls.sorted { lhs, rhs in
            let left = names[lhs] ?? lhs.lastPathComponent
            let right = names[rhs] ?? rhs.lastPathComponent
            let order = left.localizedStandardCompare(right)
            return order == .orderedSame ? lhs.lastPathComponent < rhs.lastPathComponent : order == .orderedAscending
        }
    }

    func beginEdit(_ url: URL) async throws -> Edit {
        let generation = ScoreMaterialAccess.synchronized { ScoreMaterialAccess.current(url) }
        let hash = try await ScoreRegionsStore(source: url).materialDigest()
        let material = ScoreSequenceMaterial(name: url.lastPathComponent, sourceDigest: hash)
        return Edit(url: url, material: material, generation: generation, previousName: aliases[material.name]?[hash])
    }

    func save(_ input: String, for edit: Edit) throws {
        let name = edit.material.name
        let hash = edit.material.sourceDigest
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let newName = trimmed.isEmpty || trimmed == name ? nil : trimmed
        try ScoreMaterialAccess.synchronized {
            guard ScoreMaterialAccess.current(edit.url) == edit.generation,
                  FileManager.default.fileExists(atPath: edit.url.path),
                  aliases[name]?[hash] == edit.previousName else { throw ScoreWorkspaceError.sourceChanged }
            guard newName != edit.previousName else { return }
            var entries = aliases[name] ?? [:]
            entries[hash] = newName
            aliases[name] = entries.isEmpty ? nil : entries
            defaults.set(aliases, forKey: storageKey)
        }
        if newName != edit.previousName { revision += 1 }
    }
}
