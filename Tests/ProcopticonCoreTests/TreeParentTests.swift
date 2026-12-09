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

    private func taskStats(footprint: UInt64, priority: Int32) -> TaskStats {
        let value = Int32(footprint / 10)
        let fields: [String: Any] = [
            "hasTaskInfo": true, "hasRusage": true,
            "virtualSize": footprint * 2, "residentSize": footprint,
            "userTimeNs": footprint * 3, "systemTimeNs": footprint * 2,
            "threadCount": value, "runningThreads": value, "priority": priority,
            "faults": value, "pageins": value, "cowFaults": value,
            "messagesSent": value, "messagesReceived": value,
            "syscallsMach": value, "syscallsUnix": value, "contextSwitches": value,
            "physFootprint": footprint, "lifetimeMaxFootprint": footprint + 50,
            "wiredSize": footprint, "diskBytesRead": footprint * 2,
            "diskBytesWritten": footprint * 3, "logicalWrites": footprint * 4,
            "instructions": footprint * 5, "cycles": footprint * 2,
            "energyNj": footprint * 4, "billedEnergy": footprint,
            "idleWakeups": footprint, "interruptWakeups": footprint,
            "runnableTimeNs": footprint, "neuralFootprint": footprint,
            "pcpuInstructions": footprint, "pcpuCycles": footprint, "pTimeNs": footprint,
            "compressed": footprint / 2, "purgeable": footprint / 4,
        ]
        let data = try! JSONSerialization.data(withJSONObject: fields)
        return try! JSONDecoder().decode(TaskStats.self, from: data)
    }

    private func metricsItem(_ pid: Int32, start: Int64, cpu: Double, footprint: UInt64,
                             taskInfoAvailable: Bool = true, rusageAvailable: Bool = true,
                             includeFDCount: Bool = true, includeMachPorts: Bool = true,
                             includeCompressed: Bool = true, includePurgeable: Bool = true,
                             historyValues: [Double]? = nil, taskHistoryHasGap: Bool = false,
                             userTimeNs: UInt64? = nil, systemTimeNs: UInt64? = nil,
                             idleWakeups: UInt64? = nil, interruptWakeups: UInt64? = nil) -> ProcessItem {
        var record = ProcessRecord(pid: pid, ppid: 1, pgid: pid, uid: 501, ruid: 501, rgid: 20, svuid: 501,
                                   status: 2, flags: 0, nice: 0, tty: 0, startMicros: start, comm: "p\(pid)")
        var stats = taskStats(footprint: footprint, priority: Int32(pid))
        if let userTimeNs { stats.userTimeNs = userTimeNs }
        if let systemTimeNs { stats.systemTimeNs = systemTimeNs }
        if let idleWakeups { stats.idleWakeups = idleWakeups }
        if let interruptWakeups { stats.interruptWakeups = interruptWakeups }
        stats.hasTaskInfo = taskInfoAvailable
        stats.hasRusage = rusageAvailable
        if !includeCompressed { stats.compressed = nil }
        if !includePurgeable { stats.purgeable = nil }
        record.stats = stats
        record.fdCount = includeFDCount ? Int32(pid % 10) : nil
        let network = NetworkCounters(bytesIn: footprint, bytesOut: footprint * 2,
                                      packetsIn: footprint / 10, packetsOut: footprint / 5)
        let state = ProcessState(record: record, time: 0, initial: true, network: network)
        state.cpu = cpu
        state.cpuUser = cpu / 2
        state.cpuKernel = cpu / 2
        state.diskReadRate = cpu * 10
        state.diskWriteRate = cpu * 20
        state.memoryDelta = Int64(cpu * 10)
        state.faultsDelta = Int64(cpu)
        state.contextSwitchesDelta = Int64(cpu)
        state.gpu = cpu / 2
        state.gpuTimeNs = UInt64(cpu * 10)
        state.netInRate = cpu * 3
        state.netOutRate = cpu * 4
        state.power = cpu / 4
        state.machPorts = includeMachPorts ? Int(pid % 10) : nil
        state.taskHistoryHasGap = taskHistoryHasGap
        let values = historyValues ?? [cpu]
        var history = History(capacity: 3)
        for value in values { history.append(value) }
        state.cpuHistory = history
        state.memoryHistory = history
        state.ioHistory = history
        state.gpuHistory = history
        state.netHistory = history
        state.powerHistory = history
        return ProcessItem(state)
    }
    func testAggregateSumsCollapsedProcessMetricsWithoutChangingTheirItems() {
        let parent = metricsItem(100, start: 10, cpu: 1, footprint: 100)
        let child = metricsItem(101, start: 11, cpu: 2, footprint: 200)
        let grandchild = metricsItem(102, start: 12, cpu: 3, footprint: 300)
        child.parent = parent
        grandchild.parent = child
        let items = Dictionary(uniqueKeysWithValues: [parent, child, grandchild].map { ($0.key, $0) })
        let children = [parent.key: [child], child.key: [grandchild]]

        ProcessAggregate.assignCollapsed(to: items, children: children, keys: [child.key])

        let totals = child.subtreeAggregate
        XCTAssertEqual(totals?.cpu, 5)
        XCTAssertTrue(totals?.hasCompleteTaskStats ?? false)
        XCTAssertEqual(totals?.cpuUser, 2.5)
        XCTAssertEqual(totals?.diskReadRate, 50)
        XCTAssertEqual(totals?.memoryDelta, 50)
        XCTAssertEqual(totals?.stats?.physFootprint, 500)
        XCTAssertEqual(totals?.stats?.totalTimeNs, 2_500)
        XCTAssertEqual(totals?.stats?.faults, 50)
        XCTAssertEqual(totals?.stats?.priority, 101)
        XCTAssertEqual(totals?.network?.bytesIn, 500)
        XCTAssertEqual(totals?.network?.packetsOut, 100)
        XCTAssertEqual(totals?.fdCount, 3)
        XCTAssertEqual(totals?.machPorts, 3)
        XCTAssertEqual(totals?.cpuHistory.ordered, [5])

        XCTAssertNil(parent.subtreeAggregate)
        XCTAssertNil(grandchild.subtreeAggregate)
        XCTAssertEqual(parent.cpu, 1)
        XCTAssertEqual(parent.stats?.physFootprint, 100)
        XCTAssertEqual(child.cpu, 2)
    }

    func testIncompleteTaskStatsSuppressCollapsedTaskMetrics() {
        let parent = metricsItem(200, start: 20, cpu: 4, footprint: 400)
        let child = item(201, ppid: 200, start: 21)
        child.parent = parent
        let items = Dictionary(uniqueKeysWithValues: [parent, child].map { ($0.key, $0) })
        let children = [parent.key: [child]]

        ProcessAggregate.assignCollapsed(to: items, children: children, keys: [parent.key])

        let totals = parent.subtreeAggregate
        XCTAssertFalse(totals?.hasCompleteTaskStats ?? true)
        XCTAssertNil(totals?.stats)
        XCTAssertEqual(totals?.cpu, 0)
        XCTAssertEqual(totals?.cpuHistory.ordered, [])
        XCTAssertNil(totals?.fdCount)
        XCTAssertEqual(totals?.network?.bytesIn, 400)
    }

    func testPartialTaskStatsAreNotSummedAsComplete() {
        let parent = metricsItem(210, start: 30, cpu: 1, footprint: 100)
        let child = metricsItem(211, start: 31, cpu: 2, footprint: 200,
                                taskInfoAvailable: false, rusageAvailable: false)
        child.parent = parent
        let items = Dictionary(uniqueKeysWithValues: [parent, child].map { ($0.key, $0) })

        ProcessAggregate.assignCollapsed(to: items, children: [parent.key: [child]], keys: [parent.key])

        XCTAssertFalse(parent.subtreeAggregate?.hasCompleteTaskStats ?? true)
        XCTAssertNil(parent.subtreeAggregate?.stats)
        XCTAssertEqual(parent.subtreeAggregate?.cpu, 0)
    }

    func testMissingFDAndMachPortCountsDoNotProducePartialTotals() {
        let parent = metricsItem(220, start: 40, cpu: 1, footprint: 100)
        let child = metricsItem(221, start: 41, cpu: 2, footprint: 200,
                                includeFDCount: false, includeMachPorts: false)
        child.parent = parent
        let items = Dictionary(uniqueKeysWithValues: [parent, child].map { ($0.key, $0) })

        ProcessAggregate.assignCollapsed(to: items, children: [parent.key: [child]], keys: [parent.key])

        XCTAssertTrue(parent.subtreeAggregate?.hasCompleteTaskStats ?? false)
        XCTAssertNotNil(parent.subtreeAggregate?.stats)
        XCTAssertNil(parent.subtreeAggregate?.fdCount)
        XCTAssertNil(parent.subtreeAggregate?.machPorts)
    }

    func testMissingOptionalVMStatsDoNotProducePartialTotals() {
        let parent = metricsItem(230, start: 50, cpu: 1, footprint: 100)
        let child = metricsItem(231, start: 51, cpu: 2, footprint: 200,
                                includeCompressed: false, includePurgeable: false)
        child.parent = parent
        let items = Dictionary(uniqueKeysWithValues: [parent, child].map { ($0.key, $0) })

        ProcessAggregate.assignCollapsed(to: items, children: [parent.key: [child]], keys: [parent.key])

        XCTAssertTrue(parent.subtreeAggregate?.hasCompleteTaskStats ?? false)
        XCTAssertNil(parent.subtreeAggregate?.stats?.compressed)
        XCTAssertNil(parent.subtreeAggregate?.stats?.purgeable)
    }

    func testIncompleteTaskHistorySuppressesSubtreeGraphs() {
        let parent = metricsItem(232, start: 52, cpu: 1, footprint: 100,
                                 historyValues: [1, 2, 3])
        let child = metricsItem(233, start: 53, cpu: 2, footprint: 200,
                                historyValues: [4], taskHistoryHasGap: true)
        child.parent = parent
        let items = Dictionary(uniqueKeysWithValues: [parent, child].map { ($0.key, $0) })

        ProcessAggregate.assignCollapsed(to: items, children: [parent.key: [child]], keys: [parent.key])

        let aggregate = parent.subtreeAggregate
        XCTAssertTrue(aggregate?.hasCompleteTaskMetrics ?? false)
        XCTAssertEqual(aggregate?.cpuHistory.ordered, [])
        XCTAssertEqual(aggregate?.memoryHistory.ordered, [])
        XCTAssertEqual(aggregate?.ioHistory.ordered, [])
        XCTAssertEqual(aggregate?.powerHistory.ordered, [])
    }

    func testAggregateDerivedTaskTotalsSaturateOnOverflow() {
        let component: UInt64 = 5_000_000_000_000_000_000
        let parent = metricsItem(234, start: 54, cpu: 1, footprint: 100,
                                 userTimeNs: component, systemTimeNs: component,
                                 idleWakeups: component, interruptWakeups: component)
        let child = metricsItem(235, start: 55, cpu: 2, footprint: 200,
                                userTimeNs: component, systemTimeNs: component,
                                idleWakeups: component, interruptWakeups: component)
        child.parent = parent
        let items = Dictionary(uniqueKeysWithValues: [parent, child].map { ($0.key, $0) })

        ProcessAggregate.assignCollapsed(to: items, children: [parent.key: [child]], keys: [parent.key])

        let stats = parent.subtreeAggregate?.stats
        XCTAssertEqual(stats?.userTimeNs, component * 2)
        XCTAssertEqual(stats?.systemTimeNs, component * 2)
        XCTAssertEqual(stats?.totalTimeNs, UInt64.max)
        XCTAssertEqual(stats?.idleWakeups, component * 2)
        XCTAssertEqual(stats?.interruptWakeups, component * 2)
        XCTAssertEqual(stats?.wakeups, UInt64.max)
    }

    func testTaskMetricDeltasWaitForTwoCompleteSamplesAfterMissingStats() {
        let complete = metricsItem(240, start: 60, cpu: 1, footprint: 100).record
        let state = ProcessState(record: complete, time: 1, initial: true)

        var partial = complete
        partial.stats?.hasTaskInfo = false
        partial.stats?.hasRusage = false
        state.update(record: partial, time: 2, cpuCount: 1, scaleToSystem: false)
        XCTAssertFalse(state.hasCompleteTaskMetrics)
        XCTAssertEqual(state.cpu, 0)
        XCTAssertEqual(state.cpuHistory.ordered, [])

        state.update(record: complete, time: 3, cpuCount: 1, scaleToSystem: false)
        XCTAssertFalse(state.hasCompleteTaskMetrics)
        XCTAssertEqual(state.cpu, 0)
        XCTAssertEqual(state.cpuHistory.ordered, [])

        var next = complete
        next.stats?.userTimeNs += 100_000_000
        next.stats?.systemTimeNs += 100_000_000
        state.update(record: next, time: 4, cpuCount: 1, scaleToSystem: false)
        XCTAssertTrue(state.hasCompleteTaskMetrics)
        XCTAssertEqual(state.cpu, 20, accuracy: 0.01)
        XCTAssertEqual(state.cpuHistory.ordered, [20])
    }

    func testCollapsedAggregateWalksDeepTreeIteratively() {
        let count = 520
        var processItems: [ProcessItem] = []
        var children: [ProcessKey: [ProcessItem]] = [:]
        for offset in 0..<count {
            let item = metricsItem(Int32(offset + 1), start: Int64(offset + 1), cpu: 1, footprint: 1)
            if let parent = processItems.last {
                item.parent = parent
                children[parent.key] = [item]
            }
            processItems.append(item)
        }
        let items = Dictionary(uniqueKeysWithValues: processItems.map { ($0.key, $0) })

        ProcessAggregate.assignCollapsed(to: items, children: children, keys: [processItems[0].key])

        XCTAssertEqual(processItems[0].subtreeAggregate?.cpu, Double(count))
        XCTAssertNil(processItems[count - 1].subtreeAggregate)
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
