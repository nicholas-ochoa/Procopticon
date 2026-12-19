import Combine
import Darwin
import Foundation

/// Immutable snapshot of one process, published to the UI after each update.
///
/// Snapshots are built on the store's background queue and never mutated once published, so the
/// main thread can read them freely while the next update is being computed.
public final class ProcessItem: Identifiable {
    public let key: ProcessKey
    public var id: ProcessKey { key }
    public let record: ProcessRecord
    /// Tree links of this snapshot (set before publication). The tree parent can be the
    /// responsible process rather than `record.ppid` (see `ProcessStore.treeParent`).
    public internal(set) weak var parent: ProcessItem?
    /// Children currently displayed (filtered, sorted).
    public internal(set) var children: [ProcessItem] = []
    /// The total of the process and its displayed descendants, for a collapsed row with *View ▸ Show
    /// Totals for Collapsed Rows* on; set before publication.
    public internal(set) var subtreeAggregate: ProcessAggregate?
    /// The first custom highlight rule the process matches (see `ProcessStore.highlightFilters`);
    /// set for displayed processes before publication.
    public internal(set) var customHighlight: UUID?

    /// The values that add up across processes; see `shown` for what the process list shows.
    public let metrics: ProcessMetrics
    public let firstSeen: Date
    public let removedAt: Date?
    public let isInitial: Bool
    /// For GUI applications, whether the window server finds them responding to events; nil for
    /// processes without a user interface. See `AppResponsiveness`.
    public let responding: Bool?
    /// When the application stopped responding, while it isn't.
    public let notRespondingSince: Date?
    /// Power assertions the process holds, or that another holds on its behalf.
    public let assertions: [PowerAssertion]
    /// Whether its assertions keep the Mac (or the display) awake.
    public let sleepPrevention: SleepPrevention?
    /// The microphone, camera or screen recording it's using; see `SensorMonitor`.
    public let sensors: SensorUse
    /// Cached so hot paths (sorting, cell drawing) don't repeat lookups.
    public let userName: String
    public let bundleInfo: ExecutableBundleInfo?

    init(_ s: ProcessState) {
        key = s.record.key
        record = s.record
        metrics = ProcessMetrics(s)
        firstSeen = s.firstSeen
        removedAt = s.removedAt
        isInitial = s.isInitial
        responding = s.responding
        notRespondingSince = s.notRespondingSince
        assertions = s.assertions
        sleepPrevention = s.assertions.sleepPrevention
        sensors = s.sensors
        userName = s.userName
        bundleInfo = s.bundleInfo
    }

    public var pid: Int32 { record.pid }
    public var name: String { record.name }

    /// The application's name for an app's main executable (e.g. "Parallels Desktop" for
    /// prl_client_app), otherwise the executable name.
    public var displayName: String {
        if let b = bundleInfo, b.isApplication, b.isMainExecutable, let appName = b.displayName, !appName.isEmpty {
            return appName
        }
        return name
    }
    public var stats: TaskStats? { record.stats }
    public var isRemoved: Bool { removedAt != nil }
    public var isNotResponding: Bool { responding == false }

    /// Description column: bundle display name, otherwise empty.
    public var displayDescription: String {
        bundleInfo?.displayName ?? ""
    }

    public var signing: SigningInfo? {
        guard let path = record.path, !path.isEmpty else { return nil }
        return SigningCache.shared.info(for: path)
    }

    /// What the process list shows: the subtree's total on a collapsed row that has one, otherwise
    /// the process's own values.
    public var shown: ProcessMetrics { subtreeAggregate?.metrics ?? metrics }

    // The process's own values, which everything but the list's cells uses (alerts, search,
    // Properties).
    public var cpu: Double { metrics.cpu }
    public var cpuUser: Double { metrics.cpuUser }
    public var cpuKernel: Double { metrics.cpuKernel }
    public var diskReadRate: Double { metrics.diskReadRate }
    public var diskWriteRate: Double { metrics.diskWriteRate }
    public var memoryDelta: Int64 { metrics.memoryDelta }
    public var faultsDelta: Int64 { metrics.faultsDelta }
    public var pageinsDelta: Int64 { metrics.pageinsDelta }
    public var contextSwitchesDelta: Int64 { metrics.contextSwitchesDelta }
    public var syscallsDelta: Int64 { metrics.syscallsDelta }
    public var wakeupsDelta: Int64 { metrics.wakeupsDelta }
    public var cyclesDelta: UInt64 { metrics.cyclesDelta }
    public var instructionsDelta: UInt64 { metrics.instructionsDelta }
    public var messagesDelta: Int64 { metrics.messagesDelta }
    public var power: Double { metrics.power }
    public var gpu: Double { metrics.gpu }
    public var gpuTimeNs: UInt64 { metrics.gpuTimeNs }
    public var network: NetworkCounters? { metrics.network }
    public var netInRate: Double { metrics.netInRate }
    public var netOutRate: Double { metrics.netOutRate }
    public var cpuHistory: History { metrics.cpuHistory }
    public var memoryHistory: History { metrics.memoryHistory }
    public var ioHistory: History { metrics.ioHistory }
    public var gpuHistory: History { metrics.gpuHistory }
    public var netHistory: History { metrics.netHistory }
    public var powerHistory: History { metrics.powerHistory }
    public var machPorts: Int? { metrics.machPorts }
    public var ioTotalRate: Double { metrics.ioTotalRate }

    /// Watts averaged over the process's life so far: the energy it has used, over how long it has
    /// run. Zero when its statistics couldn't be read.
    public var averagePower: Double {
        guard let stats else { return 0 }
        let seconds = (removedAt ?? Date()).timeIntervalSince1970 - record.startTime
        return seconds > 0 ? Double(stats.energyNj) / 1e9 / seconds : 0
    }
    public var netTotalRate: Double { metrics.netTotalRate }

    /// Text used by the search filter.
    public func matches(_ m: SearchMatcher) -> Bool {
        if m.matchesIdentifier(String(record.pid)) { return true }
        if m.matchesAny(name, record.path, record.commandLine, record.title, userName) { return true }
        if let b = bundleInfo, m.matchesAny(b.displayName, b.bundleIdentifier) { return true }
        return false
    }

    /// All descendants (displayed children only).
    public var descendants: [ProcessItem] {
        children.flatMap { [$0] + $0.descendants }
    }
}

