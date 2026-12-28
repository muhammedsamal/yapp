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

/// Adaptive Liquid Glass tokens that stay crisp and unmistakable in BOTH Light Mode and Dark Mode,
/// even over bright white or pitch-black windows behind the panel.
enum GlassPalette {
    private static func dynamic(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? dark : light
        })
    }

    static let selectionFill = dynamic(
        dark: NSColor.white.withAlphaComponent(0.22),
        light: NSColor.black.withAlphaComponent(0.14)
    )
    static let clearScrim = dynamic(
        dark: NSColor.black.withAlphaComponent(0.56),
        light: NSColor.white.withAlphaComponent(0.62)
    )
    static let hoverFill = dynamic(
        dark: NSColor.white.withAlphaComponent(0.065),
        light: NSColor.black.withAlphaComponent(0.05)
    )
    static let divider = dynamic(
        dark: NSColor.white.withAlphaComponent(0.10),
        light: NSColor.black.withAlphaComponent(0.10)
    )
    static let zebraFill = dynamic(
        dark: NSColor.white.withAlphaComponent(0.05),
        light: NSColor.black.withAlphaComponent(0.045)
    )
    static let cardFill = dynamic(
        dark: NSColor.white.withAlphaComponent(0.07),
        light: NSColor.black.withAlphaComponent(0.055)
    )
    static let cardBorder = dynamic(
        dark: NSColor.white.withAlphaComponent(0.14),
        light: NSColor.black.withAlphaComponent(0.12)
    )
    static let runningDot = dynamic(
        dark: NSColor.white.withAlphaComponent(0.55),
        light: NSColor.black.withAlphaComponent(0.45)
    )
}

/// Shared traffic-light color helper for usage percentages (green < 60%, yellow 60-84%, red >= 85%),
/// tuned for high contrast in BOTH Dark Mode and Light Mode.
enum UsageColor {
    private static func dynamic(dark: (CGFloat, CGFloat, CGFloat), light: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1.0)
        })
    }

    static let green = dynamic(dark: (0.30, 0.86, 0.50), light: (0.05, 0.52, 0.24))
    static let amber = dynamic(dark: (0.99, 0.78, 0.24), light: (0.74, 0.42, 0.00))
    static let red = dynamic(dark: (0.99, 0.36, 0.36), light: (0.78, 0.12, 0.14))

    static func forUsage(_ pct: Int) -> Color {
        if pct >= 85 { return red }
        if pct >= 60 { return amber }
        return green
    }

    static func forBattery(_ pct: Int) -> Color {
        if pct < 20 { return red }
        if pct < 50 { return amber }
        return green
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
                    .fill(GlassPalette.divider)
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
                                    idx % 2 == 0 ? GlassPalette.zebraFill : Color.clear,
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
            index % 2 == 0 ? GlassPalette.zebraFill : Color.clear,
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
        case .network: return Color.primary.opacity(0.80)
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
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .frame(width: 20)

                Text(title)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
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
                        .background(col.opacity(0.15), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .animation(.easeInOut(duration: 0.25), value: col)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(
                Group {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(GlassPalette.selectionFill)
                    } else if hovered {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(GlassPalette.hoverFill)
                    } else {
                        Color.clear
                    }
                }
            )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
