import XCTest
@testable import RiffLoop

final class GuitarDraftTests: XCTestCase {
    func testConcurrentRecognitionsShareOneMaterialSlotAndDeletingItAllowsANewGeneration() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("drafts")
        let first = GuitarDraftStore(folder: folder), second = GuitarDraftStore(folder: folder)
        let material = ScoreSequenceMaterial(name: "练习.jpg", sourceDigest: String(repeating: "a", count: 64))
        let original = GuitarDraft(sourceMaterials: [material])
        let changedSettings = GuitarDraft(tempo: 80, numerator: 3, sourceMaterials: [material])
        async let a = try? first.createRecognition(original)
        async let b = try? second.createRecognition(changedSettings)
        let outcomes = await [a, b].compactMap { $0 }
        XCTAssertEqual(outcomes.count, 1)
        let id = try XCTUnwrap(outcomes.first)
        let stored = try await first.load(id)
        let stale = try await first.matches(for: material)
        var edited = stored
        edited.title = "已修改"
        try await second.update(edited, id: id, replacing: stored)
        do {
            try await first.removeRecognition(for: material, matching: stale)
            XCTFail("Deletion must not discard edits made since confirmation opened")
        } catch GuitarDraftStoreError.conflict { }

        let practice = GuitarPracticeFileStore(folder: root.appendingPathComponent("GP"),
                                               receipts: root.appendingPathComponent("receipts"), drafts: first)
        let gp = Data([0x50, 0x4b, 0x03, 0x04, 1])
        let published = try await practice.publish(gp, id: id)
        let current = try await first.matches(for: material)
        try await first.removeRecognition(for: material, matching: current)
        try await first.removeRecognition(for: material, matching: current) // idempotent until a new draft exists
        let next = try await first.createRecognition(original)
        XCTAssertNotEqual(next, id)
        do {
            try await first.removeRecognition(for: material, matching: current)
            XCTFail("A delayed deletion must not remove a newly recognized result")
        } catch GuitarDraftStoreError.conflict { }
        do {
            try await first.update(stored, id: id, replacing: edited)
            XCTFail("A stale editor must never recreate deleted progress")
        } catch GuitarDraftStoreError.invalidFile { }
        let newPublication = try await practice.publish(Data([0x50, 0x4b, 0x03, 0x04, 2]), id: next)
        XCTAssertNotEqual(newPublication.url, published.url)
        XCTAssertEqual(try Data(contentsOf: published.url), gp)
        let saved = try await first.matches(for: material)
        XCTAssertEqual(saved.map(\.id), [next])
    }

    func testLegacyProgressKeepsEditedDraftIDsAndSeparatesOtherMaterialSets() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = GuitarDraftStore(folder: root)
        let photo = ScoreSequenceMaterial(name: "练习.jpg", sourceDigest: String(repeating: "a", count: 64))
        let other = ScoreSequenceMaterial(name: photo.name, sourceDigest: String(repeating: "b", count: 64))
        let reference = GuitarSource(name: photo.name, digest: photo.sourceDigest, page: 0,
                                     region: ScoreRegion(x: 0, y: 0, width: 1, height: 1))
        let old = try await store.create(GuitarDraft(bars: [GuitarBar(source: reference)]))
        let latest = try await store.create(GuitarDraft(title: "手动修改", sourceMaterials: [photo]))
        let different = try await store.createRecognition(GuitarDraft(sourceMaterials: [other]))
        let combined = try await store.create(GuitarDraft(sourceMaterials: [photo, other]))
        let blank = try await store.create(GuitarDraft())
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)],
            ofItemAtPath: root.appendingPathComponent("v3-\(old.uuidString).json").path)
        let groups = try await store.singleMaterialProgress()
        let matches = try XCTUnwrap(groups[photo])
        XCTAssertEqual(matches.map(\.id), [latest, old])
        XCTAssertEqual(groups[other]?.map(\.id), [different])
        do {
            try await store.removeHistoricalProgress(for: photo, matching: matches[0])
            XCTFail("The active version cannot be removed as a historical one")
        } catch GuitarDraftStoreError.conflict { }
        try await store.removeHistoricalProgress(for: photo, matching: matches[1])
        try await store.removeRecognition(for: photo, matching: matches)
        let remaining = try await store.listIDs()
        XCTAssertEqual(Set(remaining), Set([blank, combined, different]))
    }

    func testReplacingRecognitionChecksWhichLegacyVersionIsStillActive() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = GuitarDraftStore(folder: root)
        let material = ScoreSequenceMaterial(name: "旧版.pdf", sourceDigest: String(repeating: "c", count: 64))
        let historical = GuitarDraft(title: "旧进度", sourceMaterials: [material])
        let original = GuitarDraft(title: "原来选中的进度", sourceMaterials: [material])
        let olderID = try await store.create(historical), activeID = try await store.create(original)
        let historicalURL = root.appendingPathComponent("v3-\(olderID.uuidString).json")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)],
                                              ofItemAtPath: historicalURL.path)
        let selected = try await store.matches(for: material)
        XCTAssertEqual(selected.first?.id, activeID)
        let regenerated = GuitarDraft(tempo: 120, sourceMaterials: [material])
        try await store.replaceRecognition(regenerated, id: activeID, replacing: original, for: material)
        var recovered = historical
        recovered.title = "恢复旧进度"
        try await store.update(recovered, id: olderID, replacing: historical)
        // Make the recency ordering deterministic even on filesystems with coarse timestamps.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)],
                                              ofItemAtPath: historicalURL.path)
        do {
            try await store.replaceRecognition(original, id: activeID, replacing: regenerated, for: material)
            XCTFail("The formerly active draft cannot be replaced after another version became current")
        } catch GuitarDraftStoreError.conflict { }
        do {
            try await store.removeHistoricalProgress(for: material, matching: selected[1])
            XCTFail("An old history action must not delete the now-active draft")
        } catch GuitarDraftStoreError.conflict { }
        let active = try await store.matches(for: material), kept = try await store.load(activeID)
        XCTAssertEqual(active.first?.id, olderID)
        XCTAssertEqual(kept, regenerated)
    }

    func testMeterUnknownNotesAndStorageRoundTrip() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = GuitarDraftStore(folder: folder)
        var draft = GuitarDraft(tempo: 70, numerator: 3, denominator: 4,
                               bars: [GuitarBar(beats: [GuitarBeat(notes: [GuitarNote(string: 1, fret: nil, review: ["待核对"])]), GuitarBeat(duration: 2)])])
        draft.bars[0].beats[0].notes.append(GuitarNote(string: 2, fret: nil, effects: ["isDead": 1], enteredAsDead: true))
        XCTAssertTrue(draft.isComplete)
        let id = try await store.create(draft)
        let restored = try await store.load(id)
        XCTAssertEqual(restored, draft)
        XCTAssertNil(restored.bars[0].beats[0].notes[0].fret)
        XCTAssertNil(restored.bars[0].beats[0].notes[0].enteredAsDead)
        XCTAssertEqual(restored.bars[0].beats[0].notes[1].enteredAsDead, true)
        draft.bars[0].beats[0].notes[0].fret = 13
        try await store.update(draft, id: id, replacing: restored)
        do { try await store.update(restored, id: id, replacing: restored); XCTFail("Stale editor must not replace current edits") } catch { }
        let current = try await store.load(id)
        XCTAssertEqual(current, draft)
    }

    func testDefaultAndUnevenRhythmRemainEditable() {
        var draft = GuitarDraft()
        XCTAssertTrue(draft.isComplete)
        draft.bars[0].beats.append(GuitarBeat(notes: [GuitarNote(string: 6, fret: 0)]))
        XCTAssertTrue(draft.isValidForStorage)
        XCTAssertFalse(draft.isComplete)
        draft.bars[0].beats[0].notes = [GuitarNote(string: 1, fret: 13), GuitarNote(string: 1, fret: 11)]
        XCTAssertFalse(draft.isValidForStorage)
    }

    func testAllMetersHaveCompleteFallbackWithoutInventedNotes() {
        for numerator in [1,3,4,6,7,12,32] { for denominator in [1,2,4,8,16,32] {
            let settings = ScoreRecognitionSettings(tempo: 100, numerator: numerator, denominator: denominator, tuning: [40,45,50,55,59,64])
            let bar = GuitarDraft.placeholder(settings: settings, source: nil, reason: "未识别")
            let draft = GuitarDraft(numerator: numerator, denominator: denominator, bars: [bar])
            XCTAssertTrue(draft.isComplete)
            XCTAssertEqual(bar.beats.flatMap(\.notes).count, 0)
            XCTAssertEqual(bar.review, ["未识别"])
        } }
    }
}