/// Mutable sampling state for one process. Owned exclusively by the store's background queue.
final class ProcessState {
    var record: ProcessRecord
    var cpu: Double = 0
    var cpuUser: Double = 0
    var cpuKernel: Double = 0
    var diskReadRate: Double = 0
    var diskWriteRate: Double = 0
    var memoryDelta: Int64 = 0
    var faultsDelta: Int64 = 0
    var pageinsDelta: Int64 = 0
    var contextSwitchesDelta: Int64 = 0
    var syscallsDelta: Int64 = 0
    var wakeupsDelta: Int64 = 0
    var cyclesDelta: UInt64 = 0
    var instructionsDelta: UInt64 = 0
    var messagesDelta: Int64 = 0
    var power: Double = 0
    var gpu: Double = 0
    var gpuTimeNs: UInt64
    /// The GPU time last read for the process; see `GPUUsage.sample()`.
    private var lastGPUTime: UInt64
    var network: NetworkCounters?
    /// What nettop last reported for the process.
    private var lastNetwork: NetworkCounters?
    var netInRate: Double = 0
    var netOutRate: Double = 0
    var cpuHistory = History(capacity: 120)
    var memoryHistory = History(capacity: 120)
    var ioHistory = History(capacity: 120)
    var gpuHistory = History(capacity: 120)
    var netHistory = History(capacity: 120)
    var powerHistory = History(capacity: 120)
    let firstSeen = Date()
    var removedAt: Date?
    let isInitial: Bool
    var responding: Bool?
    var notRespondingSince: Date?
    var assertions: [PowerAssertion] = []
    var sensors: SensorUse = []
    var machPorts: Int?
    var userName: String
    var bundleInfo: ExecutableBundleInfo?
    private var lastSampleTime: Double

    init(record: ProcessRecord, time: Double, initial: Bool, gpuTime: UInt64 = 0, network: NetworkCounters? = nil) {
        self.record = record
        isInitial = initial
        lastSampleTime = time
        gpuTimeNs = gpuTime
        lastGPUTime = gpuTime
        self.network = network
        lastNetwork = network
        userName = UserNames.name(record.uid)
        // Resolve file-system metadata here, off the main thread.
        bundleInfo = record.path.map { BundleInfoCache.shared.info(for: $0) }
    }

    func update(record new: ProcessRecord, time: Double, cpuCount: Int, scaleToSystem: Bool, gpuTime: UInt64 = 0,
                network: NetworkCounters?? = .none) {
        let dt = max(0.001, time - lastSampleTime)
        if case .some(let counters) = network {
            updateNetwork(counters, dt: dt)
        }
        // Closing a GPU connection takes its time out of the sum; count only growth.
        let gpuDelta = gpuTime &- min(gpuTime, lastGPUTime)
        gpuTimeNs &+= gpuDelta
        lastGPUTime = gpuTime
        gpu = Double(gpuDelta) / (dt * 1e9) * 100
        if let old = record.stats, let s = new.stats {
            // Each value is a change between two samples, so it's measured only when both read its
            // source: task info for the Mach counters, rusage for memory, disk, instructions, energy
            // and wake-ups, and either for CPU times (see si_task_stats_for_pid). Otherwise it's 0,
            // rather than a lifetime's worth arriving at once when a process becomes readable (as
            // when the helper starts).
            let times = (old.hasTaskInfo || old.hasRusage) && (s.hasTaskInfo || s.hasRusage)
            let task = old.hasTaskInfo && s.hasTaskInfo
            let usage = old.hasRusage && s.hasRusage
            let divisor = dt * 1e9 * (scaleToSystem ? Double(max(1, cpuCount)) : 1) / 100
            cpuUser = times ? Double(s.userTimeNs &- min(s.userTimeNs, old.userTimeNs)) / divisor : 0
            cpuKernel = times ? Double(s.systemTimeNs &- min(s.systemTimeNs, old.systemTimeNs)) / divisor : 0
            cpu = cpuUser + cpuKernel
            diskReadRate = usage ? Double(s.diskBytesRead &- min(s.diskBytesRead, old.diskBytesRead)) / dt : 0
            diskWriteRate = usage ? Double(s.diskBytesWritten &- min(s.diskBytesWritten, old.diskBytesWritten)) / dt : 0
            memoryDelta = usage ? Int64(bitPattern: s.physFootprint) - Int64(bitPattern: old.physFootprint) : 0
            faultsDelta = task ? Int64(s.faults) - Int64(old.faults) : 0
            pageinsDelta = task ? Int64(s.pageins) - Int64(old.pageins) : 0
            contextSwitchesDelta = task ? Int64(s.contextSwitches) - Int64(old.contextSwitches) : 0
            syscallsDelta = task ? s.syscalls - old.syscalls : 0
            wakeupsDelta = usage ? Int64(bitPattern: s.wakeups &- old.wakeups) : 0
            cyclesDelta = usage ? s.cycles &- min(s.cycles, old.cycles) : 0
            instructionsDelta = usage ? s.instructions &- min(s.instructions, old.instructions) : 0
            messagesDelta = task
                ? (Int64(s.messagesSent) + Int64(s.messagesReceived)) - (Int64(old.messagesSent) + Int64(old.messagesReceived))
                : 0
            power = usage ? Double(s.energyNj &- min(s.energyNj, old.energyNj)) / 1e9 / dt : 0
        } else {
            cpu = 0
            cpuUser = 0
            cpuKernel = 0
            diskReadRate = 0
            diskWriteRate = 0
            memoryDelta = 0
            faultsDelta = 0
            pageinsDelta = 0
            contextSwitchesDelta = 0
            syscallsDelta = 0
            wakeupsDelta = 0
            cyclesDelta = 0
            instructionsDelta = 0
            messagesDelta = 0
            power = 0
        }
        if new.uid != record.uid {
            userName = UserNames.name(new.uid)
        }
        if new.path != record.path {
            bundleInfo = new.path.map { BundleInfoCache.shared.info(for: $0) }
        }
        record = new
        lastSampleTime = time
        cpuHistory.append(cpu)
        memoryHistory.append(Double(new.stats?.physFootprint ?? 0))
        ioHistory.append(diskReadRate + diskWriteRate)
        gpuHistory.append(gpu)
        netHistory.append(netInRate + netOutRate)
        powerHistory.append(power)
    }

