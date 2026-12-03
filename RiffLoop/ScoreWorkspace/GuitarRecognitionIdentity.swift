import CryptoKit
import Foundation

enum GuitarRecognitionIdentity: Equatable {
    case material(ScoreSequenceMaterial)
    case arrangement(UUID)

    init(regions: [TabRecognitionRegion], settings: ScoreRecognitionSettings) throws {
        let materials = Set(regions.map { ScoreSequenceMaterial(name: $0.source.name, sourceDigest: $0.source.digest) })
        if materials.count == 1, let material = materials.first {
            self = .material(material)
        } else {
            self = .arrangement(try Self.id(regions: regions, settings: settings))
        }
    }

    func existingID(in store: GuitarDraftStore) async throws -> UUID? {
        switch self {
        case let .material(material): return try await store.matches(for: material).first?.id
        case let .arrangement(id): return try await store.listIDs().contains(id) ? id : nil
        }
    }

    func create(_ draft: GuitarDraft, in store: GuitarDraftStore) async throws -> UUID {
        switch self {
        case let .material(material):
            guard Set(draft.materials) == [material] else { throw GuitarDraftStoreError.invalidDraft }
            return try await store.createRecognition(draft)
        case let .arrangement(id): return try await store.create(draft, id: id)
        }
    }

    func replace(_ draft: GuitarDraft, id: UUID, replacing expected: GuitarDraft, in store: GuitarDraftStore) async throws {
        switch self {
        case let .material(material):
            try await store.replaceRecognition(draft, id: id, replacing: expected, for: material)
        case .arrangement:
            try await store.update(draft, id: id, replacing: expected)
        }
    }

    private struct Input: Encodable {
        let source: GuitarSource
        let rotation: Int
        let gapAfter: Int
    }
    private struct Request: Encodable {
        let version: Int = 1
        let inputs: [Input]
        let settings: ScoreRecognitionSettings
    }
    /// A multi-material arrangement keeps its original export and draft ID.
    private static func id(regions: [TabRecognitionRegion], settings: ScoreRecognitionSettings) throws -> UUID {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let request = Request(inputs: regions.map { Input(source: $0.source, rotation: $0.rotation, gapAfter: $0.gapAfter) }, settings: settings)
        let hex = SHA256.hash(data: try encoder.encode(request)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let c = Array(hex)
        return UUID(uuidString: String(c[0..<8]) + "-" + String(c[8..<12]) + "-" + String(c[12..<16]) + "-" + String(c[16..<20]) + "-" + String(c[20..<32]))!
    }
}
