import AppKit
import SwiftUI

enum SystemMonitorTab: String, CaseIterable, Identifiable {
    case overview = "System Info"
    case cpu = "CPU"
    case memory = "Memory"
    case disk = "Macintosh HD"
    case power = "Power"
    case network = "Network"

    var id: String { rawValue }

    var sectionTitle: String {
        switch self {
        case .overview: return "Overview"
        case .cpu: return "CPU"
        case .memory: return "Memory"
        case .disk: return "Disk"
        case .power: return "Power"
        case .network: return "Network"
        }
    }

    var icon: String {
        switch self {
        case .overview: return "desktopcomputer"
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        case .power: return "powerplug"
        case .network: return "network"
        }
    }
}

/// NumberFlow-style rolling digit transition using SwiftUI's native numericText + snappy spring.
struct NumberFlowText: View {
    let text: String
    var numericValue: Double? = nil

    var body: some View {
        Group {
            if let v = numericValue {
                Text(text)
                    .contentTransition(.numericText(value: v))
            } else {
                Text(text)
                    .contentTransition(.numericText())
            }
        }
        .monospacedDigit()
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: text)
    }
}

/// Shared traffic-light color helper for usage percentages (green < 60%, yellow 60-84%, red >= 85%).
enum UsageColor {
    static func forUsage(_ pct: Int) -> Color {
        if pct >= 85 {
            return Color(red: 0.98, green: 0.36, blue: 0.36)
        } else if pct >= 60 {
            return Color(red: 0.98, green: 0.78, blue: 0.25)
        } else {
            return Color(red: 0.32, green: 0.84, blue: 0.50)
        }
    }

    static func forBattery(_ pct: Int) -> Color {
        if pct < 20 {
            return Color(red: 0.98, green: 0.36, blue: 0.36)
        } else if pct < 50 {
            return Color(red: 0.98, green: 0.78, blue: 0.25)
        } else {
            return Color(red: 0.32, green: 0.84, blue: 0.50)
        }
    }
}

/// 1:1 Raycast System Monitor split view shown inside the launcher when clicking the condensed stats capsule or pressing ⌥M.
struct SystemMonitorView: View {
    @ObservedObject var monitor: SystemMonitor
    @Binding var selectedTab: SystemMonitorTab
    @Binding var filterText: String
    var onBack: () -> Void
    @FocusState private var isFilterFocused: Bool