    /// Takes nettop's latest counters for the process (nil: no open sockets). Totals only grow:
    /// nettop's numbers cover the sockets open now, so they drop when one closes.
    private func updateNetwork(_ counters: NetworkCounters?, dt: Double) {
        guard counters != nil || network != nil else { return }
        let current = counters ?? NetworkCounters()
        let last = lastNetwork ?? NetworkCounters()
        func growth(_ now: UInt64, _ before: UInt64) -> UInt64 { now &- min(now, before) }
        let bytesIn = growth(current.bytesIn, last.bytesIn)
        let bytesOut = growth(current.bytesOut, last.bytesOut)
        var total = network ?? NetworkCounters()
        total.bytesIn &+= bytesIn
        total.bytesOut &+= bytesOut
        total.packetsIn &+= growth(current.packetsIn, last.packetsIn)
        total.packetsOut &+= growth(current.packetsOut, last.packetsOut)
        network = total
        lastNetwork = current
        netInRate = Double(bytesIn) / dt
        netOutRate = Double(bytesOut) / dt
    }

    /// Takes the application's latest responsiveness (nil: not an application). Returns true when it
    /// stopped responding or started responding again.
    func updateResponding(_ value: Bool?) -> Bool {
        let was = responding
        responding = value
        if value == false {
            if notRespondingSince == nil {
                notRespondingSince = Date()
            }
        } else {
            notRespondingSince = nil
        }
        return (value == false && was != false) || (value == true && was == false)
    }

    func markRemoved() {
        removedAt = Date()
        responding = nil
        notRespondingSince = nil
        assertions = []
        sensors = []
        gpu = 0
        netInRate = 0
        netOutRate = 0
        cpu = 0
        cpuUser = 0
        cpuKernel = 0
        diskReadRate = 0
        diskWriteRate = 0
    }
}

public struct ProcessFilterOptions: Equatable {
    /// Search text; see `ProcessMatcher`.
    public var text: String = ""
    public var hideOtherUsers = false
    public var hideSystemProcesses = false
    public var hideAppleProcesses = false
    /// With `hideAppleProcesses`, the Apple-signed processes that were started by, or work for,
    /// software that isn't Apple's stay listed. It narrows nothing by itself.
    public var keepAppleProcessesOfThirdParties = false
    public var hideZombies = false
    /// How the text matches (in `.text`, `/pattern/` is a regular expression all the same).
    public var mode = SearchMode.text
    /// Only GUI applications (see `ProcessStore.applicationPids`) and the processes they started.
    public var onlyApplications = false
    /// Only applications that aren't responding (see `ProcessItem.responding`).
    public var onlyNotResponding = false
    /// Only this process and its descendants, as the tree arranges them (see `ProcessStore.treeParent`).
    /// In tree mode the process is shown as a root, without its ancestors.
    public var focus: ProcessKey?

    /// True when any option (other than the mode) narrows the list.
    public var isFiltering: Bool {
        !text.trimmingCharacters(in: .whitespaces).isEmpty || hideOtherUsers || hideSystemProcesses
            || hideAppleProcesses || hideZombies || onlyApplications || onlyNotResponding || focus != nil
    }

    public init() {}
}

/// Samples processes and system statistics periodically and maintains the process tree.
///
/// Threading: sampling, delta computation, filtering and tree building all run on a private serial
/// queue. The main thread only receives finished, immutable snapshots, so UI work never waits on
/// the kernel, the privileged helper, or the file system.
public final class ProcessStore: ObservableObject {
    public static let shared = ProcessStore()

    @Published public private(set) var revision = 0
    @Published public var paused = false
    /// Sent on the main thread after each sample (not after re-filtering), with every process it
    /// found. Sent even when a rebuild requested meanwhile supersedes the sample's snapshot, whose
    /// processes then never reach `items`.
    public let didSample = PassthroughSubject<[ProcessItem], Never>()
    /// Published snapshot (main thread).
    public private(set) var items: [ProcessKey: ProcessItem] = [:]
    /// The same items by PID; a live process wins a PID over an exited one (see `treeIndex`).
    private var itemsByPid: [Int32: ProcessItem] = [:]
    public private(set) var roots: [ProcessItem] = []
    /// Visible items in display order (depth-first).
    public private(set) var visibleItems: [ProcessItem] = []
    public let system = SystemMonitor()
    public private(set) var lastError: String?
    /// Set when the search text is an invalid regular expression or expression, or the expression
    /// fails for some processes.
    @Published public private(set) var filterError: String?
    /// Number of processes that pass the current filters (excluding ancestors kept for the tree).
    public private(set) var matchCount = 0
    public private(set) var processCount = 0
    public private(set) var totalThreads = 0
    /// Supplies the PIDs of GUI applications for the "applications only" filter (set by the app).
    /// Called on the background queue.
    public var applicationPids: () -> Set<Int32> = { [] }
    /// Supplies the applications whose responsiveness is checked, and those of them that aren't
    /// responding (set by the app). Called on the background queue at each sample.
    public var applicationResponsiveness: () -> (checked: Set<Int32>, unresponsive: Set<Int32>) = { ([], []) }
    /// Compiles the expressions of the search text and the custom highlight rules (set by the app,
    /// before `start()`; see `ProcessExpressionCompiler`). Used on the background queue.
    public var expressionEngine: (any ProcessExpressionCompiler)?
    /// Whether anything shows Mach port counts (set by the app). Counting them is costly, so it
    /// only happens while this is true, when elevated, every `portCountInterval` seconds.
    public var wantsPortCounts: () -> Bool = { false }
    public static let portCountInterval: TimeInterval = 30

    public var interval: TimeInterval = 1.0 {
        didSet { if oldValue != interval { schedule() } }
    }
    public var highlightDuration: TimeInterval = 2.0
    public var scaleCPUToSystem = true
    public var treeMode = true {
        didSet { if oldValue != treeMode { rebuild() } }
    }
    public var aggregateCollapsedStats = false {
        didSet { if oldValue != aggregateCollapsedStats { rebuild() } }
    }
    public var collapsedProcessKeys = Set<ProcessKey>() {
        didSet {
            if aggregateCollapsedStats && oldValue != collapsedProcessKeys {
                rebuild()
            }
        }
    }
    public var filter = ProcessFilterOptions() {
        didSet { if oldValue != filter { rebuild() } }
    }
    /// Custom highlight rules, highest priority first.
    public var highlightFilters: [HighlightFilter] = [] {
        didSet { if oldValue != highlightFilters { rebuild() } }
    }

    private var timer: Timer?
    private let queue = DispatchQueue(label: "process-store", qos: .userInitiated)
    private var sampling = false
    private var cancellables = Set<AnyCancellable>()
    /// Incremented for every requested publication; stale results are dropped.
    private var generation = 0

    // Background-queue state.
    private var states: [ProcessKey: ProcessState] = [:]
    private var hasSampled = false
    /// Applications' own processes, kept while they're listed, so that once one exits and leaves
    /// the running applications, "Apps" still shows it and what it started until they're gone.
    private var appKeys = Set<ProcessKey>()
    private var needsInterfaceBaseline = true
    private var portCounts: [Int32: Int] = [:]
    private var portCountsTime = Date.distantPast
    private var countingPorts = false

