import Foundation
import Testing
@testable import Ghostty

/// His tabs must survive the power going out, more than once, at the worst moment (2026-12-17).
struct TabAutosaveTests {
    typealias Model = ClaudeTabSnapshotModel
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    static let open: Set<String> = ["tab:1", "tab:2"]

    static func live(_ id: String, tab: String, title: String? = nil) -> Model.Live {
        .init(sessionID: id, tabKey: "tab:" + tab, cwd: "/Users/test", title: title ?? id)
    }

    /// Launch 1: a and b run. Then the power goes.
    static func launchOne() -> Model {
        var model = Model()
        model.update(live: [live("a", tab: "1"), live("b", tab: "2")], openTabKeys: open,
                     seenThisLaunch: ["a", "b"], launch: 1, now: t0)
        return model
    }

    static func boot(_ model: inout Model) {
        model.update(live: [], openTabKeys: ["tab:new"], seenThisLaunch: [],
                     launch: (model.launch ?? 0) + 1, now: t0)
    }

    static func offered(_ model: Model) -> [String] { model.toRestore(running: [], now: t0).map(\.sessionID) }

    /// CamReel, 15:58 → 16:34: he clicked restore, its `claude` never reported running, power cut.
    @Test func aRestoredConversationThatNeverReportedRunningSurvivesTheNextReboot() {
        var model = Self.launchOne()
        Self.boot(&model)
        model.markRestored(["a", "b"], launch: 2, now: Self.t0)
        model.update(live: [Self.live("a", tab: "1")], openTabKeys: Self.open,
                     seenThisLaunch: ["a"], launch: 2, now: Self.t0)
        Self.boot(&model)
        #expect(Self.offered(model) == ["a", "b"])
    }

    @Test func powerCutsBeforeHeIsBackAtTheDeskLoseNothing() {
        var model = Self.launchOne()
        for _ in 0..<5 { Self.boot(&model) }
        #expect(Self.offered(model) == ["a", "b"])
    }

    /// The 12-16 rule still holds: a launch he USED without taking b back ends the offer of b.
    @Test func aConversationHeLeftAloneForAWholeUsedLaunchIsStillDropped() {
        var model = Self.launchOne()
        Self.boot(&model)
        model.update(live: [Self.live("a", tab: "1")], openTabKeys: Self.open,
                     seenThisLaunch: ["a"], launch: 2, now: Self.t0)
        Self.boot(&model)
        #expect(Self.offered(model) == ["a"])
    }

    @Test func theSpinnerAndTheClockAreNotAChangeButARenameIs() {
        func model(_ title: String, at time: TimeInterval) -> Model {
            var model = Model()
            model.update(live: [Self.live("a", tab: "1", title: title)], openTabKeys: Self.open,
                         seenThisLaunch: ["a"], launch: 1, now: Self.t0.addingTimeInterval(time))
            return model
        }
        #expect(model("✳ rounds", at: 0).content == model("◐ rounds", at: 5).content)
        #expect(model("✳ rounds", at: 0).content != model("✳ reef", at: 0).content)
    }

    // MARK: - The file itself

    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("tabs.json")
    }

    private func read(_ url: URL) -> (value: Model, usedPrevious: Bool)? {
        DurableFile.read(url) { try JSONDecoder().decode(Model.self, from: $0) }
    }

    @Test func aFileEmptiedByAPowerCutFallsBackToTheVersionBefore() throws {
        let url = try scratch()
        let first = Self.launchOne()
        try DurableFile.write(JSONEncoder().encode(first), to: url)
        try DurableFile.write(JSONEncoder().encode(Model()), to: url)
        #expect(read(url)?.value == Model())
        try Data().write(to: url)                                   // what a power cut can leave
        let found = read(url)
        #expect(found?.value == first && found?.usedPrevious == true)
        // Saving again must not replace the good copy with the damaged one.
        try DurableFile.write(JSONEncoder().encode(first), to: url)
        #expect(read(url)?.usedPrevious == false)
        try FileManager.default.removeItem(at: url)
        #expect(read(url)?.value == first)
    }

    @Test func aWriteThatCannotHappenSaysSo() throws {
        let file = try scratch()
        try Data("x".utf8).write(to: file)
        #expect(throws: (any Error).self) {
            try DurableFile.write(Data("y".utf8), to: file.appendingPathComponent("tabs.json"))
        }
    }
}
