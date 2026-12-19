import Combine
import XCTest
@testable import ProcopticonCore

final class TreeParentTests: XCTestCase {
    private func item(_ pid: Int32, ppid: Int32, responsible: Int32? = nil, start: Int64, exited: Bool = false) -> ProcessItem {
        var r = ProcessRecord(pid: pid, ppid: ppid, pgid: pid, uid: 501, ruid: 501, rgid: 20, svuid: 501, status: 2,
                              flags: 0, nice: 0, tty: 0, startMicros: start, comm: "p\(pid)")
        r.responsiblePid = responsible
        let state = ProcessState(record: r, time: 0, initial: true)
        if exited {
            state.markRemoved()
        }
        return ProcessItem(state)
    }

    /// Whether `item` works for third-party software, when the processes with the PIDs in
    /// `thirdParty` aren't Apple-signed, those in `unknown` have no known signature and the rest
    /// are Apple-signed.
    private func worksForThirdParty(_ item: ProcessItem, among all: [ProcessItem], thirdParty: Set<Int32>,
                                    unknown: Set<Int32> = []) -> Bool {
        var known: [ProcessKey: Bool] = [:]
        return ProcessStore.worksForThirdParty(item, in: ProcessStore.treeIndex(all), known: &known) {
            unknown.contains($0.pid) ? nil : !thirdParty.contains($0.pid)
        }
    }

    func testAppleServiceOfThirdPartyAppWorksForIt() {
        let launchd = item(1, ppid: 0, start: 1)
        let app = item(800, ppid: 1, responsible: 800, start: 10)
        let service = item(801, ppid: 1, responsible: 800, start: 11)
        let all = [launchd, app, service]
        XCTAssertTrue(worksForThirdParty(service, among: all, thirdParty: [800]))
        // The same service of an Apple app doesn't, and nor does the app's own process.
        XCTAssertFalse(worksForThirdParty(service, among: all, thirdParty: []))
        XCTAssertFalse(worksForThirdParty(app, among: all, thirdParty: []))
    }

    func testResponsibleProcessThatIsGoneOrUnknownKeepsNothing() {
        let launchd = item(1, ppid: 0, start: 1)
        let app = item(800, ppid: 1, responsible: 800, start: 10)
        let service = item(801, ppid: 1, responsible: 800, start: 11)
        let orphan = item(802, ppid: 1, responsible: 900, start: 12)
        let all = [launchd, app, service, orphan]
        XCTAssertFalse(worksForThirdParty(orphan, among: all, thirdParty: [800]))
        XCTAssertFalse(worksForThirdParty(service, among: all, thirdParty: [], unknown: [800]))
    }

    func testEverythingUnderAThirdPartyProcessWorksForIt() {
        let launchd = item(1, ppid: 0, start: 1)
        // An Apple terminal and shell, a third-party tool run from it, and the Apple-signed
        // shell and command that tool started. macOS holds the terminal responsible for them all.
        let terminal = item(500, ppid: 1, responsible: 500, start: 10)
        let shell = item(501, ppid: 500, responsible: 500, start: 11)
        let tool = item(502, ppid: 501, responsible: 500, start: 12)
        let toolShell = item(503, ppid: 502, responsible: 500, start: 13)
        let command = item(504, ppid: 503, responsible: 500, start: 14)
        let all = [launchd, terminal, shell, tool, toolShell, command]
        XCTAssertTrue(worksForThirdParty(toolShell, among: all, thirdParty: [502]))
        XCTAssertTrue(worksForThirdParty(command, among: all, thirdParty: [502]))
        XCTAssertFalse(worksForThirdParty(shell, among: all, thirdParty: [502]))
        XCTAssertFalse(worksForThirdParty(terminal, among: all, thirdParty: [502]))
        // A signature that isn't known in between doesn't end the search.
        XCTAssertTrue(worksForThirdParty(command, among: all, thirdParty: [502], unknown: [503]))
    }

