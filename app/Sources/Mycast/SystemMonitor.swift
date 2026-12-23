import Darwin
import Foundation
import IOKit.ps

struct ProcessStat: Identifiable, Equatable {
    let id: Int
    let name: String
    let value: String
}

/// Zero-overhead native macOS system monitor (CPU, RAM, Disk, Power, Network, Hardware Info)
/// using direct Darwin Mach / sysctl / getifaddrs / IOKit syscalls.
/// Only polls while the launcher is visible (0% CPU when hidden).
@MainActor
final class SystemMonitor: ObservableObject {
    // Condensed capsule metrics
    @Published var cpuPercent: Int = 0
    @Published var cpuUserPercent: Int = 0
    @Published var cpuSysPercent: Int = 0
    @Published var cpuIdlePercent: Int = 100
    @Published var perCoreUsage: [Int] = []
    @Published var loadAverages: [Double] = [0, 0, 0]
    @Published var ramPercent: Int = 0
    @Published var diskPercent: Int = 0
    @Published var batteryPercent: Int = 100
    @Published var netDownText: String = "0K"
    @Published var netUpText: String = "0K"

    // Detailed metrics (populated when expanded view is active or sampled)
    @Published var uptimeText: String = ""
    @Published var processCount: Int = 0
    @Published var macOSVersion: String = ""
    @Published var hostname: String = ""
    @Published var modelIdentifier: String = ""
    @Published var chipName: String = ""
    @Published var coreSummary: String = ""
    @Published var totalMemoryGB: Double = 0
    @Published var usedMemoryGB: Double = 0
    @Published var activeMemoryGB: Double = 0
    @Published var wiredMemoryGB: Double = 0
    @Published var compressedMemoryGB: Double = 0
    @Published var freeMemoryGB: Double = 0
    @Published var loadAverageText: String = ""
    @Published var diskUsedGB: Double = 0
    @Published var diskTotalGB: Double = 0
    @Published var diskAvailGB: Double = 0
    @Published var volumeName: String = "Macintosh HD"
    @Published var powerSource: String = "AC Power"
    @Published var batteryStatus: String = "Charged"
    @Published var batteryTimeRemaining: String = "—"
    @Published var thermalStateText: String = "Nominal"
    @Published var localIP: String = "—"
    @Published var primaryInterface: String = "en0"
    @Published var totalDownText: String = "0 MB"
    @Published var totalUpText: String = "0 MB"
    @Published var topCPUProcesses: [ProcessStat] = []
    @Published var topMemProcesses: [ProcessStat] = []

    var detailedMode: Bool = false
    var activeTab: SystemMonitorTab = .overview

    private var timer: Timer?
    private var prevCPU: (user: UInt64, sys: UInt64, idle: UInt64, nice: UInt64)?
    private var prevPerCore: [(user: UInt64, sys: UInt64, idle: UInt64, nice: UInt64)] = []
    private var prevNet: (rx: UInt64, tx: UInt64, time: CFAbsoluteTime)?
    private var lastProcessPoll: CFAbsoluteTime = 0
    private var lastSlowPoll: CFAbsoluteTime = 0
    private var staticLoaded = false

