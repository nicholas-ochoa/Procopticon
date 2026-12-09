import Foundation

/// Additive metrics for a collapsed process and its descendants.
public struct ProcessAggregate: Sendable {
    public let stats: TaskStats?
    /// Whether every descendant supplied both task-info and rusage data for this snapshot.
    public let hasCompleteTaskStats: Bool
    public let hasCompleteTaskMetrics: Bool
    public let cpu: Double
    public let cpuUser: Double
    public let cpuKernel: Double
    public let diskReadRate: Double
    public let diskWriteRate: Double
    public let memoryDelta: Int64
    public let faultsDelta: Int64
    public let pageinsDelta: Int64
    public let contextSwitchesDelta: Int64
    public let syscallsDelta: Int64
    public let wakeupsDelta: Int64
    public let cyclesDelta: UInt64
    public let instructionsDelta: UInt64
    public let messagesDelta: Int64
    public let power: Double
    public let gpu: Double
    public let gpuTimeNs: UInt64
    public let network: NetworkCounters?
    public let netInRate: Double
    public let netOutRate: Double
    public let cpuHistory: History
    public let memoryHistory: History
    public let ioHistory: History
    public let gpuHistory: History
    public let netHistory: History
    public let powerHistory: History
    public let averagePower: Double
    public let machPorts: Int64?
    public let fdCount: Int64?

    private init(items: [ProcessItem]) {
        let root = items.first
        let completeTaskStats = items.allSatisfy { item in
            guard let stats = item.stats else { return false }
            return stats.hasTaskInfo && stats.hasRusage
        }
        let completeTaskMetrics = items.allSatisfy(\.hasCompleteTaskMetrics)
        hasCompleteTaskStats = completeTaskStats
        hasCompleteTaskMetrics = completeTaskMetrics

        var summedStats: TaskStats?
        if completeTaskStats {
            for item in items {
                guard let itemStats = item.stats else { continue }
                if summedStats == nil {
                    summedStats = itemStats
                } else {
                    summedStats?.add(itemStats)
                }
            }
        }
        if !items.allSatisfy({ $0.stats?.compressed != nil }) { summedStats?.compressed = nil }
        if !items.allSatisfy({ $0.stats?.purgeable != nil }) { summedStats?.purgeable = nil }
        summedStats?.priority = root?.stats?.priority ?? 0
        stats = summedStats

        func taskMetric<T>(_ value: T, missing: T) -> T {
            completeTaskMetrics ? value : missing
        }

        cpu = taskMetric(items.reduce(0) { $0 + $1.cpu }, missing: 0)
        cpuUser = taskMetric(items.reduce(0) { $0 + $1.cpuUser }, missing: 0)
        cpuKernel = taskMetric(items.reduce(0) { $0 + $1.cpuKernel }, missing: 0)
        diskReadRate = taskMetric(items.reduce(0) { $0 + $1.diskReadRate }, missing: 0)
        diskWriteRate = taskMetric(items.reduce(0) { $0 + $1.diskWriteRate }, missing: 0)
        memoryDelta = taskMetric(items.reduce(0) { Self.add($0, $1.memoryDelta) }, missing: 0)
        faultsDelta = taskMetric(items.reduce(0) { Self.add($0, $1.faultsDelta) }, missing: 0)
        pageinsDelta = taskMetric(items.reduce(0) { Self.add($0, $1.pageinsDelta) }, missing: 0)
        contextSwitchesDelta = taskMetric(items.reduce(0) { Self.add($0, $1.contextSwitchesDelta) }, missing: 0)
        syscallsDelta = taskMetric(items.reduce(0) { Self.add($0, $1.syscallsDelta) }, missing: 0)
        wakeupsDelta = taskMetric(items.reduce(0) { Self.add($0, $1.wakeupsDelta) }, missing: 0)
        cyclesDelta = taskMetric(items.reduce(0) { Self.add($0, $1.cyclesDelta) }, missing: 0)
        instructionsDelta = taskMetric(items.reduce(0) { Self.add($0, $1.instructionsDelta) }, missing: 0)
        messagesDelta = taskMetric(items.reduce(0) { Self.add($0, $1.messagesDelta) }, missing: 0)
        power = taskMetric(items.reduce(0) { $0 + $1.power }, missing: 0)
        gpu = items.reduce(0) { $0 + $1.gpu }
        gpuTimeNs = items.reduce(0) { Self.add($0, $1.gpuTimeNs) }
        netInRate = items.reduce(0) { $0 + $1.netInRate }
        netOutRate = items.reduce(0) { $0 + $1.netOutRate }
        averagePower = taskMetric(items.reduce(0) { $0 + $1.averagePower }, missing: 0)
        network = Self.sumNetwork(items.compactMap(\.network))
        let emptyTaskHistory = History(capacity: items.first?.cpuHistory.capacity ?? 120)
        let hasCompleteTaskHistory = completeTaskMetrics && items.allSatisfy { !$0.hasTaskHistoryGap }
        cpuHistory = hasCompleteTaskHistory ? Self.sumHistory(items.map(\.cpuHistory)) : emptyTaskHistory
        memoryHistory = hasCompleteTaskHistory ? Self.sumHistory(items.map(\.memoryHistory)) : emptyTaskHistory
        ioHistory = hasCompleteTaskHistory ? Self.sumHistory(items.map(\.ioHistory)) : emptyTaskHistory
        gpuHistory = Self.sumHistory(items.map(\.gpuHistory))
        netHistory = Self.sumHistory(items.map(\.netHistory))
        powerHistory = hasCompleteTaskHistory ? Self.sumHistory(items.map(\.powerHistory)) : emptyTaskHistory
        machPorts = items.allSatisfy { $0.machPorts != nil }
            ? Self.sumKnown(items.map { $0.machPorts.map(Int64.init) }) : nil
        fdCount = items.allSatisfy { $0.record.fdCount != nil }
            ? Self.sumKnown(items.map { $0.record.fdCount.map(Int64.init) }) : nil
    }

