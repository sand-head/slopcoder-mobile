// The Storage page: its contract, its figures and sentences, the states it can
// be in, and the polling while a measurement runs.
//
// `Fixtures/storage-report.recorded.json` is the server's own output — a copy
// of `tests/fixtures/storage-report.json` in slopcoder, written by its
// serializer and pinned by `StorageReportTests` there — and its values are
// pinned here. JSON composed from the contract
// (`Fixtures/storage-report.composed.json`) covers what it does not: more
// than six parts, an "other", a field from a newer server.

import Foundation
import Testing
@testable import SlopcoderCore

private let gib = 1024 * 1024 * 1024

private func composedReport() throws -> StorageReport {
    try Wire.decode(StorageReport.self, from: fixture("storage-report.composed.json"))
}

private func recordedReport() throws -> StorageReport {
    try Wire.decode(StorageReport.self, from: fixture("storage-report.recorded.json"))
}

private func composedBody() -> String {
    (try? String(decoding: fixture("storage-report.composed.json"), as: UTF8.self)) ?? ""
}

@Suite struct StorageRecordedTests {
    let morning = TimeContext.fixed("2026-11-30T10:00:00Z")

    /// The server's report, value by value.
    @Test func readsTheRecordedReport() throws {
        let report = try recordedReport()
        #expect(report.measuredAt == "2026-11-30T09:41:00+00:00")
        #expect(report.measuring == false)
        #expect(report.totalBytes == 32_040_000_000)
        #expect(report.disk == StorageDisk(label: "Docker data (/var/lib/docker)", totalBytes: 499_963_174_912, freeBytes: 61_203_456_000))
        #expect(report.diskProblem == nil)
        #expect(report.categories.map(\.key) == [
            "shared-workspaces", "session-workspaces", "sandbox-containers", "sandbox-images", "database", "review-cache",
        ])
        #expect(report.categories.map(\.bytes) == [3_850_000_000, 5_000_000_000, 1_920_000_000, 18_400_000_000, 2_870_000_000, 0])
        #expect(report.categories.map(\.approximate) == [false, true, false, true, false, false])
        #expect(report.categories.map(\.items.count) == [2, 2, 2, 2, 6, 0])
        // What sums to the total is the categories, measured independently.
        #expect(report.categories.reduce(0) { $0 + $1.bytes } == report.totalBytes)

        // The escapes the server's serializer writes: ', —, ·.
        let shared = report.categories[0]
        #expect(shared.label == "Shared workspaces")
        #expect(shared.description == "Each user's persistent home, mounted at /workspace/home in every session they run.")
        #expect(shared.items[0] == StorageItem(label: "Ada Lovelace", detail: "slopcoder-home-0193a1b200007000800000000000a0a0", bytes: 3_200_000_000, rootId: "home:0193a1b200007000800000000000a0a0"))
        #expect(report.categories[2].description?.contains("outside the workspace — installed tools and caches —") == true)
        #expect(report.categories[4].items[0] == StorageItem(label: "Transcripts", detail: "AgentEvents · about 1,204,311 rows", bytes: 1_610_000_000))

        // Approximate and with a problem at once: a partial figure.
        let sessions = report.categories[1]
        #expect(sessions.approximate)
        #expect(sessions.problem == "Docker did not report a size for 1 of 3 volumes; their volume driver may not support it.")
        #expect(sessions.items[1] == StorageItem(label: "Deleted session", detail: "slopcoder-ws-0193a1b21111700080000000000000dd", bytes: 900_000_000, rootId: "ws:0193a1b21111700080000000000000dd"))
        // Approximate without a problem: images that share layers.
        #expect(report.categories[3].approximate && report.categories[3].problem == nil)
        // Browsable: each owner's home and each session's workspace, a deleted
        // session's leftover volume included; nothing else.
        #expect(report.categories[0].items.map(\.rootId) == ["home:0193a1b200007000800000000000a0a0", "home:0193a1b200007000800000000000b0b0"])
        #expect(sessions.items.map(\.rootId) == ["ws:0193a1b2111170008000000000000001", "ws:0193a1b21111700080000000000000dd"])
        #expect(report.categories.dropFirst(2).allSatisfy { $0.items.allSatisfy { $0.rootId == nil } })
        // Nothing, and why.
        let review = report.categories[5]
        #expect(review.bytes == 0 && review.items.isEmpty && !review.approximate)
        #expect(review.problem == "Could not be measured: Access to the path '/tmp/slopcoder-review-cache' is denied.")
    }

    @Test func breaksTheRecordedReportDown() throws {
        let report = try recordedReport()
        #expect(StorageWords.total(report) == "about 29.8 GB")
        let slices = StorageWords.slices(report)
        // The review cache has nothing to draw; it keeps its card for its problem.
        #expect(slices.map(\.key) == ["shared-workspaces", "session-workspaces", "sandbox-containers", "sandbox-images", "database"])
        #expect(slices.map(\.slot) == [0, 1, 2, 3, 4])
        #expect(slices.map(\.percent) == ["12%", "16%", "6%", "57%", "9%"])
        #expect(slices.map(\.size) == ["3.6 GB", "about 4.7 GB", "1.8 GB", "about 17.1 GB", "2.7 GB"])
        #expect(StorageWords.ranked(report).map(\.key) == ["sandbox-images", "session-workspaces", "shared-workspaces", "database", "sandbox-containers"])
        #expect(StorageWords.slot(report, at: 5) == 5)
        #expect(StorageWords.others(report).last?.key == "review-cache")

        let shared = try #require(StorageWords.sharedWorkspaces(report))
        #expect(StorageWords.sharedSummary(shared) == "2 owners · 3.6 GB")
        #expect(StorageShare.percent(shared.items[0].bytes, of: shared.bytes) == "83%")
        #expect(ByteSize.format(shared.items[1].bytes) == "619.9 MB")

        #expect(StorageWords.accessibility(slices[1], problem: report.categories[1].problem)
            == "Session workspaces, about 4.7 GB, 16%. Docker did not report a size for 1 of 3 volumes; their volume driver may not support it.")
        #expect(StorageWords.problemLine(report.categories[5].problem ?? "")
            == "Could not be measured: Access to the path '/tmp/slopcoder-review-cache' is denied.")
    }

    /// 88% used with 57 GB free: past 80%, short of 90% and of 10 GB — filling up.
    @Test func readsTheRecordedDisk() throws {
        let report = try recordedReport()
        let disk = try #require(report.disk)
        #expect(StorageWords.fullness(disk) == .filling)
        #expect(StorageWords.diskHeadline(disk) == "88% full")
        #expect(StorageWords.diskSummary(disk) == "57.0 GB free of 465.6 GB")
        #expect(StorageWords.diskUse(disk, slopcoderBytes: report.totalBytes) == "408.6 GB used · slopcoder is 7% of it")
        #expect(StorageWords.diskWarning(disk) == "The disk is filling up: 57.0 GB left.")
        #expect(StorageWords.diskMissing(report) == nil)
        #expect(StorageWords.diskAccessibility(disk, slopcoderBytes: report.totalBytes)
            == "Docker data (/var/lib/docker), 88% full: 57.0 GB free of 465.6 GB. 408.6 GB used · slopcoder is 7% of it. The disk is filling up: 57.0 GB left.")
        let meter = StorageWords.meter(disk, slopcoderBytes: report.totalBytes)
        #expect(abs(meter.slopcoder - 0.0641) < 0.001)
        #expect(abs(meter.free - 0.1224) < 0.001)
    }

    @Test func saysWhenTheRecordedReportWasMeasured() throws {
        var report = try recordedReport()
        #expect(StorageWords.measured(report, in: morning) == "measured 19m ago")
        report.measuring = true
        #expect(StorageWords.measured(report, in: morning) == "measuring again · last measured 19m ago")
    }

    /// The server's first read ever: measuring, nothing measured, the disk already read.
    @MainActor
    @Test func showsTheDiskBeforeTheFirstMeasurement() async throws {
        let recorded = try recordedReport()
        let first = StorageReport(measuring: true, disk: recorded.disk)
        let body = String(decoding: try Wire.encode(first), as: UTF8.self)
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: RoutedTransport { _ in (200, body) })
        let model = StorageModel(seam: { seam }, sleep: { _ in })
        await model.load()
        #expect(model.phase == .measuringFirst)
        #expect(model.report?.disk == recorded.disk)
        #expect(model.polls)
        // Its share of the disk is not known yet, and is not said to be nothing.
        let disk = try #require(model.report?.disk)
        #expect(StorageWords.diskUse(disk, slopcoderBytes: nil) == "408.6 GB used")
        #expect(StorageWords.measured(try #require(model.report), in: morning) == "measuring now")
    }

    /// No disk: the server's reason, in its place.
    @Test func saysWhyThereIsNoDisk() throws {
        let report = try Wire.decode(StorageReport.self, from: Data(#"""
        {"measuredAt": null, "measuring": true, "totalBytes": 0, "disk": null, "categories": [],
         "diskProblem": "Set SlopCoder:Storage:DiskPath to a path on the Docker data filesystem."}
        """#.utf8))
        #expect(report.diskProblem == "Set SlopCoder:Storage:DiskPath to a path on the Docker data filesystem.")
        #expect(StorageWords.diskMissing(report) == "How full the disk is is not known. Set SlopCoder:Storage:DiskPath to a path on the Docker data filesystem.")
        // An older server sends neither, and nothing is said.
        #expect(StorageWords.diskMissing(StorageReport()) == nil)
    }
}

@Suite struct StorageContractTests {
    @Test func readsTheComposedReport() throws {
        let report = try composedReport()
        #expect(report.measuredAt == "2026-11-30T11:55:00+00:00")
        #expect(report.measuring == false)
        #expect(report.totalBytes == 50 * gib)
        #expect(report.disk == StorageDisk(label: "/srv/slopcoder", totalBytes: 1_000_204_886_016, freeBytes: 431_245_000_000))
        #expect(report.categories.map(\.key) == ["shared-workspaces", "session-workspaces", "database", "docker-images", "logs", "other", "empty"])
        let shared = report.categories[0]
        #expect(shared.isSharedWorkspaces)
        #expect(shared.items == [
            StorageItem(label: "ada", detail: "Ada Lovelace", bytes: 15 * gib),
            StorageItem(label: "grace", detail: nil, bytes: 5 * gib),
        ])
        // Absent and null read the same; a field from a newer server is ignored.
        #expect(report.categories[1].description == nil)
        #expect(report.categories[3].approximate && report.categories[3].problem == "Docker did not answer in time.")
        #expect(report.categories[3].description == nil)
        #expect(report.categories[4].bytes == 2 * gib)
    }

    /// Nothing an older or newer server sends can fail the page.
    @Test func survivesWhatItDidNotExpect() throws {
        let empty = try Wire.decode(StorageReport.self, from: Data("{}".utf8))
        #expect(empty == StorageReport())
        let odd = try Wire.decode(StorageReport.self, from: Data(#"""
        {"measuredAt": "", "measuring": "yes", "totalBytes": -5, "disk": 7,
         "categories": [{"key": 3, "bytes": 1.0e3, "items": [{"bytes": "big"}]}]}
        """#.utf8))
        #expect(odd.measuredAt == nil && odd.measuring == false && odd.totalBytes == 0 && odd.disk == nil)
        #expect(odd.categories == [StorageCategory(key: "", bytes: 1000, items: [StorageItem()])])
        #expect(StorageDisk(totalBytes: 10, freeBytes: 50).usedBytes == 0)
    }

    @Test func readsWhoIsSignedIn() throws {
        let me = try Wire.decode(CurrentUser.self, from: Data(#"{"userName":"ada","displayName":"Ada","isAdmin":true}"#.utf8))
        #expect(me == CurrentUser(userName: "ada", displayName: "Ada", isAdmin: true))
        // Not said is not an admin.
        #expect(try Wire.decode(CurrentUser.self, from: Data(#"{"userName":"ada"}"#.utf8)).isAdmin == false)
    }
}

@Suite struct StorageSeamTests {
    func seam(_ transport: FakeTransport) -> Seam { Seam(baseUrl: "https://s", apiKey: "k", transport: transport) }

    @Test func asksForTheReportAndTellsTheRefusalsApart() async throws {
        let transport = FakeTransport(.json(200, composedBody()), .json(403, ""), .json(404, ""), .json(200, "<html>"))
        let seam = seam(transport)
        guard case .report(let report) = try await seam.storage() else { Issue.record("no report"); return }
        #expect(report.totalBytes == 50 * gib)
        #expect(transport.url(0) == "https://s/api/seam/admin/storage?refresh=false")
        #expect(try await seam.storage(refresh: true) == .notAdmin)
        #expect(transport.url(1) == "https://s/api/seam/admin/storage?refresh=true")
        #expect(try await seam.storage() == .unsupported)
        await #expect(throws: SeamError.self) { try await seam.storage() }
    }

    @Test func asksWhoIsSignedIn() async throws {
        let transport = FakeTransport(.json(200, #"{"userName":"ada","displayName":"Ada","isAdmin":true}"#), .json(404, ""))
        let seam = seam(transport)
        #expect(try await seam.currentUser()?.isAdmin == true)
        #expect(transport.url(0) == "https://s/api/seam/me")
        #expect(try await seam.currentUser() == nil)
    }
}

@Suite struct ByteSizeTests {
    @Test func printsBinaryUnitsAsTheAppDoes() {
        #expect(ByteSize.format(0) == "0 bytes")
        #expect(ByteSize.format(1) == "1 byte")
        #expect(ByteSize.format(1023) == "1023 bytes")
        #expect(ByteSize.format(1024) == "1 KB")
        #expect(ByteSize.format(12 * 1024 + 700) == "13 KB")
        #expect(ByteSize.format(1024 * 1024) == "1.0 MB")
        #expect(ByteSize.format(3 * gib + gib / 5) == "3.2 GB")
        #expect(ByteSize.format(1024 * gib) == "1.0 TB")
        #expect(ByteSize.format(-4) == "0 bytes")
        #expect(ByteSize.format(2 * gib, approximate: true) == "about 2.0 GB")
        #expect(ByteSize.format(2 * gib, approximate: false) == "2.0 GB")
    }

    /// Never "1024 KB" or "1024.0 MB": a figure that rounds up to a whole next
    /// unit is said in it.
    @Test func roundsUpIntoTheNextUnit() {
        #expect(ByteSize.format(1024 * 1024 - 100) == "1.0 MB")
        #expect(ByteSize.format(1024 * 1024 - 600) == "1023 KB")
        #expect(ByteSize.format(gib - 1024) == "1.0 GB")
    }

    /// The same figure an attachment's size is printed with, everywhere both speak.
    @Test func agreesWithTheAttachmentSize() {
        for size in [1024, 50_000, 1024 * 1024, 5_500_000, 123_456_789] {
            #expect(ByteSize.format(size) == Media.megabytes(size), "\(size)")
        }
    }
}

@Suite struct StorageWordTests {
    let noon = TimeContext.fixed("2026-11-30T12:00:00Z")

    @Test func breaksTheTotalDownInFixedSlots() throws {
        let report = try composedReport()
        let slices = StorageWords.slices(report)
        // Nothing for an empty category; "other" is grey whatever its position.
        #expect(slices.map(\.key) == ["shared-workspaces", "session-workspaces", "database", "docker-images", "logs", "other"])
        #expect(slices.map(\.slot) == [0, 1, 2, 3, 4, nil])
        #expect(slices.map(\.percent) == ["40%", "30%", "4%", "20%", "4%", "2%"])
        #expect(slices[3].size == "about 10.0 GB")
        // Ranked largest first; the colour goes with the category, not the rank.
        let ranked = StorageWords.ranked(report)
        #expect(ranked.map(\.key) == ["shared-workspaces", "session-workspaces", "docker-images", "database", "logs", "other"])
        #expect(ranked[2].slot == 3)
        #expect(StorageWords.total(report) == "about 50.0 GB")
    }

    @Test func neverCyclesTheColours() {
        let categories = (0..<8).map { StorageCategory(key: "k\($0)", label: "K\($0)", bytes: 10) }
        let slices = StorageWords.slices(StorageReport(totalBytes: 80, categories: categories))
        #expect(slices.map(\.slot) == [0, 1, 2, 3, 4, 5, nil, nil])
    }

    @Test func putsTheSharedWorkspacesFirst() throws {
        let report = try composedReport()
        let shared = try #require(StorageWords.sharedWorkspaces(report))
        #expect(StorageWords.sharedSummary(shared) == "2 owners · 20.0 GB")
        #expect(StorageWords.others(report).map(\.key) == ["session-workspaces", "database", "docker-images", "logs", "other", "empty"])
        #expect(StorageWords.sharedWorkspaces(StorageReport()) == nil)
    }

    @Test func saysWhenItWasMeasured() throws {
        var report = try composedReport()
        #expect(StorageWords.measured(report, in: noon) == "measured 5m ago")
        report.measuring = true
        #expect(StorageWords.measured(report, in: noon) == "measuring again · last measured 5m ago")
        #expect(StorageWords.measured(StorageReport(measuring: true), in: noon) == "measuring now")
        #expect(StorageWords.measured(StorageReport(), in: noon) == "not measured yet")
    }

    @Test func readsTheDisk() throws {
        let report = try composedReport()
        let disk = try #require(report.disk)
        #expect(StorageWords.diskHeadline(disk) == "57% full")
        #expect(StorageWords.diskSummary(disk) == "401.6 GB free of 931.5 GB")
        #expect(StorageWords.diskUse(disk, slopcoderBytes: report.totalBytes) == "529.9 GB used · slopcoder is 9% of it")
        let meter = StorageWords.meter(disk, slopcoderBytes: report.totalBytes)
        #expect(abs(meter.slopcoder - 0.0537) < 0.001)
        #expect(abs(meter.free - 0.4312) < 0.001)
        #expect(abs(meter.slopcoder + meter.otherUsed + meter.free - 1) < 1e-9)
        // More than the disk says is used is held to what is used.
        let over = StorageWords.meter(StorageDisk(totalBytes: 100, freeBytes: 90), slopcoderBytes: 500)
        #expect(over.slopcoder == 0.1 && over.otherUsed == 0)
        #expect(StorageWords.fullness(disk) == .comfortable)
        #expect(StorageWords.diskWarning(disk) == nil)
        #expect(StorageWords.diskAccessibility(disk, slopcoderBytes: report.totalBytes)
            == "/srv/slopcoder, 57% full: 401.6 GB free of 931.5 GB. 529.9 GB used · slopcoder is 9% of it.")
    }

    /// Filling is 80% used or under 25 GB free; nearly full is 90% or under
    /// 10 GB; full is 98% or under 1 GB.
    @Test func saysWhenTheDiskIsNearlyFull() {
        let big = 4 * 1024 * gib
        #expect(StorageWords.fullness(StorageDisk(totalBytes: 200 * gib, freeBytes: 41 * gib)) == .comfortable)
        #expect(StorageWords.fullness(StorageDisk(totalBytes: 200 * gib, freeBytes: 40 * gib)) == .filling)
        #expect(StorageWords.fullness(StorageDisk(totalBytes: 100 * gib, freeBytes: 11 * gib)) == .filling)
        #expect(StorageWords.fullness(StorageDisk(totalBytes: 100 * gib, freeBytes: 10 * gib)) == .nearlyFull)
        // A large disk is filling by its share alone; 24 GB free of a small one is filling.
        #expect(StorageWords.fullness(StorageDisk(totalBytes: big, freeBytes: big / 5 + gib)) == .comfortable)
        #expect(StorageWords.fullness(StorageDisk(totalBytes: big, freeBytes: big / 5)) == .filling)
        #expect(StorageWords.fullness(StorageDisk(totalBytes: 60 * gib, freeBytes: 24 * gib)) == .filling)
        #expect(StorageWords.fullness(StorageDisk(totalBytes: big, freeBytes: big / 10)) == .nearlyFull)
        // A small disk is nearly full by the amount before the share.
        #expect(StorageWords.fullness(StorageDisk(totalBytes: 64 * gib, freeBytes: 9 * gib)) == .nearlyFull)
        #expect(StorageWords.fullness(StorageDisk(totalBytes: big, freeBytes: big / 50)) == .full)
        #expect(StorageWords.fullness(StorageDisk(totalBytes: 20 * gib, freeBytes: gib - 1)) == .full)
        #expect(StorageWords.fullness(StorageDisk()) == .comfortable)

        #expect(StorageWords.diskWarning(StorageDisk(totalBytes: 100 * gib, freeBytes: 8 * gib))
            == "The disk is nearly full: 8.0 GB left. Sessions, builds and the database start failing when it runs out.")
        #expect(StorageWords.diskWarning(StorageDisk(totalBytes: 100 * gib, freeBytes: 512 * 1024 * 1024))
            == "The disk is full: 512.0 MB left. Sessions, builds and the database fail until space is freed.")
    }

    @Test func saysAProblemInWords() {
        let slice = StorageWords.slices(StorageReport(totalBytes: 10, categories: [StorageCategory(key: "a", label: "Images", bytes: 10, approximate: true)]))[0]
        #expect(StorageWords.accessibility(slice) == "Images, about 10 bytes, 100%")
        #expect(StorageWords.accessibility(slice, problem: "Docker did not answer.") == "Images, about 10 bytes, 100%. Docker did not answer.")
        #expect(StorageShare.percent(1, of: 1000) == "<1%")
        #expect(StorageShare.percent(0, of: 0) == "0%")
    }
}

@Suite struct SettingsHubTests {
    @Test func groupsThePagesAndShowsStorageOnlyToAdmins() {
        let admin = SettingsHub.groups(isAdmin: true)
        #expect(admin.map(\.title) == ["Monitoring", "Models and tools", "The agent", "Workspace", "Access"])
        #expect(admin[0].pages == [.usage, .storage])
        // Every page is on the hub exactly once, the pages the Connectors page
        // replaced only for a server without it.
        #expect(admin[1].pages == [.models, .connectors, .nodes] && admin[4].pages == [.apiKeys])
        let old = SettingsHub.groups(isAdmin: true, connectors: .legacy)
        #expect(old[1].pages == [.connections, .mcp, .nodes] && old[4].pages == [.channels, .apiKeys])
        let pages = admin.flatMap(\.pages) + old.flatMap(\.pages).filter { [.connections, .mcp, .channels].contains($0) }
        #expect(pages.count == Set(pages).count)
        #expect(Set(pages) == Set(SettingsPage.allCases))
        #expect(SettingsHub.groups(isAdmin: true, connectors: .connectors) == admin)
        let member = SettingsHub.groups(isAdmin: false)
        #expect(member[0].pages == [.usage])
        #expect(!member.flatMap(\.pages).contains(.storage))

        #expect(SettingsHub.showsStorage(CurrentUser(isAdmin: true)))
        #expect(!SettingsHub.showsStorage(CurrentUser(isAdmin: false)))
        #expect(!SettingsHub.showsStorage(nil))
        #expect(SettingsHub.title(.gitIdentity) == "Git identity")
    }

    @Test func remembersTheAppearanceByAStableName() {
        #expect(AppearanceMode.allCases.map(\.rawValue) == ["light", "dark", "system"])
        #expect(AppearanceMode.allCases.map(\.label) == ["Light", "Dark", "System"])
        #expect(AppearanceMode(stored: nil) == .system)
        #expect(AppearanceMode(stored: "dark") == .dark)
        #expect(AppearanceMode(stored: "sepia") == .system)
    }
}

@MainActor
@Suite struct StorageModelTests {
    /// A pause that returns at once and counts itself.
    final class Pauses: Sendable {
        let taken = Locked<[Duration]>([])
        var sleep: @Sendable (Duration) async throws -> Void {
            { [taken] duration in
                taken.withLock { $0.append(duration) }
                await Task.yield()
            }
        }
    }

    private func model(_ transport: RoutedTransport, _ pauses: Pauses = Pauses()) -> StorageModel {
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        return StorageModel(seam: { seam }, sleep: pauses.sleep)
    }

    @Test func movesThroughItsStates() async {
        let body = composedBody()
        let transport = RoutedTransport { _ in (200, body) }
        let model = model(transport)
        #expect(model.phase == .loading)
        await model.load()
        #expect(model.phase == .measured)
        #expect(!model.polls)

        transport.route { _ in (403, "") }
        await model.load()
        #expect(model.phase == .notAdmin)
        #expect(model.phase.sentence?.hasPrefix("Storage is for admins.") == true)

        let older = self.model(RoutedTransport { _ in (404, "") })
        await older.load()
        #expect(older.phase == .unsupported)

        let offline = self.model(RoutedTransport { _ in (-1, "") })
        await offline.load()
        #expect(offline.phase == .failed("Could not reach slopcoder."))
    }

    /// Nothing measured yet is a measurement to wait for, not "0 bytes".
    @Test func nothingMeasuredIsNotZero() async {
        let first = model(RoutedTransport { _ in (200, #"{"measuredAt":null,"measuring":true,"totalBytes":0,"categories":[]}"#) })
        await first.load()
        #expect(first.phase == .measuringFirst)
        #expect(first.polls)
        #expect(first.phase.sentence?.hasPrefix("Measuring for the first time.") == true)

        let never = model(RoutedTransport { _ in (200, #"{"measuring":false,"totalBytes":0,"categories":[]}"#) })
        await never.load()
        #expect(never.phase == .unmeasured)
        #expect(!never.polls)
    }

    /// A refresh answers "measuring" over the old figures; watching polls,
    /// gently, until it is done, and then stops.
    @Test func pollsWhileAMeasurementRuns() async throws {
        let measuring = composedBody().replacingOccurrences(of: #""measuring": false"#, with: #""measuring": true"#)
        let done = composedBody()
        let asks = Locked(0)
        let transport = RoutedTransport { request in
            if request.url.contains("refresh=true") { return (200, measuring) }
            // Two more asks, still measuring, then finished.
            let n = asks.withLock { $0 += 1; return $0 }
            return (200, n < 3 ? measuring : done)
        }
        let pauses = Pauses()
        let model = model(transport, pauses)
        await model.refresh()
        #expect(model.phase == .measuringAgain)
        #expect(model.report?.totalBytes == 50 * gib)
        #expect(model.polls)
        await model.watch()
        #expect(model.phase == .measured)
        #expect(!model.polls)
        #expect(transport.urls == [
            "https://s/api/seam/admin/storage?refresh=true",
            "https://s/api/seam/admin/storage?refresh=false",
            "https://s/api/seam/admin/storage?refresh=false",
            "https://s/api/seam/admin/storage?refresh=false",
        ])
        #expect(pauses.taken.withLock { $0 } == [.seconds(3), .seconds(3), .seconds(3)])
    }

    @Test func slowsDownAfterAMinute() {
        #expect(StorageModel.pollDelay(attempt: 0) == .seconds(3))
        #expect(StorageModel.pollDelay(attempt: 19) == .seconds(3))
        #expect(StorageModel.pollDelay(attempt: 20) == .seconds(10))
    }

    /// Off screen, the task is cancelled, and so is the polling.
    @Test func stopsWhenThePageGoes() async {
        let measuring = composedBody().replacingOccurrences(of: #""measuring": false"#, with: #""measuring": true"#)
        let transport = RoutedTransport { _ in (200, measuring) }
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        let model = StorageModel(seam: { seam }, sleep: { try await Task.sleep(for: $0) })
        await model.load()
        let watching = Task { await model.watch() }
        watching.cancel()
        await watching.value
        #expect(transport.calls.count == 1)
    }

    /// A failed refresh over figures keeps them and says why beside them.
    @Test func keepsTheFiguresWhenARefreshFails() async {
        let body = composedBody()
        let transport = RoutedTransport { _ in (200, body) }
        let model = model(transport)
        await model.load()
        transport.route { _ in (500, "") }
        await model.refresh()
        #expect(model.phase == .measured)
        #expect(model.trouble == "GET api/seam/admin/storage?refresh=true failed: 500")
    }
}