    func start(detailed: Bool = false) {
        self.detailedMode = detailed
        if !staticLoaded {
            loadStaticInfo()
            staticLoaded = true
        }
        sample()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sample()
            }
        }
    }

    func stop() {
        detailedMode = false
        timer?.invalidate()
        timer = nil
    }

    func sample() {
        let now = CFAbsoluteTimeGetCurrent()
        updateCPU()
        if detailedMode && activeTab == .cpu {
            updatePerCoreCPU()
        }
        updateRAM()
        updateNetwork()
        if now - lastSlowPoll >= 4.0 || lastSlowPoll == 0 {
            lastSlowPoll = now
            updateDisk()
            updatePower()
        }
        if detailedMode {
            updateUptimeAndLoad()
            if activeTab == .cpu || activeTab == .memory {
                if now - lastProcessPoll >= 3.0 {
                    lastProcessPoll = now
                    updateTopProcesses()
                }
            }
        }
    }

    private func loadStaticInfo() {
        let pi = ProcessInfo.processInfo
        macOSVersion = "macOS \(pi.operatingSystemVersionString.replacingOccurrences(of: "Version ", with: ""))"
        hostname = Host.current().localizedName ?? pi.hostName
        modelIdentifier = Self.sysctlString("hw.model") ?? "Mac"
        chipName = Self.sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"

        let totalCores = pi.processorCount
        let pCores = Self.sysctlInt("hw.perflevel0.physicalcpu")
        let eCores = Self.sysctlInt("hw.perflevel1.physicalcpu")
        if pCores > 0 && eCores > 0 {
            coreSummary = "\(totalCores) (\(pCores)P + \(eCores)E)"
        } else {
            coreSummary = "\(totalCores) cores"
        }

        totalMemoryGB = Double(pi.physicalMemory) / 1_073_741_824.0
        if let vals = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]),
           let name = vals.volumeName {
            volumeName = name
        }
    }

    private func updateUptimeAndLoad() {
        let up = ProcessInfo.processInfo.systemUptime
        let days = Int(up) / 86400
        let hrs = (Int(up) % 86400) / 3600
        let mins = (Int(up) % 3600) / 60
        let newUptime: String
        if days > 0 {
            newUptime = "\(days)d \(hrs)h \(mins)m"
        } else if hrs > 0 {
            newUptime = "\(hrs)h \(mins)m"
        } else {
            newUptime = "\(mins)m"
        }
        if uptimeText != newUptime { uptimeText = newUptime }

        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) == 3 {
            let formatted = String(format: "%.2f · %.2f · %.2f", loads[0], loads[1], loads[2])
            if loadAverageText != formatted {
                loadAverageText = formatted
                loadAverages = loads
            }
        }

        // Process count via sysctl KERN_PROC_ALL
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size: size_t = 0
        if sysctl(&mib, 3, nil, &size, nil, 0) == 0 {
            let count = size / MemoryLayout<kinfo_proc>.stride
            if processCount != count { processCount = count }
        }

        let newThermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: newThermal = "Nominal"
        case .fair: newThermal = "Fair"
        case .serious: newThermal = "Serious"
        case .critical: newThermal = "Critical"
        @unknown default: newThermal = "Nominal"
        }
        if thermalStateText != newThermal { thermalStateText = newThermal }
    }

    private func updatePerCoreCPU() {
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let kr = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfo,
            &numCPUInfo
        )
        guard kr == KERN_SUCCESS, let info = cpuInfo else { return }
        defer {
            let size = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }

        let coreCount = Int(numCPUs)
        var current: [(user: UInt64, sys: UInt64, idle: UInt64, nice: UInt64)] = []
        current.reserveCapacity(coreCount)

        for i in 0..<coreCount {
            let base = i * Int(CPU_STATE_MAX)
            let u = UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_USER)])) & 0xFFFF_FFFF
            let s = UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_SYSTEM)])) & 0xFFFF_FFFF
            let id = UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_IDLE)])) & 0xFFFF_FFFF
            let n = UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_NICE)])) & 0xFFFF_FFFF
            current.append((u, s, id, n))
        }

        if prevPerCore.count == coreCount {
            var pcts: [Int] = []
            pcts.reserveCapacity(coreCount)
            for i in 0..<coreCount {
                let p = prevPerCore[i]
                let c = current[i]
                let du = c.user >= p.user ? c.user - p.user : 0
                let ds = c.sys >= p.sys ? c.sys - p.sys : 0
                let di = c.idle >= p.idle ? c.idle - p.idle : 0
                let dn = c.nice >= p.nice ? c.nice - p.nice : 0
                let total = du + ds + di + dn
                if total > 0 {
                    let pct = Int((Double(du + ds + dn) / Double(total) * 100.0).rounded())
                    pcts.append(min(100, max(0, pct)))
                } else {
                    pcts.append(0)
                }
            }
            if perCoreUsage != pcts {
                perCoreUsage = pcts
            }
        } else if perCoreUsage.isEmpty {
            perCoreUsage = Array(repeating: 0, count: coreCount)
        }
        prevPerCore = current
    }

    private func updateCPU() {
        var load = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return }

        let user = UInt64(load.cpu_ticks.0)
        let sys = UInt64(load.cpu_ticks.1)
        let idle = UInt64(load.cpu_ticks.2)
        let nice = UInt64(load.cpu_ticks.3)

        if let prev = prevCPU {
            let du = user >= prev.user ? user - prev.user : 0
            let ds = sys >= prev.sys ? sys - prev.sys : 0
            let di = idle >= prev.idle ? idle - prev.idle : 0
            let dn = nice >= prev.nice ? nice - prev.nice : 0
            let total = du + ds + di + dn
            if total > 0 {
                let t = Double(total)
                let nu = min(100, max(0, Int((Double(du + dn) / t * 100.0).rounded())))
                let ns = min(100, max(0, Int((Double(ds) / t * 100.0).rounded())))
                let ni = min(100, max(0, Int((Double(di) / t * 100.0).rounded())))
                let nc = min(100, max(0, Int((Double(du + ds + dn) / t * 100.0).rounded())))
                if cpuUserPercent != nu { cpuUserPercent = nu }
                if cpuSysPercent != ns { cpuSysPercent = ns }
                if cpuIdlePercent != ni { cpuIdlePercent = ni }
                if cpuPercent != nc { cpuPercent = nc }
            }
        }
        prevCPU = (user, sys, idle, nice)
    }

    private func updateRAM() {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return }

        let pageSize = Double(vm_kernel_page_size)
        let gb = 1_073_741_824.0
        let active = Double(stats.active_count) * pageSize
        let wired = Double(stats.wire_count) * pageSize
        let compressed = Double(stats.compressor_page_count) * pageSize
        let used = active + wired + compressed
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        guard total > 0 else { return }

        let newRam = min(100, max(0, Int((used / total * 100.0).rounded())))
        if ramPercent != newRam { ramPercent = newRam }
        if detailedMode {
            activeMemoryGB = active / gb
            wiredMemoryGB = wired / gb
            compressedMemoryGB = compressed / gb
            usedMemoryGB = used / gb
            freeMemoryGB = max(0, (total - used) / gb)
        }
    }

    private func updateDisk() {
        let url = URL(fileURLWithPath: "/")
        guard let values = try? url.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]),
        let total = values.volumeTotalCapacity, total > 0 else { return }

        let available: Int64
        if let important = values.volumeAvailableCapacityForImportantUsage {
            available = important
        } else if let avail = values.volumeAvailableCapacity {
            available = Int64(avail)
        } else {
            return
        }
        let used = max(0, Int64(total) - available)
        let newDisk = min(100, max(0, Int((Double(used) / Double(total) * 100.0).rounded())))
        if diskPercent != newDisk { diskPercent = newDisk }
        diskTotalGB = Double(total) / 1_000_000_000.0
        diskUsedGB = Double(used) / 1_000_000_000.0
        diskAvailGB = Double(available) / 1_000_000_000.0
    }

    private func updatePower() {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef],
              let first = list.first,
              let desc = IOPSGetPowerSourceDescription(snapshot, first)?.takeUnretainedValue() as? [String: Any] else {
            return
        }

        if let cap = desc[kIOPSCurrentCapacityKey] as? Int {
            batteryPercent = min(100, max(0, cap))
        }
        if let src = desc[kIOPSPowerSourceStateKey] as? String {
            powerSource = (src == kIOPSACPowerValue) ? "AC Power" : "Battery"
        }
        let isCharging = (desc[kIOPSIsChargingKey] as? Bool) ?? false
        let isCharged = (desc[kIOPSIsChargedKey] as? Bool) ?? false
        if isCharged {
            batteryStatus = "Fully Charged"
        } else if isCharging {
            batteryStatus = "Charging"
        } else {
            batteryStatus = (powerSource == "AC Power") ? "Not Charging" : "On Battery"
        }
        if let mins = desc[kIOPSTimeToEmptyKey] as? Int, mins > 0, powerSource == "Battery" {
            batteryTimeRemaining = "\(mins / 60)h \(mins % 60)m"
        } else if let mins = desc[kIOPSTimeToFullChargeKey] as? Int, mins > 0, isCharging {
            batteryTimeRemaining = "\(mins / 60)h \(mins % 60)m to full"
        } else {
            batteryTimeRemaining = "—"
        }
    }

    private func updateNetwork() {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return }
        defer { freeifaddrs(ifaddrPtr) }

        var rxTotal: UInt64 = 0
        var txTotal: UInt64 = 0
        var foundIP: String?
        var foundIface: String?

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback,
               let addr = current.pointee.ifa_addr,
               let namePtr = current.pointee.ifa_name {
                let name = String(cString: namePtr)
                if name.hasPrefix("en") {
                    if addr.pointee.sa_family == UInt8(AF_LINK), let dataPtr = current.pointee.ifa_data {
                        let ifData = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                        rxTotal &+= UInt64(ifData.ifi_ibytes)
                        txTotal &+= UInt64(ifData.ifi_obytes)
                    } else if addr.pointee.sa_family == UInt8(AF_INET) && foundIP == nil {
                        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                            foundIP = String(cString: host)
                            foundIface = name
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }

        if let ip = foundIP, localIP != ip { localIP = ip }
        if let iface = foundIface, primaryInterface != iface { primaryInterface = iface }
        let td = Self.formatTotalBytes(rxTotal)
        let tu = Self.formatTotalBytes(txTotal)
        if totalDownText != td { totalDownText = td }
        if totalUpText != tu { totalUpText = tu }

        let now = CFAbsoluteTimeGetCurrent()
        if let prev = prevNet {
            let dt = now - prev.time
            if dt > 0.1 {
                let rxDelta = rxTotal >= prev.rx ? rxTotal - prev.rx : 0
                let txDelta = txTotal >= prev.tx ? txTotal - prev.tx : 0
                let nd = Self.formatRate(Double(rxDelta) / dt)
                let nu = Self.formatRate(Double(txDelta) / dt)
                if netDownText != nd { netDownText = nd }
                if netUpText != nu { netUpText = nu }
            }
        }
        prevNet = (rxTotal, txTotal, now)
    }

    private func updateTopProcesses() {
        Task.detached(priority: .utility) { [weak self] in
            let cpuList = Self.fetchTopProcesses(sortFlag: "-r", isMemory: false)
            let memList = Self.fetchTopProcesses(sortFlag: "-m", isMemory: true)
            await MainActor.run { [weak self] in
                self?.topCPUProcesses = cpuList
                self?.topMemProcesses = memList
            }
        }
    }

    private nonisolated static func fetchTopProcesses(sortFlag: String, isMemory: Bool) -> [ProcessStat] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-Ax", sortFlag, "-o", isMemory ? "pid=,rss=,comm=" : "pid=,pcpu=,comm="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard let out = String(data: data, encoding: .utf8) else { return [] }

        var results: [ProcessStat] = []
        for line in out.split(separator: "\n") {
            let parts = line.trimmingCharacters(in: .whitespaces).split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 3, let pid = Int(parts[0]) else { continue }
            let rawName = String(parts[2])
            let shortName = URL(fileURLWithPath: rawName).lastPathComponent
            let valStr: String
            if isMemory, let kb = Double(parts[1]) {
                let mb = kb / 1024.0
                valStr = mb >= 1024 ? String(format: "%.2f GB", mb / 1024.0) : String(format: "%.0f MB", mb)
            } else {
                valStr = "\(parts[1])%"
            }
            results.append(ProcessStat(id: pid, name: shortName, value: valStr))
            if results.count >= 5 { break }
        }
        return results
    }

    private static func sysctlString(_ name: String) -> String? {
        var size: size_t = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    private static func sysctlInt(_ name: String) -> Int {
        var val: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &val, &size, nil, 0) == 0 else { return 0 }
        return Int(val)
    }

    private static func formatRate(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 1024 { return "\(Int(bytesPerSec))B" }
        let kb = bytesPerSec / 1024.0
        if kb < 1000 { return "\(Int(kb.rounded()))K" }
        let mb = kb / 1024.0
        if mb < 100 { return String(format: "%.1fM", mb) }
        if mb < 1000 { return "\(Int(mb.rounded()))M" }
        return String(format: "%.1fG", mb / 1024.0)
    }

    private static func formatTotalBytes(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 1.0 { return String(format: "%.2f GB", gb) }
        return String(format: "%.1f MB", Double(bytes) / 1_048_576.0)
    }
}