    public init() {
        NotificationCenter.default.publisher(for: Elevation.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshNow() }
            .store(in: &cancellables)
        // Cached Apple-signing answers arrive asynchronously; apply them to the filter as soon
        // as a batch finishes, including while the process list is updating normally.
        NotificationCenter.default.publisher(for: SigningCache.didUpdateNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.filter.hideAppleProcesses else { return }
                self.rebuild()
            }
            .store(in: &cancellables)
    }

    public func start() {
        if timer == nil {
            refreshNow()
            schedule()
        }
    }

    private func schedule() {
        timer?.invalidate()
        guard interval > 0 else { return }
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            guard let self, !self.paused else { return }
            self.refreshNow()
        }
        t.tolerance = interval * 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private struct BuildOptions {
        var filter: ProcessFilterOptions
        var highlightFilters: [HighlightFilter]
        var treeMode: Bool
        var aggregateCollapsedStats: Bool
        var collapsedProcessKeys: Set<ProcessKey>
        var highlightDuration: TimeInterval
        var interval: TimeInterval
        var scaleCPUToSystem: Bool
        var cpuCount: Int
    }

    private var currentOptions: BuildOptions {
        let aggregate = aggregateCollapsedStats && treeMode
        return BuildOptions(filter: filter, highlightFilters: highlightFilters, treeMode: treeMode,
                            aggregateCollapsedStats: aggregate,
                            collapsedProcessKeys: aggregate ? collapsedProcessKeys : [],
                            highlightDuration: highlightDuration, interval: interval, scaleCPUToSystem: scaleCPUToSystem,
                            cpuCount: max(1, system.logicalCPUCount))
    }

    private struct Snapshot {
        var items: [ProcessKey: ProcessItem]
        var byPid: [Int32: ProcessItem]
        var roots: [ProcessItem]
        var visible: [ProcessItem]
        var matchCount: Int
        var processCount: Int
        var totalThreads: Int
        var filterError: String?
    }

    /// Samples now (main thread entry point). Ignored while a sample is in flight.
    public func refreshNow() {
        guard !sampling else { return }
        sampling = true
        generation &+= 1
        let gen = generation
        let options = currentOptions
        queue.async { [weak self] in
            guard let self else { return }
            let response = Elevation.shared.perform(.sampleProcesses)
            let responsiveness = self.applicationResponsiveness()
            let assertions = PowerAssertions.byProcess()
            let sensors = SensorMonitor.shared.sample()
            let gpuTimes = GPUUsage.sample()
            let network = NetworkUsage.sample()
            // netstat's true interface totals, once (see InterfaceCounters).
            let interfaceBaseline = self.needsInterfaceBaseline ? InterfaceCounters.netstat() : nil
            self.needsInterfaceBaseline = false
            let sys = SystemSampler.sample()
            let time = Date().timeIntervalSince1970
            var error: String?
            if case .processes(let records) = response, records.isEmpty {
                // The kernel's process list couldn't be read. Not "every process has exited":
                // keep the last list rather than log, alert on and gray out all of it.
                error = "The process list couldn't be read."
            } else if case .processes(let records) = response {
                self.merge(records, gpuTimes: gpuTimes, network: network, responsiveness: responsiveness, assertions: assertions,
                           sensors: sensors, time: time, options: options)
            } else if case .failure(let e) = response {
                error = e.message
            }
            self.countPortsIfNeeded()
            let snapshot = self.buildSnapshot(options)
            DispatchQueue.main.async {
                self.sampling = false
                self.lastError = error
                self.system.update(sys, processes: snapshot.items.values, interfaceBaseline: interfaceBaseline)
                self.publish(snapshot, generation: gen)
                self.didSample.send(Array(snapshot.items.values))
            }
        }
    }

