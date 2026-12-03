import CryptoKit
import Foundation

/// A task explicitly selects its materials; names are unique within the workspace.
struct ScoreSequenceMaterial: Codable, Hashable, Sendable {
    let name: String
    let sourceDigest: String

    var isValid: Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") &&
            sourceDigest.count == 64 && sourceDigest.allSatisfy { "0123456789abcdef".contains($0) }
    }
}

struct ScoreSequenceRegionReference: Codable, Hashable {
    let material: ScoreSequenceMaterial
    let pageIndex: Int
    let rotation: Int
    let regionID: UUID
}

struct ScoreSequenceEntry: Codable, Equatable {
    let number: Int
    let reference: ScoreSequenceRegionReference
    var isSelected: Bool
    var gapAfter: Int
}

/// User-provided settings for a future recognition draft, not inferred values.
struct ScoreRecognitionSettings: Codable, Equatable {
    let tempo: Int
    let numerator: Int
    let denominator: Int
    /// MIDI pitches from the sixth string to the first string.
    let tuning: [Int]

    static let standard = ScoreRecognitionSettings(tempo: 100, numerator: 4, denominator: 4,
                                                   tuning: [40, 45, 50, 55, 59, 64])

    var isValid: Bool {
        (1...999).contains(tempo) && (1...32).contains(numerator) &&
            [1, 2, 4, 8, 16, 32].contains(denominator) &&
            tuning.count == 6 && tuning.allSatisfy { (0...127).contains($0) }
    }

    var tuningText: String {
        guard tuning.allSatisfy({ (0...127).contains($0) }) else { return "" }
        let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        return tuning.map { "\(names[$0 % 12])\($0 / 12 - 1)" }.joined(separator: " ")
    }

    static func parseTuning(_ text: String) -> [Int]? {
        let parts = text.split(whereSeparator: \.isWhitespace)
        guard parts.count == 6 else { return nil }
        let semitones: [Character: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]
        var pitches: [Int] = []
        for part in parts {
            let token = Array(part.uppercased())
            guard let first = token.first, let base = semitones[first], token.count >= 2 else { return nil }
            var offset = 0
            var octaveStart = 1
            if token[1] == "#" || token[1] == "B" {
                offset = token[1] == "#" ? 1 : -1
                octaveStart = 2
            }
            guard octaveStart < token.count, let octave = Int(String(token[octaveStart...])),
                  (-1...9).contains(octave) else { return nil }
            let midi = (octave + 1) * 12 + base + offset
            guard (0...127).contains(midi) else { return nil }
            pitches.append(midi)
        }
        return pitches
    }
}

struct ScoreRecognitionOrder: Equatable {
    let regions: [ScoreSequenceRegionReference]
    /// One gap between each pair; the final region never adds a trailing gap.
    let gaps: [Int]
    let settings: ScoreRecognitionSettings
}

enum ScoreSequenceError: LocalizedError, Equatable {
    case invalidPlan
    case invalidNumber
    case invalidGap
    case invalidSettings
    case duplicateReference
    case noSelectedRegions
    case unreviewedMaterials([String])
    case unresolvedRegions([Int])
    case unregisteredRegions([ScoreSequenceRegionReference])
    case conflict

    var errorDescription: String? {
        self == .conflict ? "此计划已在其他窗口修改或删除，请重新打开。" : nil
    }
}

/// Number identifies a box, while array order identifies its writing position.
struct ScoreSequencePlan: Codable, Equatable {
    let version: Int
    let materials: [ScoreSequenceMaterial]
    private(set) var entries: [ScoreSequenceEntry]
    /// Missing from older plans; use standard values without rewriting them.
    private(set) var recognitionSettings: ScoreRecognitionSettings?
    /// Nil preserves old plans with individually assigned gaps until explicitly unified.
    private(set) var uniformGapAfter: Int?

    init(materials: [ScoreSequenceMaterial], regions: [ScoreSequenceRegionReference]) throws {
        self.version = 1
        self.materials = materials
        self.recognitionSettings = nil
        self.uniformGapAfter = 1
        self.entries = regions.enumerated().map { index, reference in
            ScoreSequenceEntry(number: index + 1, reference: reference, isSelected: true, gapAfter: 1)
        }
        try validate()
    }

    var selectedEntries: [ScoreSequenceEntry] { entries.filter(\.isSelected) }
    var effectiveSettings: ScoreRecognitionSettings { recognitionSettings ?? .standard }