    /// Assigns totals only to collapsed rows, walking each visible collapsed subtree iteratively.
    static func assignCollapsed(to items: [ProcessKey: ProcessItem],
                                children: [ProcessKey: [ProcessItem]],
                                keys: Set<ProcessKey>) {
        let collapsed = Set(keys.filter { items[$0] != nil && !(children[$0]?.isEmpty ?? true) })
        for key in collapsed {
            guard let root = items[key] else { continue }
            var ancestor = root.parent
            var seenAncestors = Set<ProcessKey>()
            var hiddenByCollapsedAncestor = false
            while let parent = ancestor, seenAncestors.insert(parent.key).inserted {
                if collapsed.contains(parent.key) {
                    hiddenByCollapsedAncestor = true
                    break
                }
                ancestor = parent.parent
            }
            guard !hiddenByCollapsedAncestor else { continue }

            var pending = [root]
            var subtree: [ProcessItem] = []
            var visited = Set<ProcessKey>()
            while let item = pending.popLast() {
                guard visited.insert(item.key).inserted else { continue }
                subtree.append(item)
                pending.append(contentsOf: children[item.key] ?? [])
            }
            root.subtreeAggregate = ProcessAggregate(items: subtree)
        }
    }

    private static func add(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? (rhs >= 0 ? .max : .min) : sum
    }

    private static func add(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : sum
    }

    private static func sumKnown(_ values: [Int64?]) -> Int64? {
        guard values.contains(where: { $0 != nil }) else { return nil }
        return values.compactMap { $0 }.reduce(0, add)
    }

    private static func sumNetwork(_ values: [NetworkCounters]) -> NetworkCounters? {
        guard !values.isEmpty else { return nil }
        var total = NetworkCounters()
        for value in values {
            total.bytesIn = add(total.bytesIn, value.bytesIn)
            total.bytesOut = add(total.bytesOut, value.bytesOut)
            total.packetsIn = add(total.packetsIn, value.packetsIn)
            total.packetsOut = add(total.packetsOut, value.packetsOut)
        }
        return total
    }

    private static func sumHistory(_ histories: [History]) -> History {
        let samples = histories.map(\.ordered)
        let count = samples.map(\.count).max() ?? 0
        var result = History(capacity: histories.first?.capacity ?? 120)
        guard count > 0 else { return result }
        for offset in 0..<count {
            var value = 0.0
            for history in samples {
                let index = offset - (count - history.count)
                if index >= 0 { value += history[index] }
            }
            result.append(value)
        }
        return result
    }
}

private extension TaskStats {
    mutating func add(_ other: TaskStats) {
        func sum(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
            let (value, overflow) = lhs.addingReportingOverflow(rhs)
            return overflow ? .max : value
        }
        func sum(_ lhs: Int32, _ rhs: Int32) -> Int32 {
            Int32(clamping: Int64(lhs) + Int64(rhs))
        }
        hasTaskInfo = hasTaskInfo && other.hasTaskInfo
        hasRusage = hasRusage && other.hasRusage
        virtualSize = sum(virtualSize, other.virtualSize)
        residentSize = sum(residentSize, other.residentSize)
        userTimeNs = sum(userTimeNs, other.userTimeNs)
        systemTimeNs = sum(systemTimeNs, other.systemTimeNs)
        threadCount = sum(threadCount, other.threadCount)
        runningThreads = sum(runningThreads, other.runningThreads)
        faults = sum(faults, other.faults)
        pageins = sum(pageins, other.pageins)
        cowFaults = sum(cowFaults, other.cowFaults)
        messagesSent = sum(messagesSent, other.messagesSent)
        messagesReceived = sum(messagesReceived, other.messagesReceived)
        syscallsMach = sum(syscallsMach, other.syscallsMach)
        syscallsUnix = sum(syscallsUnix, other.syscallsUnix)
        contextSwitches = sum(contextSwitches, other.contextSwitches)
        physFootprint = sum(physFootprint, other.physFootprint)
        lifetimeMaxFootprint = sum(lifetimeMaxFootprint, other.lifetimeMaxFootprint)
        wiredSize = sum(wiredSize, other.wiredSize)
        diskBytesRead = sum(diskBytesRead, other.diskBytesRead)
        diskBytesWritten = sum(diskBytesWritten, other.diskBytesWritten)
        logicalWrites = sum(logicalWrites, other.logicalWrites)
        instructions = sum(instructions, other.instructions)
        cycles = sum(cycles, other.cycles)
        energyNj = sum(energyNj, other.energyNj)
        billedEnergy = sum(billedEnergy, other.billedEnergy)
        idleWakeups = sum(idleWakeups, other.idleWakeups)
        interruptWakeups = sum(interruptWakeups, other.interruptWakeups)
        runnableTimeNs = sum(runnableTimeNs, other.runnableTimeNs)
        neuralFootprint = sum(neuralFootprint, other.neuralFootprint)
        pcpuInstructions = sum(pcpuInstructions, other.pcpuInstructions)
        pcpuCycles = sum(pcpuCycles, other.pcpuCycles)
        pTimeNs = sum(pTimeNs, other.pTimeNs)
        if let value = other.compressed { compressed = sum(compressed ?? 0, value) }
        if let value = other.purgeable { purgeable = sum(purgeable ?? 0, value) }
    }
}