    private var filteredTabs: [SystemMonitorTab] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return SystemMonitorTab.allCases }
        return SystemMonitorTab.allCases.filter {
            $0.rawValue.lowercased().contains(q) || $0.sectionTitle.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top search bar matching Raycast ("< Switch view...")
            HStack(spacing: 11) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary.opacity(0.85))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)

                TextField("Switch view...", text: $filterText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17.5, weight: .regular))
                    .focused($isFilterFocused)
                    .onSubmit {
                        openActivityMonitor()
                    }
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 12)

            HStack(spacing: 0) {
                // Left sidebar
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(filteredTabs) { tab in
                            Text(tab.sectionTitle)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary.opacity(0.65))
                                .padding(.horizontal, 10)
                                .padding(.top, tab == filteredTabs.first ? 4 : 8)
                                .padding(.bottom, 2)

                            MonitorSidebarRow(
                                tab: tab,
                                title: tab == .disk ? monitor.volumeName : tab.rawValue,
                                badgeText: badgeText(for: tab),
                                badgeColor: badgeColor(for: tab),
                                isSelected: selectedTab == tab
                            ) {
                                selectedTab = tab
                                monitor.activeTab = tab
                                monitor.sample()
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 14)
                }
                .scrollIndicators(.hidden)
                .frame(width: 268)

                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 0.75)
                    .padding(.vertical, 8)

                // Right striped detail table
                ScrollView {
                    if selectedTab == .cpu {
                        cpuDetailPane
                            .padding(.horizontal, 14)
                            .padding(.top, 4)
                            .padding(.bottom, 14)
                    } else {
                        VStack(spacing: 2) {
                            ForEach(Array(detailRows(for: selectedTab).enumerated()), id: \.offset) { idx, row in
                                HStack(spacing: 10) {
                                    Text(row.label)
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(.secondary.opacity(0.8))
                                        .lineLimit(1)
                                    Spacer(minLength: 12)
                                    HStack(spacing: 6) {
                                        if let icon = row.icon {
                                            Image(systemName: icon)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(.secondary.opacity(0.85))
                                        }
                                        NumberFlowText(text: row.value)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(row.valueColor ?? .primary.opacity(0.95))
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8.5)
                                .background(
                                    idx % 2 == 0 ? Color.white.opacity(0.045) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 4)
                        .padding(.bottom, 14)
                    }
                }
                .scrollIndicators(.hidden)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            isFilterFocused = true
            monitor.start(detailed: true)
        }
        .onChange(of: filterText) { _, _ in
            if let first = filteredTabs.first, !filteredTabs.contains(selectedTab) {
                selectedTab = first
            }
        }
    }

    private var cpuDetailPane: some View {
        VStack(alignment: .leading, spacing: 3) {
            stripedRow(index: 0, label: "Chip · Cores") {
                Text("\(monitor.chipName) · \(monitor.coreSummary)")
                    .font(.system(size: 12.5, weight: .medium))
            }
            stripedRow(index: 1, label: "Memory") {
                Text(String(format: "Shared (%.0f GB unified)", monitor.totalMemoryGB))
                    .font(.system(size: 12.5, weight: .medium))
            }
            stripedRow(index: 2, label: "Usage") {
                let col = UsageColor.forUsage(monitor.cpuPercent)
                HStack(spacing: 6) {
                    HStack(spacing: 2) {
                        let filled = Int((Double(monitor.cpuPercent) / 10.0).rounded())
                        ForEach(0..<10, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(i < filled ? col : col.opacity(0.24))
                                .frame(width: 6, height: 10)
                        }
                    }
                    NumberFlowText(text: "\(monitor.cpuPercent) %", numericValue: Double(monitor.cpuPercent))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(col)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(col.opacity(0.15), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            if !monitor.topCPUProcesses.isEmpty {
                Text("Top Processes")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.75))
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .padding(.bottom, 2)

                ForEach(Array(monitor.topCPUProcesses.prefix(3).enumerated()), id: \.element.id) { idx, proc in
                    stripedRow(index: idx, label: "#\(idx + 1) · \(proc.name) (PID \(proc.id))") {
                        NumberFlowText(text: proc.value)
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                }
            }

            // Per-Core Grid (matches Raycast C1..C12 pills!)
            if !monitor.perCoreUsage.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Text("Per-Core")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary.opacity(0.8))
                        .padding(.top, 4)

                    Spacer(minLength: 8)

                    let cols = Array(repeating: GridItem(.flexible(), spacing: 5), count: 5)
                    LazyVGrid(columns: cols, alignment: .trailing, spacing: 5) {
                        ForEach(Array(monitor.perCoreUsage.enumerated()), id: \.offset) { idx, pct in
                            let col = UsageColor.forUsage(pct)
                            NumberFlowText(text: "C\(idx + 1): \(pct)%", numericValue: Double(pct))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(col)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 3.5)
                                .background(col.opacity(0.15), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                    .frame(maxWidth: 330)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            stripedRow(index: 0, label: "Average Load (1 · 5 · 15 min)") {
                HStack(spacing: 5) {
                    let coreLimit = max(1.0, Double(ProcessInfo.processInfo.processorCount))
                    ForEach(Array(monitor.loadAverages.enumerated()), id: \.offset) { _, val in
                        let ratioPct = Int((val / coreLimit * 100.0).rounded())
                        let col = UsageColor.forUsage(ratioPct)
                        NumberFlowText(text: String(format: "%.2f", val))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(col)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(col.opacity(0.15), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            }

            stripedRow(index: 1, label: "Uptime") {
                Text(monitor.uptimeText)
                    .font(.system(size: 12.5, weight: .medium))
            }
        }
    }

    private func stripedRow<Trailing: View>(index: Int, label: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary.opacity(0.8))
                .lineLimit(1)
            Spacer(minLength: 10)
            trailing()
                .foregroundStyle(.primary.opacity(0.95))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            index % 2 == 0 ? Color.white.opacity(0.045) : Color.clear,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
    }

    private func badgeText(for tab: SystemMonitorTab) -> String? {
        switch tab {
        case .overview: return nil
        case .cpu: return "\(monitor.cpuPercent) %"
        case .memory: return "\(monitor.ramPercent) %"
        case .disk: return "\(monitor.diskPercent) %"
        case .power: return "\(monitor.batteryPercent) %"
        case .network: return "↓\(monitor.netDownText) ↑\(monitor.netUpText)"
        }
    }

    private func badgeColor(for tab: SystemMonitorTab) -> Color? {
        switch tab {
        case .overview: return nil
        case .cpu: return UsageColor.forUsage(monitor.cpuPercent)
        case .memory: return UsageColor.forUsage(monitor.ramPercent)
        case .disk: return UsageColor.forUsage(monitor.diskPercent)
        case .power: return UsageColor.forBattery(monitor.batteryPercent)
        case .network: return Color.white.opacity(0.65)
        }
    }

    private struct DetailRow {
        let label: String
        let value: String
        let icon: String?
        let valueColor: Color?

        init(_ label: String, _ value: String, icon: String? = nil, color: Color? = nil) {
            self.label = label
            self.value = value
            self.icon = icon
            self.valueColor = color
        }
    }

    private func detailRows(for tab: SystemMonitorTab) -> [DetailRow] {
        switch tab {
        case .overview:
            return [
                DetailRow("Uptime", monitor.uptimeText, icon: "clock"),
                DetailRow("Processes", "\(monitor.processCount)", icon: "list.bullet.rectangle"),
                DetailRow("macOS", monitor.macOSVersion, icon: "macwindow"),
                DetailRow("Hostname", monitor.hostname, icon: "globe"),
                DetailRow("Model", monitor.modelIdentifier, icon: "laptopcomputer"),
                DetailRow("Chip · CPU Cores", "\(monitor.chipName) · \(monitor.coreSummary)", icon: "cpu"),
                DetailRow("Memory", String(format: "%.0f GB (Unified)", monitor.totalMemoryGB), icon: "memorychip"),
                DetailRow("Thermal State", monitor.thermalStateText, icon: "thermometer.medium")
            ]
        case .cpu:
            var rows = [
                DetailRow("Total Usage", "\(monitor.cpuPercent)%", icon: "cpu", color: UsageColor.forUsage(monitor.cpuPercent)),
                DetailRow("User", "\(monitor.cpuUserPercent)%"),
                DetailRow("System", "\(monitor.cpuSysPercent)%"),
                DetailRow("Idle", "\(monitor.cpuIdlePercent)%"),
                DetailRow("Load Average (1m · 5m · 15m)", monitor.loadAverageText),
                DetailRow("CPU Cores", monitor.coreSummary)
            ]
            for p in monitor.topCPUProcesses {
                rows.append(DetailRow(p.name, p.value, icon: "app"))
            }
            return rows
        case .memory:
            var rows = [
                DetailRow("Used / Total", String(format: "%.1f GB / %.0f GB (%d%%)", monitor.usedMemoryGB, monitor.totalMemoryGB, monitor.ramPercent), icon: "memorychip", color: UsageColor.forUsage(monitor.ramPercent)),
                DetailRow("Active", String(format: "%.2f GB", monitor.activeMemoryGB)),
                DetailRow("Wired", String(format: "%.2f GB", monitor.wiredMemoryGB)),
                DetailRow("Compressed", String(format: "%.2f GB", monitor.compressedMemoryGB)),
                DetailRow("Free", String(format: "%.2f GB", monitor.freeMemoryGB))
            ]
            for p in monitor.topMemProcesses {
                rows.append(DetailRow(p.name, p.value, icon: "app"))
            }
            return rows
        case .disk:
            return [
                DetailRow("Volume", monitor.volumeName, icon: "internaldrive"),
                DetailRow("Capacity Used", "\(monitor.diskPercent)%", color: UsageColor.forUsage(monitor.diskPercent)),
                DetailRow("Used", String(format: "%.1f GB", monitor.diskUsedGB)),
                DetailRow("Available", String(format: "%.1f GB", monitor.diskAvailGB)),
                DetailRow("Total", String(format: "%.1f GB", monitor.diskTotalGB)),
                DetailRow("File System", "APFS")
            ]
        case .power:
            return [
                DetailRow("Battery Level", "\(monitor.batteryPercent)%", icon: "battery.100", color: UsageColor.forBattery(monitor.batteryPercent)),
                DetailRow("Power Source", monitor.powerSource, icon: "powerplug"),
                DetailRow("Status", monitor.batteryStatus),
                DetailRow("Time Remaining", monitor.batteryTimeRemaining, icon: "clock"),
                DetailRow("Thermal State", monitor.thermalStateText, icon: "thermometer.medium")
            ]
        case .network:
            return [
                DetailRow("Download Speed", "\(monitor.netDownText)/s", icon: "arrow.down"),
                DetailRow("Upload Speed", "\(monitor.netUpText)/s", icon: "arrow.up"),
                DetailRow("Total Downloaded", monitor.totalDownText),
                DetailRow("Total Uploaded", monitor.totalUpText),
                DetailRow("Local IP", monitor.localIP, icon: "network"),
                DetailRow("Interface", monitor.primaryInterface)
            ]
        }
    }

    private func openActivityMonitor() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
        onBack()
    }
}

private struct MonitorSidebarRow: View {
    let tab: SystemMonitorTab
    let title: String
    let badgeText: String?
    let badgeColor: Color?
    let isSelected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: tab.icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .frame(width: 20)

                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.95))
                    .lineLimit(1)

                Spacer(minLength: 6)

                if let text = badgeText {
                    let col = badgeColor ?? .secondary
                    NumberFlowText(text: text)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(col)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(col.opacity(0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .animation(.easeInOut(duration: 0.25), value: col)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(
                isSelected
                    ? Color.white.opacity(0.105)
                    : (hovered ? Color.white.opacity(0.05) : Color.clear),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