    /// Number comes from the material's saved frame order, even if the user
    /// moved a row to a different writing position in the recognition settings.
    fileprivate func restoringOptions(from saved: Self) throws -> Self {
        guard materials == saved.materials else { throw ScoreSequenceError.invalidPlan }
        let old = Dictionary(uniqueKeysWithValues: saved.entries.map { ($0.reference, $0) })
        if entries.count == old.count && entries.allSatisfy({ old[$0.reference]?.number == $0.number }) {
            return saved
        }
        var result = self
        result.recognitionSettings = saved.recognitionSettings
        result.uniformGapAfter = saved.uniformGapAfter
        for i in result.entries.indices {
            let previous = old[result.entries[i].reference]
            result.entries[i].isSelected = previous?.isSelected ?? true
            result.entries[i].gapAfter = saved.uniformGapAfter ?? previous?.gapAfter ?? 1
        }
        return result
    }

    func validate() throws {
        guard version == 1, recognitionSettings?.isValid != false,
              uniformGapAfter.map({ (0...99).contains($0) }) != false,
              !materials.isEmpty, materials.allSatisfy(\.isValid),
              Set(materials).count == materials.count,
              Set(materials.map(\.name)).count == materials.count,
              Set(entries.map(\.number)).count == entries.count,
              Set(entries.map(\.reference)).count == entries.count,
              entries.allSatisfy({ entry in
                  entry.number > 0 && (0...99).contains(entry.gapAfter) &&
                      entry.reference.pageIndex >= 0 && materials.contains(entry.reference.material)
              }) else { throw ScoreSequenceError.invalidPlan }
    }

    mutating func setRecognitionSettings(_ settings: ScoreRecognitionSettings) throws {
        guard settings.isValid else { throw ScoreSequenceError.invalidSettings }
        recognitionSettings = settings
    }

    /// Entering an existing box number at a writing position swaps the two boxes.
    mutating func assign(number: Int, toPosition position: Int) throws {
        let slots = entries.indices.filter { entries[$0].isSelected }
        guard (0..<slots.count).contains(position),
              let other = slots.firstIndex(where: { entries[$0].number == number }) else {
            throw ScoreSequenceError.invalidNumber
        }
        entries.swapAt(slots[position], slots[other])
    }

    mutating func setSelected(_ selected: Bool, number: Int) throws {
        guard let index = entries.firstIndex(where: { $0.number == number }) else {
            throw ScoreSequenceError.invalidNumber
        }
        entries[index].isSelected = selected
    }

    mutating func setGapAfter(_ gap: Int, number: Int) throws {
        guard (0...99).contains(gap) else { throw ScoreSequenceError.invalidGap }
        guard let index = entries.firstIndex(where: { $0.number == number }) else {
            throw ScoreSequenceError.invalidNumber
        }
        entries[index].gapAfter = gap
        uniformGapAfter = nil
    }

    mutating func setUniformGapAfter(_ gap: Int) throws {
        guard (0...99).contains(gap) else { throw ScoreSequenceError.invalidGap }
        uniformGapAfter = gap
        for index in entries.indices { entries[index].gapAfter = gap }
    }

    /// Newly drawn regions append without changing existing box numbers or order.
    mutating func append(_ references: [ScoreSequenceRegionReference]) throws {
        guard references.allSatisfy({ $0.pageIndex >= 0 && materials.contains($0.material) }) else {
            throw ScoreSequenceError.invalidPlan
        }
        let existing = Set(entries.map(\.reference))
        guard Set(references).count == references.count,
              references.allSatisfy({ !existing.contains($0) }) else {
            throw ScoreSequenceError.duplicateReference
        }
        let maxNumber = entries.map(\.number).max() ?? 0
        guard references.count <= Int.max - maxNumber else { throw ScoreSequenceError.invalidPlan }
        entries.append(contentsOf: references.enumerated().map { index, reference in
            ScoreSequenceEntry(number: maxNumber + index + 1, reference: reference, isSelected: true,
                               gapAfter: uniformGapAfter ?? 1)
        })
    }

