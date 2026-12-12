import SwiftUI
import AppKit
import Darwin
import ChatterCore

/// Real-time Performance Telemetry HUD displaying live refresh rate, msg/sec throughput,
/// total buffered messages, emote cache hit rate, and resident memory footprint.
public struct PerformanceHUDView: View {
    @ObservedObject public var metrics: EngineMetrics
    public let emoteManager: EmoteManager
    public let palette: ThemePalette
    public var isPaused: Bool = false

    @State private var memoryMB: Double = 0
    @State private var cacheHitPct: Int = 100
    @State private var cachedEmotes: Int = 0
    @State private var displayHz: Int = 60

    public var body: some View {
        HStack(spacing: 14) {
            metric(label: "THROUGHPUT", value: String(format: "%.0f/s", metrics.messagesPerSecond), accent: metrics.messagesPerSecond > 50)
            divider
            metric(label: "BUFFERED", value: "\(metrics.totalBufferedMessages)", accent: false)
            divider
            metric(label: "EMOTE CACHE", value: "\(cacheHitPct)% (\(cachedEmotes))", accent: false)
            divider
            metric(label: "MEMORY", value: String(format: "%.1f MB", memoryMB), accent: false)
            divider
            metric(label: "DISPLAY", value: "\(displayHz)Hz", accent: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color(rgb: palette.border), lineWidth: 0.75))
        .shadow(color: Color.black.opacity(0.32), radius: 10, y: 4)
        .task(id: isPaused) {
            guard !isPaused else { return }
            while !Task.isCancelled {
                refreshStats()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Color(rgb: palette.border))
            .frame(width: 0.5, height: 18)
    }

    private func metric(label: String, value: String, accent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundStyle(Color(rgb: palette.timestampText))
            Text(value)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(accent ? Color(rgb: palette.accent) : Color(rgb: palette.primaryText))
        }
    }

    private func refreshStats() {
        memoryMB = currentResidentMemoryMB()
        let stats = emoteManager.cacheStats()
        cacheHitPct = Int(round(stats.hitRate * 100))
        cachedEmotes = stats.cachedCount
        displayHz = NSApp.mainWindow?.screen?.maximumFramesPerSecond
            ?? NSScreen.main?.maximumFramesPerSecond
            ?? 60
    }

    private func currentResidentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / (1024.0 * 1024.0)
    }
}
