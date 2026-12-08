import XCTest
@testable import RiffLoop

@MainActor
final class ScoreMaterialNamesTests: XCTestCase {
    func testRenameFollowsSavedMaterialAndNeverChangesTheImportedFile() async throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ScoreWorkspaceStore(folder: root.appendingPathComponent("Imports"), regionsFolder: root.appendingPathComponent("Regions"))
        let input = root.appendingPathComponent("照片-\(id).jpg")
        let bytes = Data("first".utf8)
        try bytes.write(to: input)
        let copy = try await store.importCopy(from: input)
        let names = ScoreMaterialNames(defaults: defaults)
        let first = try await names.beginEdit(copy)
        let otherWindow = try await names.beginEdit(copy)
        try names.save("  恋人间奏  ", for: first)
        XCTAssertThrowsError(try names.save("其他标题", for: otherWindow))
        XCTAssertEqual(try Data(contentsOf: copy), bytes)
        XCTAssertEqual(try Data(contentsOf: input), bytes)

        let restored = ScoreMaterialNames(defaults: defaults)
        XCTAssertEqual(restored.displayName(for: first.material), "恋人间奏")
        let sibling = try await store.importCopy(from: input)
        let labels = await restored.displayNames(for: [copy, sibling])
        XCTAssertEqual(labels[copy], "恋人间奏")
        XCTAssertEqual(labels[sibling], sibling.lastPathComponent)

        let pending = try await restored.beginEdit(copy)
        try await store.removeCopy(copy)
        XCTAssertEqual(restored.displayName(for: first.material), "恋人间奏")
        try Data("second".utf8).write(to: input)
        let replacement = try await store.importCopy(from: input)
        XCTAssertEqual(replacement, copy)
        XCTAssertThrowsError(try restored.save("失效的改名", for: pending))
        let replacementLabels = await restored.displayNames(for: [replacement])
        XCTAssertEqual(replacementLabels[replacement], input.lastPathComponent)

        try await store.removeCopy(replacement)
        try bytes.write(to: input)
        let reimport = try await store.importCopy(from: input)
        let edit = try await restored.beginEdit(reimport)
        XCTAssertEqual(edit.previousName, "恋人间奏")
        try restored.save("   ", for: edit)
        XCTAssertEqual(ScoreMaterialNames(defaults: defaults).displayName(for: first.material), input.lastPathComponent)
    }

    func testUnrenamedFilesNeedNoDigestAndSortUsesDisplayedNames() async throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let first = URL(fileURLWithPath: "/a.pdf")
        let second = URL(fileURLWithPath: "/b.png")
        let files = [second, first]
        let labels = await ScoreMaterialNames(defaults: defaults).displayNames(for: files) { _ in
            XCTFail("Files without aliases should not be hashed")
            return ""
        }
        XCTAssertEqual(labels, [first: "a.pdf", second: "b.png"])
        XCTAssertEqual(ScoreMaterialNames.sorted(files, by: [first: "第10段", second: "第2段"]), [second, first])
        XCTAssertEqual(ScoreMaterialNames.sorted(files, by: [first: "同名", second: "同名"]), [first, second])
    }
}