    func testResponsibleProcessOfAnAncestorCounts() {
        let launchd = item(1, ppid: 0, start: 1)
        let app = item(800, ppid: 1, responsible: 800, start: 10)
        // An Apple service launchd runs for the app, and a child of it that names no responsible process.
        let service = item(801, ppid: 1, responsible: 800, start: 11)
        let child = item(802, ppid: 801, start: 12)
        // A real parent hides the responsible process from the tree, but it still counts.
        let daemon = item(600, ppid: 1, start: 5)
        let disclaimed = item(803, ppid: 600, responsible: 800, start: 13)
        let all = [launchd, app, service, child, daemon, disclaimed]
        XCTAssertTrue(worksForThirdParty(child, among: all, thirdParty: [800]))
        XCTAssertTrue(worksForThirdParty(disclaimed, among: all, thirdParty: [800]))
        XCTAssertFalse(worksForThirdParty(daemon, among: all, thirdParty: [800]))
    }

    func testAnswersAreRememberedAlongTheChain() {
        let launchd = item(1, ppid: 0, start: 1)
        let tool = item(502, ppid: 1, start: 12)
        let shell = item(503, ppid: 502, start: 13)
        let command = item(504, ppid: 503, start: 14)
        let byPid = ProcessStore.treeIndex([launchd, tool, shell, command])
        var known: [ProcessKey: Bool] = [:]
        var asked = 0
        func ask(_ item: ProcessItem) -> Bool {
            ProcessStore.worksForThirdParty(item, in: byPid, known: &known) {
                asked += 1
                return $0.pid != 502
            }
        }
        XCTAssertTrue(ask(command))
        XCTAssertEqual(known[shell.key], true)
        let before = asked
        XCTAssertTrue(ask(shell))
        XCTAssertEqual(asked, before)
        XCTAssertFalse(ask(tool))
    }

    func testKeepingAppleProcessesIsNotAFilterByItself() {
        var options = ProcessFilterOptions()
        options.keepAppleProcessesOfThirdParties = true
        XCTAssertFalse(options.isFiltering)
        options.hideAppleProcesses = true
        XCTAssertTrue(options.isFiltering)
    }

    func testSigningCacheUpdateRebuildsPausedAppleFilter() {
        let store = ProcessStore()
        store.paused = true
        var filter = store.filter
        filter.hideAppleProcesses = true

        let filterApplied = expectation(description: "filter rebuilds while paused")
        let filterSubscription = store.$revision.dropFirst().sink { _ in filterApplied.fulfill() }
        store.filter = filter
        wait(for: [filterApplied], timeout: 5)
        filterSubscription.cancel()

        let signingUpdated = expectation(description: "signing update rebuilds paused filter")
        let signingSubscription = store.$revision.dropFirst().sink { _ in signingUpdated.fulfill() }
        NotificationCenter.default.post(name: SigningCache.didUpdateNotification, object: nil)
        wait(for: [signingUpdated], timeout: 5)
        signingSubscription.cancel()
    }

    func testSigningCacheUpdateRebuildsActiveAppleFilter() {
        let store = ProcessStore()
        store.paused = false
        var filter = store.filter
        filter.hideAppleProcesses = true

        let filterApplied = expectation(description: "filter rebuilds while active")
        let filterSubscription = store.$revision.dropFirst().sink { _ in filterApplied.fulfill() }
        store.filter = filter
        wait(for: [filterApplied], timeout: 5)
        filterSubscription.cancel()

        let signingUpdated = expectation(description: "signing update rebuilds active filter")
        let signingSubscription = store.$revision.dropFirst().sink { _ in signingUpdated.fulfill() }
        NotificationCenter.default.post(name: SigningCache.didUpdateNotification, object: nil)
        wait(for: [signingUpdated], timeout: 5)
        signingSubscription.cancel()
    }


    func testResponsibleProcessForLaunchdChildren() {
        let kernel = item(0, ppid: 0, start: 0)
        let launchd = item(1, ppid: 0, start: 1)
        let teams = item(2925, ppid: 1, responsible: 2925, start: 10)
        let webView = item(2944, ppid: 2925, responsible: 2925, start: 11)
        let helper = item(2957, ppid: 2944, responsible: 2925, start: 12)
        let autoFill = item(3004, ppid: 1, responsible: 2925, start: 13)
        let daemon = item(500, ppid: 1, start: 5)
        let all = [kernel, launchd, teams, webView, helper, autoFill, daemon]
        let byPid = Dictionary(uniqueKeysWithValues: all.map { ($0.pid, $0) })
        func parent(_ i: ProcessItem) -> Int32? { ProcessStore.treeParent(of: i, in: byPid)?.pid }

        XCTAssertNil(parent(kernel))
        XCTAssertEqual(parent(launchd), 0)
        XCTAssertEqual(parent(teams), 1)
        XCTAssertEqual(parent(daemon), 1)
        // An XPC service launchd started for Teams goes under Teams.
        XCTAssertEqual(parent(autoFill), 2925)
        // A real parent other than launchd wins over the responsible process.
        XCTAssertEqual(parent(helper), 2944)
    }