    /// Starts a Mach port count in the background when one is wanted and due. Background queue.
    private func countPortsIfNeeded() {
        guard wantsPortCounts(), Elevation.shared.isElevated else {
            portCounts = [:]
            return
        }
        guard !countingPorts, Date().timeIntervalSince(portCountsTime) >= Self.portCountInterval else { return }
        countingPorts = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let response = Elevation.shared.perform(.machPortCounts)
            self?.queue.async {
                guard let self else { return }
                if case .portCounts(let counts) = response {
                    self.portCounts = counts
                }
                self.portCountsTime = Date()
                self.countingPorts = false
            }
        }
    }

    /// Re-filters and re-arranges the current data (e.g. after the search text changed).
    public func rebuild() {
        generation &+= 1
        let gen = generation
        let options = currentOptions
        queue.async { [weak self] in
            guard let self else { return }
            let snapshot = self.buildSnapshot(options)
            DispatchQueue.main.async {
                self.publish(snapshot, generation: gen)
            }
        }
    }

    private func publish(_ s: Snapshot, generation gen: Int) {
        // A newer request (e.g. another keystroke) supersedes this one; its result will follow.
        guard gen == generation else { return }
        items = s.items
        itemsByPid = s.byPid
        roots = s.roots
        visibleItems = s.visible
        matchCount = s.matchCount
        processCount = s.processCount
        totalThreads = s.totalThreads
        if filterError != s.filterError {
            filterError = s.filterError
        }
        revision &+= 1
    }

    public func item(pid: Int32) -> ProcessItem? {
        itemsByPid[pid].flatMap { $0.isRemoved ? nil : $0 }
    }

    public func item(_ key: ProcessKey) -> ProcessItem? { items[key] }

    /// Every running process below `root` in the tree, parents before their children. Unlike
    /// `ProcessItem.descendants`, this doesn't depend on what the list shows: List view, a search
    /// and the quick filters leave children out of it that an action on "the tree" still means.
    public func descendants(of root: ProcessItem) -> [ProcessItem] {
        var children: [ProcessKey: [ProcessItem]] = [:]
        for item in items.values where !item.isRemoved {
            if let parent = Self.treeParent(of: item, in: itemsByPid) {
                children[parent.key, default: []].append(item)
            }
        }
        var result: [ProcessItem] = []
        var seen: Set<ProcessKey> = [root.key]
        var pending = [root.key]
        while let key = pending.popLast() {
            let below = (children[key] ?? []).filter { seen.insert($0.key).inserted }.sorted { $0.pid < $1.pid }
            result.append(contentsOf: below)
            pending.append(contentsOf: below.map(\.key))
        }
        return result
    }

    // MARK: Background queue

    /// `network` is nil when nettop couldn't be sampled; processes then keep their last counters.
    private func merge(_ records: [ProcessRecord], gpuTimes: [Int32: UInt64], network: [Int32: NetworkCounters]?,
                       responsiveness: (checked: Set<Int32>, unresponsive: Set<Int32>), assertions: [Int32: [PowerAssertion]],
                       sensors: SensorSnapshot, time: Double, options: BuildOptions) {
        // Every process is new to the first sample, and reading each one's bundle in turn as its
        // state was created was the longest part of it.
        BundleInfoCache.shared.preload(records.lazy.filter { self.states[$0.key] == nil }.compactMap(\.path))
        var seen = Set<ProcessKey>()
        seen.reserveCapacity(records.count)
        for r in records {
            seen.insert(r.key)
            let state: ProcessState
            if let existing = states[r.key] {
                state = existing
                // Back in the list after a sample that missed it: it never exited.
                existing.removedAt = nil
                state.update(record: r, time: time, cpuCount: options.cpuCount, scaleToSystem: options.scaleCPUToSystem,
                             gpuTime: gpuTimes[r.pid] ?? 0, network: network.map { $0[r.pid] })
            } else {
                state = ProcessState(record: r, time: time, initial: !hasSampled, gpuTime: gpuTimes[r.pid] ?? 0,
                                     network: network?[r.pid])
                states[r.key] = state
                if hasSampled {
                    EventLog.shared.add(.processStarted, pid: r.pid,
                                        "\(r.name) (\(r.pid)) started by \(UserNames.name(r.uid)), parent \(r.ppid)\(r.commandLine.map { ": \($0)" } ?? "")")
                }
            }
            let hungSince = state.notRespondingSince
            let responding: Bool? = responsiveness.checked.contains(r.pid) ? !responsiveness.unresponsive.contains(r.pid) : nil
            if state.updateResponding(responding) {
                if responding == false {
                    EventLog.shared.add(.notResponding, pid: r.pid, "\(r.name) (\(r.pid)) is not responding")
                } else if let hungSince {
                    EventLog.shared.add(.responding, pid: r.pid,
                                        "\(r.name) (\(r.pid)) is responding again after \(Fmt.relative(seconds: Date().timeIntervalSince(hungSince)))")
                }
            }
            let held = assertions[r.pid] ?? []
            let before = state.assertions.sleepPrevention
            state.assertions = held
            let after = held.sleepPrevention
            if hasSampled, before != after {
                if let after, let a = held.first(where: { $0.sleepPrevention == after }) {
                    let what = after == .display ? "the display on" : "the Mac awake"
                    EventLog.shared.add(.power, pid: r.pid, "\(r.name) (\(r.pid)) is keeping \(what): \(a.type) “\(a.name)”")
                } else if after == nil {
                    EventLog.shared.add(.power, pid: r.pid, "\(r.name) (\(r.pid)) no longer keeps the Mac awake")
                }
            }
            let bundle = state.bundleInfo
            let using = sensors.use(pid: r.pid, bundleIdentifier: bundle?.bundleIdentifier,
                                    isAppMainExecutable: bundle?.isApplication == true && bundle?.isMainExecutable == true)
            if hasSampled, using != state.sensors {
                let started = using.subtracting(state.sensors)
                let stopped = state.sensors.subtracting(using)
                if !started.isEmpty {
                    EventLog.shared.add(.privacy, pid: r.pid, "\(r.name) (\(r.pid)) started using the \(started.names.joined(separator: " and "))")
                }
                if !stopped.isEmpty {
                    EventLog.shared.add(.privacy, pid: r.pid, "\(r.name) (\(r.pid)) stopped using the \(stopped.names.joined(separator: " and "))")
                }
            }
            state.sensors = using
            state.machPorts = portCounts[r.pid]
        }
        let now = Date()
        // Exited processes stay, highlighted, for the highlight duration and through the next
        // scheduled refresh: an extra one (after a kill, say) that finds a process gone just
        // before it doesn't cut that short.
        let keepRemoved = max(options.highlightDuration, options.interval / 2)
        for (key, state) in states where !seen.contains(key) {
            if let removed = state.removedAt {
                if now.timeIntervalSince(removed) >= keepRemoved {
                    states.removeValue(forKey: key)
                }
            } else {
                state.markRemoved()
                let lifetime = Fmt.relative(seconds: Date().timeIntervalSince1970 - state.record.startTime)
                EventLog.shared.add(.processExited, pid: state.record.pid, "\(state.record.name) (\(state.record.pid)) exited after \(lifetime)")
            }
        }
        hasSampled = true
    }

    /// Creates fresh immutable items, links the tree, filters and orders it.
    private func buildSnapshot(_ options: BuildOptions) -> Snapshot {
        var items: [ProcessKey: ProcessItem] = [:]
        items.reserveCapacity(states.count)
        var processCount = 0
        var threads = 0
        for (key, state) in states {
            let item = ProcessItem(state)
            items[key] = item
            if item.removedAt == nil {
                processCount += 1
                threads += Int(item.record.stats?.threadCount ?? 0)
            }
        }
        let byPid = Self.treeIndex(items.values)
        let f = options.filter
        let matcher = ProcessMatcher(f.text, mode: f.mode, engine: expressionEngine)
        var expressionErrors = ExpressionErrors()
        let me = Elevation.interactiveUid
        let appPids = f.onlyApplications ? applicationPids() : []
        if f.onlyApplications {
            appKeys.formIntersection(items.keys)
            for item in items.values where !item.isRemoved && appPids.contains(item.pid) {
                appKeys.insert(item.key)
            }
        }

        func parentOf(_ item: ProcessItem) -> ProcessItem? {
            Self.treeParent(of: item, in: byPid)
        }

        // With "Apps", processes started by or for a GUI application (helpers, XPC services, a
        // terminal's shells and everything they run) count as part of it. Memoized so each chain
        // is walked once.
        var inApp: [ProcessKey: Bool] = [:]
        func belongsToApp(_ item: ProcessItem) -> Bool {
            var chain: [ProcessKey] = []
            var node: ProcessItem? = item
            var result = false
            while let n = node {
                if n.isRemoved ? appKeys.contains(n.key) : appPids.contains(n.record.pid) {
                    result = true
                    break
                }
                if let known = inApp[n.key] {
                    result = known
                    break
                }
                chain.append(n.key)
                node = chain.count < 512 ? parentOf(n) : nil
            }
            for key in chain {
                inApp[key] = result
            }
            return result
        }

        let focused = f.focus.map { Self.subtree(of: $0, in: items.values, byPid: byPid) }

        var thirdPartyAbove: [ProcessKey: Bool] = [:]
        var appleSigningByPath: [String: Bool?] = [:]
        func knownAppleSigning(_ item: ProcessItem) -> Bool? {
            guard let path = item.record.path, !path.isEmpty else { return nil }
            if let cached = appleSigningByPath[path] { return cached }
            let result = SigningCache.shared.appleSigned(for: path)
            appleSigningByPath[path] = result
            return result
        }
        func worksForThirdParty(_ item: ProcessItem) -> Bool {
            Self.worksForThirdParty(item, in: byPid, known: &thirdPartyAbove, isAppleSigned: knownAppleSigning)
        }

        func passesOptions(_ item: ProcessItem) -> Bool {
            if let focused, !focused.contains(item.key) { return false }
            let r = item.record
            if f.hideOtherUsers, r.uid != me { return false }
            if f.hideSystemProcesses, r.uid < 500, r.uid != me { return false }
            if f.hideZombies, r.isZombie { return false }
            if f.onlyNotResponding, !item.isNotResponding { return false }
            if f.onlyApplications, !belongsToApp(item) { return false }
            if f.hideAppleProcesses, knownAppleSigning(item) == true,
               !(f.keepAppleProcessesOfThirdParties && worksForThirdParty(item)) {
                return false
            }
            return true
        }

        var childMap: [ProcessKey: [ProcessItem]] = [:]
        var rootList: [ProcessItem] = []
        for item in items.values {
            // The focused process heads its subtree, so its ancestors don't show above it.
            if options.treeMode, item.key != f.focus, let parent = parentOf(item) {
                item.parent = parent
                childMap[parent.key, default: []].append(item)
            } else {
                rootList.append(item)
            }
        }

        // Visibility: option filters + search (ancestors of matches stay visible in tree mode).
        var visible = Set<ProcessKey>()
        var matched = 0
        func matchesSearch(_ item: ProcessItem) -> Bool {
            switch matcher.evaluate(item) {
            case .success(let matches):
                return matches
            case .failure(let error):
                expressionErrors.record(error)
                return false
            }
        }
        if matcher.isValid {
            for item in items.values where passesOptions(item) && matchesSearch(item) {
                if !item.isRemoved { matched += 1 }
                var node: ProcessItem? = item
                while let n = node, !visible.contains(n.key) {
                    visible.insert(n.key)
                    node = options.treeMode ? n.parent : nil
                }
            }
        }

        // Creation order; the table applies any user-selected column sort itself.
        let byCreation: (ProcessItem, ProcessItem) -> Bool = { a, b in
            a.record.startMicros != b.record.startMicros ? a.record.startMicros < b.record.startMicros : a.pid < b.pid
        }
        func arrange(_ list: [ProcessItem]) -> [ProcessItem] {
            list.filter { visible.contains($0.key) }.sorted(by: byCreation)
        }
        var ordered: [ProcessItem] = []
        ordered.reserveCapacity(visible.count)
        func walk(_ item: ProcessItem) {
            ordered.append(item)
            item.children = arrange(childMap[item.key] ?? [])
            item.children.forEach(walk)
        }
        let roots = arrange(rootList)
        roots.forEach(walk)
        if options.aggregateCollapsedStats {
            ProcessAggregate.assignCollapsed(roots: roots, collapsed: options.collapsedProcessKeys)
        }
        highlight(ordered, options.highlightFilters)
        return Snapshot(items: items, byPid: byPid, roots: roots, visible: ordered, matchCount: matched,
                        processCount: processCount, totalThreads: threads,
                        filterError: matcher.error ?? expressionErrors.summary(rows: "processes"))
    }

    /// Gives each process the first custom highlight rule it matches. Rules without text, or with
    /// text that doesn't work, match nothing.
    private func highlight(_ items: [ProcessItem], _ rules: [HighlightFilter]) {
        let matchers = rules.compactMap { rule -> (id: UUID, matcher: ProcessMatcher)? in
            let matcher = ProcessMatcher(rule.text, mode: rule.mode, engine: expressionEngine)
            return matcher.isEmpty || !matcher.isValid ? nil : (rule.id, matcher)
        }
        guard !matchers.isEmpty else { return }
        for item in items {
            item.customHighlight = matchers.first { $0.matcher.matches(item) }?.id
        }
    }

    /// Processes by PID, for `treeParent`. Exited processes are in it too, so one that exits with
    /// its parent stays under it while both are listed; a live process wins a PID over an exited
    /// one, and the later start wins a PID used twice.
    static func treeIndex(_ items: some Sequence<ProcessItem>) -> [Int32: ProcessItem] {
        Dictionary(items.map { ($0.pid, $0) }, uniquingKeysWith: { a, b in
            if a.isRemoved != b.isRemoved {
                return a.isRemoved ? b : a
            }
            return a.record.startMicros > b.record.startMicros ? a : b
        })
    }

    /// `root` and every process under it, following `treeParent`. Empty when `root` isn't among `items`.
    static func subtree(of root: ProcessKey, in items: some Collection<ProcessItem>, byPid: [Int32: ProcessItem]) -> Set<ProcessKey> {
        guard items.contains(where: { $0.key == root }) else { return [] }
        // Memoized so each chain is walked once.
        var inside: [ProcessKey: Bool] = [root: true]
        for item in items {
            var chain: [ProcessKey] = []
            var node: ProcessItem? = item
            var result = false
            while let n = node {
                if let known = inside[n.key] {
                    result = known
                    break
                }
                chain.append(n.key)
                node = chain.count < 512 ? treeParent(of: n, in: byPid) : nil
            }
            for key in chain {
                inside[key] = result
            }
        }
        return Set(inside.compactMap { $0.value ? $0.key : nil })
    }


    /// True when `item` was started by, or works for, software that isn't Apple's: a web view's
    /// content process, an XPC service launchd runs for an app, a shell a third-party tool
    /// started. The processes it answers to are the ones above it in the tree and, at each of
    /// them, the process macOS holds responsible, which a real parent other than launchd hides
    /// from the tree. One of them has to be known not to be Apple-signed; a signature that isn't
    /// known decides nothing, and the walk goes on past it.
    ///
    /// `known` holds the answers found so far, so each chain is walked once per rebuild.
    static func worksForThirdParty(_ item: ProcessItem, in byPid: [Int32: ProcessItem],
                                   known: inout [ProcessKey: Bool],
                                   isAppleSigned: (ProcessItem) -> Bool?) -> Bool {
        var chain: [ProcessKey] = []
        var node: ProcessItem? = item
        var result = false
        while let n = node {
            if let answer = known[n.key] {
                result = answer
                break
            }
            chain.append(n.key)
            let parent = treeParent(of: n, in: byPid)
            if let parent, isAppleSigned(parent) == false {
                result = true
                break
            }
            if let responsible = responsibleProcess(of: n, in: byPid), responsible !== parent,
               isAppleSigned(responsible) == false {
                result = true
                break
            }
            // A parent may have started in the same microsecond, so the links alone don't rule
            // out a cycle; the limit does.
            node = chain.count < 512 ? parent : nil
        }
        for key in chain {
            known[key] = result
        }
        return result
    }

    /// The process macOS holds responsible for `item`, when it is another one that started
    /// before it. A reused PID that started later isn't it.
    private static func responsibleProcess(of item: ProcessItem, in byPid: [Int32: ProcessItem]) -> ProcessItem? {
        guard let pid = item.record.responsiblePid,
              pid != item.pid,
              let process = byPid[pid],
              process.record.startMicros < item.record.startMicros else { return nil }
        return process
    }

    /// The process `item` is listed under in the tree. Like Activity Monitor, that is the
    /// process that started it, except that processes launchd started on another's behalf (XPC
    /// services, helpers that daemonized) go under the process responsible for them. A reused PID
    /// that started later is neither.
    static func treeParent(of item: ProcessItem, in byPid: [Int32: ProcessItem]) -> ProcessItem? {
        let r = item.record
        var parent: ProcessItem?
        if r.pid != r.ppid, let p = byPid[r.ppid], p.record.startMicros <= r.startMicros || r.ppid == 0 {
            parent = p
        }
        // Strictly earlier, so these links can't form a cycle.
        if parent == nil || r.ppid == 1,
           let p = responsibleProcess(of: item, in: byPid) {
            return p
        }
        return parent
    }

    /// Highlight state for row coloring.
    public func isNew(_ item: ProcessItem) -> Bool {
        !item.isInitial && item.removedAt == nil && Date().timeIntervalSince(item.firstSeen) < highlightDuration
    }
}

