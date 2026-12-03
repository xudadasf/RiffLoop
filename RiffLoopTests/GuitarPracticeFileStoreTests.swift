import CryptoKit
import XCTest
@testable import RiffLoop

final class GuitarPracticeFileStoreTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func testExistingGPIsUpdatedInPlaceAndRejectsAStaleSave() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("practice.gp")
        try data(1).write(to: target)
        try await GuitarExistingFile.shared.replace(target, original: data(1), edited: data(2))
        do {
            try await GuitarExistingFile.shared.replace(target, original: data(1), edited: data(3))
            XCTFail("A stale editor overwrote another save")
        } catch GuitarDraftStoreError.conflict { }
        XCTAssertEqual(try GuitarExistingFile.read(target), data(2))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["practice.gp"])
    }
    private func data(_ byte: UInt8) -> Data { Data([0x50,0x4b,0x03,0x04,byte]) }

    func testRepeatedSaveAndTitleChangesHaveOneStableFile() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let gp = root.appendingPathComponent("scores"), receipts = root.appendingPathComponent("receipts")
        let store = GuitarPracticeFileStore(folder: gp, receipts: receipts), id = UUID()
        let first = try await store.publish(data(1), id: id)
        let second = try await store.publish(data(2), id: id)
        let third = try await GuitarPracticeFileStore(folder: gp, receipts: receipts).publish(data(2), id: id)
        XCTAssertEqual(first.url, second.url); XCTAssertEqual(first.url, third.url)
        XCTAssertEqual(try Data(contentsOf: first.url), data(2))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: gp.path).count, 1)
    }

    func testUnownedFileAndExternalEditsAreNeverOverwritten() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let store = GuitarPracticeFileStore(folder: root, receipts: root.appendingPathComponent("receipts"))
        let unownedID = UUID(), unowned = root.appendingPathComponent(GuitarPracticeFileStore.fileName(unownedID))
        try data(9).write(to: unowned)
        do { _ = try await store.publish(data(1), id: unownedID); XCTFail("Must reject an imported file") } catch { }
        XCTAssertEqual(try Data(contentsOf: unowned), data(9))
        let id = UUID(), file = try await store.publish(data(1), id: id).url
        try data(8).write(to: file)
        do { _ = try await store.publish(data(2), id: id); XCTFail("Must preserve external edits") } catch { }
        XCTAssertEqual(try Data(contentsOf: file), data(8))
    }

    @MainActor func testSavingProgressNeverPublishesAndKeepsMaterialAfterDeletingSourceBars() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = GuitarDraftStore(folder: root.appendingPathComponent("drafts"))
        let scores = root.appendingPathComponent("scores")
        let practice = GuitarPracticeFileStore(folder: scores, receipts: root.appendingPathComponent("receipts"), drafts: drafts)
        let saver = GuitarResultSaver(store: drafts, practice: practice)
        let material = ScoreSequenceMaterial(name: "photo.jpg", sourceDigest: String(repeating: "a", count: 64))
        let source = GuitarSource(name: material.name, digest: material.sourceDigest, page: 0,
                                  region: ScoreRegion(x: 0, y: 0, width: 1, height: 1))
        let original = GuitarDraft(bars: [GuitarBar(source: source)])
        let id = try await drafts.create(original)
        let legacyMatches = try await drafts.matches(for: material)
        XCTAssertEqual(legacyMatches.map(\.id), [id])

        let edited = GuitarDraft(title: "手动编辑")
        let valid = try await saver.save(edited, id: id, replacing: original, exportGP: false, publishedHash: nil)
        let url = scores.appendingPathComponent(GuitarPracticeFileStore.fileName(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "Even a valid progress save must not publish")
        let matches = try await drafts.matches(for: material)
        XCTAssertEqual(matches.map(\.id), [id])
        let other = try await drafts.matches(for: .init(name: material.name, sourceDigest: String(repeating: "b", count: 64)))
        XCTAssertTrue(other.isEmpty)
        var invalid = valid.draft
        invalid.bars[0].beats = [GuitarBeat(duration: 4)]
        let held = try await saver.save(invalid, id: id, replacing: valid.draft, exportGP: false, publishedHash: nil)
        XCTAssertNil(held.exportError)
        let prior = try await practice.publish(data(1), id: id)
        let blocked = try await saver.save(held.draft, id: id, replacing: held.draft, exportGP: true, publishedHash: prior.hash)
        XCTAssertNil(blocked.hash)
        XCTAssertNotNil(blocked.exportError)
        XCTAssertEqual(try Data(contentsOf: url), data(1))
        let restored = try await drafts.load(id)
        XCTAssertEqual(restored, held.draft)
        let legacyGP = await practice.editableDocument(for: url)
        XCTAssertNil(legacyGP, "Old GP receipts cannot establish that an independently edited draft matches the GP bytes")
    }

    func testLegacyPublishedGPOpensActualFileAndKeepsReadOnlySourceWhenEdited() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let drafts = GuitarDraftStore(folder: root.appendingPathComponent("drafts"))
        let src = GuitarSource(name: "tab.jpg", digest: String(repeating: "a", count: 64), page: 0,
                               region: ScoreRegion(x: 0, y: 0, width: 1, height: 1))
        let draft = GuitarDraft(bars: [GuitarBar(source: src)])
        let id = try await drafts.create(draft)
        let store = GuitarPracticeFileStore(folder: root.appendingPathComponent("scores"),
                                            receipts: root.appendingPathComponent("receipts"), drafts: drafts)
        let old = try await store.publish(data(1), id: id)
        let before = await store.editableDocument(for: old.url)
        XCTAssertEqual(before?.gpURL, old.url)
        XCTAssertEqual(before?.draft.bars.first?.source, src)
        XCTAssertNil(before?.publishedHash)
        let opened = try XCTUnwrap(before?.referenceGPHash)
        let edited = try await store.replaceReferencedGP(data(2), id: id, original: data(1), expectedHash: opened)
        let reopened = await store.editableDocument(for: old.url)
        XCTAssertEqual(reopened?.referenceGPHash, edited)
        XCTAssertEqual(reopened?.gpURL, old.url)
        XCTAssertEqual(reopened?.draft.bars.first?.source, src)
        do {
            _ = try await store.replaceReferencedGP(data(3), id: id, original: data(1), expectedHash: opened)
            XCTFail("A stale GP editor overwrote the newer file")
        } catch GuitarDraftStoreError.conflict { }
        do {
            _ = try await store.publish(data(3), id: id)
            XCTFail("A source association is not permission to overwrite live GP edits with the draft")
        } catch GuitarDraftStoreError.conflict { }
        XCTAssertEqual(try Data(contentsOf: old.url), data(2))
        try data(4).write(to: old.url)
        let external = await store.editableDocument(for: old.url)
        XCTAssertNil(external, "An unrecognised external file cannot claim the source")
        do {
            _ = try await store.replaceReferencedGP(data(3), id: id, original: data(2), expectedHash: edited)
            XCTFail("External change was overwritten")
        } catch GuitarDraftStoreError.conflict { }
        XCTAssertEqual(try Data(contentsOf: old.url), data(4))
    }

    func testInterruptedReceiptCanRecoverWithoutAnotherFile() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let receipts = root.appendingPathComponent("receipts"), store = GuitarPracticeFileStore(folder: root, receipts: receipts), id = UUID()
        let file = try await store.publish(data(1), id: id).url
        let old = SHA256.hash(data: data(1)).map { String(format: "%02x", $0) }.joined()
        let pending = SHA256.hash(data: data(2)).map { String(format: "%02x", $0) }.joined()
        try JSONEncoder().encode(GuitarPracticeFileStore.Receipt(current: old, pending: pending))
            .write(to: receipts.appendingPathComponent(id.uuidString + ".json"))
        try data(2).write(to: file)
        let recovered = try await store.publish(data(3), id: id)
        XCTAssertEqual(recovered.url, file); XCTAssertEqual(try Data(contentsOf: file), data(3))
    }

    func testOpeningPublishedFileRejectsStaleOrDeletedLibraryEntry() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = GuitarDraftStore(folder: root.appendingPathComponent("drafts"))
        let store = GuitarPracticeFileStore(folder: root.appendingPathComponent("scores"),
                                            receipts: root.appendingPathComponent("receipts"), drafts: drafts)
        let revision = UUID()
        let draft = GuitarDraft(editRevision: revision)
        let id = try await drafts.create(draft)
        let first = try await store.publish(data(1), id: id, draftRevision: revision)
        let document = await store.editableDocument(for: first.url)
        let openedHash = try XCTUnwrap(document?.publishedHash)
        XCTAssertEqual(openedHash, first.hash)
        var progress = draft
        progress.editRevision = UUID()
        progress.title = "未导出的修改"
        try await drafts.update(progress, id: id, replacing: draft)
        let staleLink = await store.editableDocument(for: first.url)
        XCTAssertNil(staleLink, "Opening the GP must read its bytes when the saved progress is newer")
        let second = try await store.publish(data(2), id: id, replacing: openedHash)
        do {
            _ = try await store.publish(data(3), id: id, replacing: openedHash)
            XCTFail("Another editor's saved change was overwritten")
        } catch GuitarDraftStoreError.conflict { }
        XCTAssertEqual(try Data(contentsOf: second.url), data(2))
        try FileManager.default.removeItem(at: second.url)
        do {
            _ = try await store.publish(data(3), id: id, replacing: second.hash)
            XCTFail("A deleted library file was recreated")
        } catch { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.url.path))
        let republished = try await store.publish(data(3), id: id)
        XCTAssertEqual(republished.url, first.url)
        XCTAssertEqual(try Data(contentsOf: first.url), data(3))
    }

    func testCommittedGPAdvancesEditorHashWhenFinalReceiptCannotBeWritten() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let scores = root.appendingPathComponent("scores"), receipts = root.appendingPathComponent("receipts")
        let store = GuitarPracticeFileStore(folder: scores, receipts: receipts)
        let id = UUID(), first = try await store.publish(data(1), id: id)
        let interrupted = GuitarPracticeFileStore(folder: scores, receipts: receipts) { receipt, url in
            guard receipt.pending != nil else { throw CocoaError(.fileWriteOutOfSpace) }
            try receipt.write(to: url)
        }
        let committed = try await interrupted.publish(data(2), id: id, replacing: first.hash)
        XCTAssertEqual(try Data(contentsOf: committed.url), data(2))
        let pending = try JSONDecoder().decode(GuitarPracticeFileStore.Receipt.self,
                                              from: Data(contentsOf: receipts.appendingPathComponent(id.uuidString + ".json")))
        XCTAssertEqual(pending.current, first.hash)
        XCTAssertEqual(pending.pending, committed.hash)
        let next = try await store.publish(data(3), id: id, replacing: committed.hash)
        XCTAssertEqual(try Data(contentsOf: next.url), data(3))
    }

    func testSymlinkCannotReplaceAnotherScore() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original.gp"), id = UUID()
        try data(9).write(to: original)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent(GuitarPracticeFileStore.fileName(id)), withDestinationURL: original)
        let store = GuitarPracticeFileStore(folder: root, receipts: root.appendingPathComponent("receipts"))
        do { _ = try await store.publish(data(2), id: id); XCTFail("Must reject links") } catch { }
        XCTAssertEqual(try Data(contentsOf: original), data(9))
    }

    func testRecognizingChangedSettingsResumesTheSameMaterialAndKeepsItsPublishedFile() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = GuitarDraftStore(folder: root.appendingPathComponent("drafts"))
        let scores = GuitarPracticeFileStore(folder: root.appendingPathComponent("scores"),
                                             receipts: root.appendingPathComponent("receipts"), drafts: drafts)
        var source = GuitarSource(name: "solo.png", digest: String(repeating: "a", count: 64), page: 0,
                                  region: ScoreRegion(x: 0, y: 0, width: 1, height: 0.5))
        let url = root.appendingPathComponent(source.name)
        let original = try GuitarRecognitionIdentity(regions: [.init(url: url, source: source, rotation: 0, gapAfter: 0)],
                                                     settings: .standard)
        let corrected = GuitarDraft(title: "手动核对", bars: [GuitarBar(beats: [GuitarBeat(notes: [GuitarNote(string: 2, fret: 17)])], source: source)])
        let id = try await original.create(corrected, in: drafts)
        let gp = try await scores.publish(data(9), id: id)
        source.region = ScoreRegion(x: 0.1, y: 0, width: 0.8, height: 0.4)
        let changed = try GuitarRecognitionIdentity(regions: [.init(url: url, source: source, rotation: 0, gapAfter: 2)],
                                                    settings: .init(tempo: 80, numerator: 3, denominator: 4, tuning: corrected.tuning))
        let resumed = try await changed.existingID(in: drafts)
        XCTAssertEqual(resumed, id)
        let draft = try await drafts.load(id)
        XCTAssertEqual(draft, corrected)
        try await drafts.remove(id, matching: corrected)
        let nextID = try await changed.create(corrected, in: drafts)
        XCTAssertNotEqual(nextID, id)
        XCTAssertEqual(try Data(contentsOf: gp.url), data(9))
    }

    func testMultiMaterialRecognitionKeepsItsExistingIdentityRules() throws {
        let source = GuitarSource(name: "test.png", digest: String(repeating: "a", count: 64), page: 0,
                                 region: ScoreRegion(x: 0, y: 0, width: 0.5, height: 0.5))
        let first = TabRecognitionRegion(url: URL(fileURLWithPath: "/old/test.png"), source: source, rotation: 0, gapAfter: 0)
        let moved = TabRecognitionRegion(url: URL(fileURLWithPath: "/new/test.png"), source: source, rotation: 0, gapAfter: 0)
        var other = source
        other.name = "second.png"
        let second = TabRecognitionRegion(url: URL(fileURLWithPath: "/old/second.png"), source: other, rotation: 0, gapAfter: 0)
        let id = try GuitarRecognitionIdentity(regions: [first, second], settings: .standard)
        XCTAssertEqual(id, try GuitarRecognitionIdentity(regions: [moved, second], settings: .standard))
        let spaced = TabRecognitionRegion(url: first.url, source: source, rotation: 0, gapAfter: 1)
        XCTAssertNotEqual(id, try GuitarRecognitionIdentity(regions: [spaced, second], settings: .standard))
        let slower = ScoreRecognitionSettings(tempo: 70, numerator: 4, denominator: 4, tuning: [40,45,50,55,59,64])
        XCTAssertNotEqual(id, try GuitarRecognitionIdentity(regions: [first, second], settings: slower))
        var cropped = source; cropped.region = ScoreRegion(id: source.region.id, x: 0.1, y: 0, width: 0.4, height: 0.5)
        let changed = TabRecognitionRegion(url: first.url, source: cropped, rotation: 0, gapAfter: 0)
        XCTAssertNotEqual(id, try GuitarRecognitionIdentity(regions: [changed, second], settings: .standard))
        XCTAssertNotEqual(id, try GuitarRecognitionIdentity(regions: [second, first], settings: .standard))
    }
}