    func testStaleResponsibleOrParentPid() {
        let launchd = item(1, ppid: 0, start: 1)
        // PID 700 was reused by a process that started after its "children".
        let reused = item(700, ppid: 1, start: 50)
        let service = item(800, ppid: 1, responsible: 700, start: 20)
        let orphan = item(801, ppid: 700, responsible: 700, start: 21)
        let byPid = Dictionary(uniqueKeysWithValues: [launchd, reused, service, orphan].map { ($0.pid, $0) })

        XCTAssertEqual(ProcessStore.treeParent(of: service, in: byPid)?.pid, 1)
        XCTAssertNil(ProcessStore.treeParent(of: orphan, in: byPid))
        // Nor is it a third party that either of them works for.
        XCTAssertFalse(worksForThirdParty(service, among: [launchd, reused, service, orphan], thirdParty: [700]))
        XCTAssertFalse(worksForThirdParty(orphan, among: [launchd, reused, service, orphan], thirdParty: [700]))
    }

    func testExitedProcessesKeepTheirPlace() {
        let launchd = item(1, ppid: 0, start: 1)
        let app = item(900, ppid: 1, start: 10, exited: true)
        let helper = item(901, ppid: 900, responsible: 900, start: 11, exited: true)
        // Still running after the app exited: launchd took it over, but it was the app's.
        let service = item(902, ppid: 1, responsible: 900, start: 12)
        let byPid = ProcessStore.treeIndex([launchd, app, helper, service])

        XCTAssertEqual(ProcessStore.treeParent(of: app, in: byPid)?.pid, 1)
        XCTAssertEqual(ProcessStore.treeParent(of: helper, in: byPid)?.pid, 900)
        XCTAssertEqual(ProcessStore.treeParent(of: service, in: byPid)?.pid, 900)
    }

    func testLiveProcessWinsAReusedPid() {
        let exited = item(950, ppid: 1, start: 20, exited: true)
        let live = item(950, ppid: 1, start: 30)
        XCTAssertFalse(ProcessStore.treeIndex([exited, live])[950]!.isRemoved)
        XCTAssertFalse(ProcessStore.treeIndex([live, exited])[950]!.isRemoved)
        // Between two live ones (a sampling race), the later start.
        let earlier = item(960, ppid: 1, start: 5)
        let later = item(960, ppid: 1, start: 6)
        XCTAssertEqual(ProcessStore.treeIndex([later, earlier])[960]!.record.startMicros, 6)
    }

    func testSubtreeOfAFocusedProcess() {
        let launchd = item(1, ppid: 0, start: 1)
        let terminal = item(100, ppid: 1, start: 10)
        let shell = item(101, ppid: 100, start: 11)
        let make = item(102, ppid: 101, start: 12)
        let compiler = item(103, ppid: 102, start: 13)
        // Started by launchd for the terminal, so it is listed under it.
        let service = item(104, ppid: 1, responsible: 100, start: 14)
        let other = item(200, ppid: 1, start: 20)
        let otherChild = item(201, ppid: 200, start: 21)
        let all = [launchd, terminal, shell, make, compiler, service, other, otherChild]
        let byPid = ProcessStore.treeIndex(all)
        func pids(_ root: ProcessItem) -> Set<Int32> {
            Set(ProcessStore.subtree(of: root.key, in: all, byPid: byPid).map(\.pid))
        }

        XCTAssertEqual(pids(terminal), [100, 101, 102, 103, 104])
        XCTAssertEqual(pids(make), [102, 103])
        XCTAssertEqual(pids(compiler), [103])
        XCTAssertEqual(pids(launchd).count, all.count)
        // A process that is no longer listed has no subtree.
        XCTAssertTrue(ProcessStore.subtree(of: ProcessKey(pid: 300, startMicros: 30), in: all, byPid: byPid).isEmpty)
    }
}