/// System-wide counters and histories.
public final class SystemMonitor {
    public private(set) var last: SystemSnapshot?
    public private(set) var cpuTotal = History()
    public private(set) var cpuUser = History()
    public private(set) var cpuKernel = History()
    public private(set) var perCore: [History] = []
    /// System (kernel) share of each core, parallel to `perCore`.
    public private(set) var perCoreKernel: [History] = []
    public private(set) var memoryUsed = History()
    public private(set) var memoryCompressed = History()
    public private(set) var memoryWired = History()
    public private(set) var swapUsed = History()
    /// Memory pressure as a percentage (100 minus the share the system considers available).
    public private(set) var memoryPressure = History()
    /// The pressure level at each sample (1 normal, 2 warning, 4 critical), parallel to `memoryPressure`.
    public private(set) var memoryPressureLevel = History()
    public private(set) var diskRead = History()
    public private(set) var diskWrite = History()
    public private(set) var diskReadOps = History()
    public private(set) var diskWriteOps = History()
    public private(set) var netIn = History()
    public private(set) var netOut = History()
    public private(set) var netInPackets = History()
    public private(set) var netOutPackets = History()
    public private(set) var gpu = History()
    public private(set) var power = History()
    /// The system's thermal state at each sample (0 nominal, 1 fair, 2 serious, 3 critical).
    public private(set) var thermalLevel = History()
    public private(set) var thermalState: ProcessInfo.ThermalState = .nominal
    /// Name of the top CPU consumer at each sample (parallel to cpuTotal).
    public private(set) var topCPUProcess: [String] = []
    public private(set) var topIOProcess: [String] = []
    public private(set) var topGPUProcess: [String] = []