    /// The caller supplies an up-to-date snapshot of regions in the chosen files.
    /// Missing selected regions are reported rather than silently omitted.
    func recognitionOrder(available: Set<ScoreSequenceRegionReference>) throws -> ScoreRecognitionOrder {
        try validate()
        let selected = selectedEntries
        guard !selected.isEmpty else { throw ScoreSequenceError.noSelectedRegions }
        let unreviewed = materials.filter { material in
            !entries.contains { $0.reference.material == material }
        }.map(\.name)
        guard unreviewed.isEmpty else { throw ScoreSequenceError.unreviewedMaterials(unreviewed) }
        let missing = selected.filter { !available.contains($0.reference) }.map(\.number)
        guard missing.isEmpty else { throw ScoreSequenceError.unresolvedRegions(missing) }
        // A newly drawn box in a chosen material needs an explicit place (or
        // exclusion) in the plan; otherwise a later conversion would omit it.
        let registered = Set(entries.map(\.reference))
        let newRegions = available.filter {
            materials.contains($0.material) && !registered.contains($0)
        }.sorted {
            let left = materials.firstIndex(of: $0.material) ?? materials.count
            let right = materials.firstIndex(of: $1.material) ?? materials.count
            if left != right { return left < right }
            if $0.pageIndex != $1.pageIndex { return $0.pageIndex < $1.pageIndex }
            if $0.rotation != $1.rotation { return $0.rotation < $1.rotation }
            return $0.regionID.uuidString < $1.regionID.uuidString
        }
        guard newRegions.isEmpty else { throw ScoreSequenceError.unregisteredRegions(newRegions) }
        return ScoreRecognitionOrder(regions: selected.map(\.reference),
                                     gaps: selected.dropLast().map { uniformGapAfter ?? $0.gapAfter },
                                     settings: effectiveSettings)
    }
}

/// Plans are separate from the source material and the practice library.
actor ScoreSequenceStore {
    private let fileURL: URL
    private var baseline: ScoreSequencePlan?

    init(id: UUID, folder: URL? = nil) {
        fileURL = Self.planFolder(folder).appendingPathComponent(id.uuidString + ".json")
    }

    static func openShortcut(_ current: ScoreSequencePlan, folder: URL? = nil) async throws
        -> (store: ScoreSequenceStore, plan: ScoreSequencePlan, isSaved: Bool) {
        try current.validate()
        guard current.materials.count == 1, let material = current.materials.first else { throw ScoreSequenceError.invalidPlan }
        let key = "RiffLoop/material-plan/v1/" + material.sourceDigest + "/" + material.name.precomposedStringWithCanonicalMapping
        let bytes = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
        let store = ScoreSequenceStore(id: NSUUID(uuidBytes: bytes) as UUID, folder: folder)
        guard let saved = try await store.load() else { return (store, current, false) }
        let plan = try current.restoringOptions(from: saved)
        return (store, plan, plan == saved)
    }

    /// Ignore arbitrary files and links; a corrupt plan remains visible and load reports the error.
    static func listIDs(folder: URL? = nil) throws -> [UUID] {
        let root = planFolder(folder)
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        ).compactMap { url -> UUID? in
            let name = url.lastPathComponent
            guard name.hasSuffix(".json"),
                  let id = UUID(uuidString: String(name.dropLast(5))),
                  name == id.uuidString + ".json",
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            return id
        }.sorted { $0.uuidString < $1.uuidString }
    }

    private static func planFolder(_ folder: URL?) -> URL {
        folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ScoreWorkspace/Plans", isDirectory: true)
    }

    func load() throws -> ScoreSequencePlan? {
        baseline = try readPlan()
        return baseline
    }

    private func readPlan() throws -> ScoreSequencePlan? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let plan: ScoreSequencePlan
        do {
            plan = try JSONDecoder().decode(ScoreSequencePlan.self, from: Data(contentsOf: fileURL))
        } catch {
            throw ScoreSequenceError.invalidPlan
        }
        try plan.validate()
        return plan
    }

    func save(_ plan: ScoreSequencePlan) throws {
        try plan.validate()
        try ScoreMaterialAccess.synchronized {
            guard try readPlan() == baseline else { throw ScoreSequenceError.conflict }
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(plan).write(to: fileURL, options: [.atomic])
            baseline = plan
        }
    }

    /// Delete this task only; materials and other tasks are not touched.
    func delete() throws {
        try ScoreMaterialAccess.synchronized {
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
            let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw ScoreSequenceError.invalidPlan
            }
            try FileManager.default.removeItem(at: fileURL)
        }
    }
}
