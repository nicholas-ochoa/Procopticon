import ProcopticonCore

extension ProcessItem {
    var tableRollup: ProcessAggregate? { subtreeAggregate }

    var tableTaskMetricsComplete: Bool { tableRollup?.hasCompleteTaskMetrics ?? hasCompleteTaskMetrics }
    var tableTaskStatsComplete: Bool {
        if let tableRollup { return tableRollup.hasCompleteTaskStats }
        guard let stats else { return false }
        return stats.hasTaskInfo && stats.hasRusage
    }

    func tableTaskText(_ text: String) -> String {
        tableTaskMetricsComplete ? text : ""
    }

    var tableStats: TaskStats? {
        guard tableTaskStatsComplete else { return nil }
        return tableRollup?.stats ?? stats
    }
    var tableCPU: Double { tableRollup?.cpu ?? cpu }
    var tableCPUUser: Double { tableRollup?.cpuUser ?? cpuUser }
    var tableCPUKernel: Double { tableRollup?.cpuKernel ?? cpuKernel }
    var tableDiskReadRate: Double { tableRollup?.diskReadRate ?? diskReadRate }
    var tableDiskWriteRate: Double { tableRollup?.diskWriteRate ?? diskWriteRate }
    var tableIOtotalRate: Double { tableDiskReadRate + tableDiskWriteRate }
    var tableMemoryDelta: Int64 { tableRollup?.memoryDelta ?? memoryDelta }
    var tableFaultsDelta: Int64 { tableRollup?.faultsDelta ?? faultsDelta }
    var tablePageinsDelta: Int64 { tableRollup?.pageinsDelta ?? pageinsDelta }
    var tableContextSwitchesDelta: Int64 { tableRollup?.contextSwitchesDelta ?? contextSwitchesDelta }
    var tableSyscallsDelta: Int64 { tableRollup?.syscallsDelta ?? syscallsDelta }
    var tableWakeupsDelta: Int64 { tableRollup?.wakeupsDelta ?? wakeupsDelta }
    var tableCyclesDelta: UInt64 { tableRollup?.cyclesDelta ?? cyclesDelta }
    var tableInstructionsDelta: UInt64 { tableRollup?.instructionsDelta ?? instructionsDelta }
    var tableMessagesDelta: Int64 { tableRollup?.messagesDelta ?? messagesDelta }
    var tablePower: Double { tableRollup?.power ?? power }
    var tableGPU: Double { tableRollup?.gpu ?? gpu }
    var tableGPUTimeNs: UInt64 { tableRollup?.gpuTimeNs ?? gpuTimeNs }
    var tableNetwork: NetworkCounters? { tableRollup?.network ?? network }
    var tableNetInRate: Double { tableRollup?.netInRate ?? netInRate }
    var tableNetOutRate: Double { tableRollup?.netOutRate ?? netOutRate }
    var tableNetTotalRate: Double { tableNetInRate + tableNetOutRate }
    var tableCPUHistory: History { tableRollup?.cpuHistory ?? cpuHistory }
    var tableMemoryHistory: History { tableRollup?.memoryHistory ?? memoryHistory }
    var tableIOHistory: History { tableRollup?.ioHistory ?? ioHistory }
    var tableGPUHistory: History { tableRollup?.gpuHistory ?? gpuHistory }
    var tableNetHistory: History { tableRollup?.netHistory ?? netHistory }
    var tablePowerHistory: History { tableRollup?.powerHistory ?? powerHistory }
    var tableAveragePower: Double { tableRollup?.averagePower ?? averagePower }
    var tableMachPorts: Int64? {
        if let tableRollup { return tableRollup.machPorts }
        return machPorts.map(Int64.init)
    }
    var tableFDCount: Int64? {
        if let tableRollup { return tableRollup.fdCount }
        return record.fdCount.map(Int64.init)
    }
}