    public private(set) var cpuUsage: Double = 0
    public private(set) var cpuUserUsage: Double = 0
    public private(set) var cpuKernelUsage: Double = 0
    public private(set) var coreUsage: [Double] = []
    public private(set) var diskReadRate: Double = 0
    public private(set) var diskWriteRate: Double = 0
    public private(set) var diskReadOpsRate: Double = 0
    public private(set) var diskWriteOpsRate: Double = 0
    public private(set) var netInRate: Double = 0
    public private(set) var netOutRate: Double = 0
    public private(set) var netInPacketsRate: Double = 0
    public private(set) var netOutPacketsRate: Double = 0
    /// Totals since boot over the non-loopback interfaces.
    public private(set) var netBytesIn: UInt64 = 0
    /// True totals per interface; see `InterfaceCounters`.
    public private(set) var interfaceTotals: [String: InterfaceCounters.Totals] = [:]
    public private(set) var netBytesOut: UInt64 = 0
    public private(set) var netPacketsIn: UInt64 = 0
    public private(set) var netPacketsOut: UInt64 = 0
    public private(set) var interfaceRates: [String: (rx: Double, tx: Double)] = [:]
    public private(set) var faultsRate: Double = 0
    public private(set) var pageinsRate: Double = 0
    public private(set) var pageoutsRate: Double = 0
    public private(set) var swapinsRate: Double = 0
    public private(set) var swapoutsRate: Double = 0
    public private(set) var compressionsRate: Double = 0
    public private(set) var decompressionsRate: Double = 0
    public private(set) var processPower: Double = 0

    public var logicalCPUCount: Int { last?.cpus.count ?? ProcessInfo.processInfo.activeProcessorCount }

    public init() {}

    /// `interfaceBaseline`: netstat's totals, passed with the first snapshot.
    func update(_ s: SystemSnapshot, processes: Dictionary<ProcessKey, ProcessItem>.Values,
                interfaceBaseline: [String: InterfaceCounters.Totals]? = nil) {
        defer { last = s }
        guard let prev = last else {
            perCore = Array(repeating: History(), count: s.cpus.count)
            perCoreKernel = perCore
            for i in s.interfaces {
                interfaceTotals[i.name] = interfaceBaseline?[i.name] ?? InterfaceCounters.Totals(i)
            }
            return
        }
        let dt = max(0.001, s.timestamp - prev.timestamp)
        thermalState = ProcessInfo.processInfo.thermalState
        thermalLevel.append(Double(thermalState.rawValue))
        // CPU
        var totalUser: UInt64 = 0, totalSys: UInt64 = 0, totalAll: UInt64 = 0
        var cores: [Double] = []
        var coresKernel: [Double] = []
        for (i, c) in s.cpus.enumerated() where i < prev.cpus.count {
            let p = prev.cpus[i]
            let u = (c.user &- p.user) &+ (c.nice &- p.nice)
            let sy = c.system &- p.system
            let all = c.total &- p.total
            totalUser &+= u
            totalSys &+= sy
            totalAll &+= all
            cores.append(all > 0 ? Double(u + sy) / Double(all) * 100 : 0)
            coresKernel.append(all > 0 ? Double(sy) / Double(all) * 100 : 0)
        }
        if perCore.count != cores.count {
            perCore = Array(repeating: History(), count: cores.count)
            perCoreKernel = perCore
        }
        for (i, v) in cores.enumerated() {
            perCore[i].append(v)
            perCoreKernel[i].append(coresKernel[i])
        }
        coreUsage = cores
        cpuUserUsage = totalAll > 0 ? Double(totalUser) / Double(totalAll) * 100 : 0
        cpuKernelUsage = totalAll > 0 ? Double(totalSys) / Double(totalAll) * 100 : 0
        cpuUsage = cpuUserUsage + cpuKernelUsage
        cpuTotal.append(cpuUsage)
        cpuUser.append(cpuUserUsage)
        cpuKernel.append(cpuKernelUsage)

        // Memory
        memoryUsed.append(Double(s.vm.usedBytes))
        memoryCompressed.append(Double(s.vm.compressedBytes))
        memoryWired.append(Double(s.vm.wiredBytes))
        swapUsed.append(Double(s.vm.swapUsed))
        memoryPressure.append(Double(100 - min(100, max(0, s.vm.availablePercent))))
        memoryPressureLevel.append(Double(s.vm.pressureLevel))
        func r(_ a: UInt64, _ b: UInt64) -> Double { Double(a &- min(a, b)) / dt }
        faultsRate = r(s.vm.faults, prev.vm.faults)
        pageinsRate = r(s.vm.pageins, prev.vm.pageins)
        pageoutsRate = r(s.vm.pageouts, prev.vm.pageouts)
        swapinsRate = r(s.vm.swapins, prev.vm.swapins)
        swapoutsRate = r(s.vm.swapouts, prev.vm.swapouts)
        compressionsRate = r(s.vm.compressions, prev.vm.compressions)
        decompressionsRate = r(s.vm.decompressions, prev.vm.decompressions)

        // Disk
        diskReadRate = r(s.disk.bytesRead, prev.disk.bytesRead)
        diskWriteRate = r(s.disk.bytesWritten, prev.disk.bytesWritten)
        diskReadOpsRate = r(s.disk.opsRead, prev.disk.opsRead)
        diskWriteOpsRate = r(s.disk.opsWritten, prev.disk.opsWritten)
        diskRead.append(diskReadRate)
        diskWrite.append(diskWriteRate)
        diskReadOps.append(diskReadOpsRate)
        diskWriteOps.append(diskWriteOpsRate)

        // Network (exclude loopback)
        var rx = 0.0, tx = 0.0, rxp = 0.0, txp = 0.0
        var rates: [String: (Double, Double)] = [:]
        let prevIfs = Dictionary(prev.interfaces.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        for i in s.interfaces {
            guard let p = prevIfs[i.name] else {
                interfaceTotals[i.name] = InterfaceCounters.Totals(i)
                continue
            }
            // The kernel's byte counts wrap at 32 bits for this process.
            let grown = InterfaceCounters.Totals(
                bytesIn: InterfaceCounters.growth(i.ibytes, p.ibytes), bytesOut: InterfaceCounters.growth(i.obytes, p.obytes),
                packetsIn: InterfaceCounters.growth(i.ipackets, p.ipackets), packetsOut: InterfaceCounters.growth(i.opackets, p.opackets))
            var total = interfaceTotals[i.name] ?? InterfaceCounters.Totals()
            total.bytesIn &+= grown.bytesIn
            total.bytesOut &+= grown.bytesOut
            total.packetsIn &+= grown.packetsIn
            total.packetsOut &+= grown.packetsOut
            interfaceTotals[i.name] = total
            let irx = Double(grown.bytesIn) / dt
            let itx = Double(grown.bytesOut) / dt
            rates[i.name] = (irx, itx)
            if !i.isLoopback {
                rx += irx
                tx += itx
                rxp += Double(grown.packetsIn) / dt
                txp += Double(grown.packetsOut) / dt
            }
        }
        var bytesIn: UInt64 = 0, bytesOut: UInt64 = 0, packetsIn: UInt64 = 0, packetsOut: UInt64 = 0
        for i in s.interfaces where !i.isLoopback {
            guard let t = interfaceTotals[i.name] else { continue }
            bytesIn &+= t.bytesIn
            bytesOut &+= t.bytesOut
            packetsIn &+= t.packetsIn
            packetsOut &+= t.packetsOut
        }
        netBytesIn = bytesIn
        netBytesOut = bytesOut
        netPacketsIn = packetsIn
        netPacketsOut = packetsOut
        interfaceRates = rates
        netInRate = rx
        netOutRate = tx
        netInPacketsRate = rxp
        netOutPacketsRate = txp
        netInPackets.append(rxp)
        netOutPackets.append(txp)
        netIn.append(rx)
        netOut.append(tx)

        gpu.append(s.gpus.map(\.utilization).max() ?? 0)

        var topCPU: ProcessItem?
        var topIO: ProcessItem?
        var topGPU: ProcessItem?
        var watts = 0.0
        for p in processes where !p.isRemoved {
            if topCPU == nil || p.cpu > topCPU!.cpu { topCPU = p }
            if topIO == nil || p.ioTotalRate > topIO!.ioTotalRate { topIO = p }
            if p.gpu > (topGPU?.gpu ?? 0) { topGPU = p }
            watts += p.power
        }
        processPower = watts
        power.append(watts)
        func label(_ p: ProcessItem?, _ value: String) -> String {
            guard let p else { return "" }
            return "\(p.name) (\(p.pid)): \(value)"
        }
        topCPUProcess.append(label(topCPU, String(format: "%.1f%%", topCPU?.cpu ?? 0)))
        topIOProcess.append(label(topIO, Fmt.rate(topIO?.ioTotalRate ?? 0)))
        topGPUProcess.append(label(topGPU, String(format: "%.1f%%", topGPU?.gpu ?? 0)))
        if topCPUProcess.count > cpuTotal.capacity { topCPUProcess.removeFirst() }
        if topIOProcess.count > cpuTotal.capacity { topIOProcess.removeFirst() }
        if topGPUProcess.count > cpuTotal.capacity { topGPUProcess.removeFirst() }
    }
}
