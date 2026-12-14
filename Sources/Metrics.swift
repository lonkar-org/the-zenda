import Foundation
import IOKit

/// System-wide load, each value 0...1.
struct Load {
    var cpu = 0.0
    var memory = 0.0
    /// nil when no graphics driver reports its load.
    var gpu: Double?

    /// The average of the two, or CPU alone without a GPU figure.
    var compute: Double { gpu.map { (cpu + $0) / 2 } ?? cpu }
}

/// Reads CPU and memory load from the Mach host, and GPU load from its driver. No subprocess, no privileges.
final class LoadSampler {
    // mach_host_self() hands out a new send right per call, so keep one.
    private let host = mach_host_self()
    private let pageSize: Double
    private let physicalMemory: Double
    private var lastTicks: [UInt32]?
    private var last = Load()

    init() {
        var page: vm_size_t = 0
        host_page_size(host, &page)
        pageSize = Double(page)
        var bytes: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        sysctlbyname("hw.memsize", &bytes, &size, nil, 0)
        physicalMemory = Double(bytes)
        _ = sample() // the first reading is only a baseline for CPU
    }

    /// CPU is the busy share since the previous call. A failed read keeps the last value.
    func sample() -> Load {
        if let cpu = cpuLoad() { last.cpu = cpu }
        if let memory = memoryLoad() { last.memory = memory }
        // The driver reports an instant, not an average, so it is smoothed here.
        if let gpu = gpuLoad() { last.gpu = last.gpu.map { $0 + (gpu - $0) * 0.4 } ?? gpu }
        return last
    }

    private func cpuLoad() -> Double? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks
        let ticks = [t.0, t.1, t.2, t.3] // user, system, idle, nice
        defer { lastTicks = ticks }
        guard let before = lastTicks else { return nil }
        // The counters are 32-bit and wrap, hence the wrapping subtraction.
        let delta = zip(ticks, before).map { Double($0 &- $1) }
        let total = delta.reduce(0, +)
        guard total > 0 else { return nil }
        return 1 - delta[Int(CPU_STATE_IDLE)] / total
    }

    /// The busiest GPU: a Mac with two leaves one idle, and an average would halve the load.
    private func gpuLoad() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var busiest: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let statistics = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                let percent = (statistics["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            busiest = max(busiest ?? 0, min(max(percent / 100, 0), 1))
        }
        return busiest
    }

    /// Activity Monitor's "Memory Used": app memory + wired + compressed.
    private func memoryLoad() -> Double? {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS, physicalMemory > 0 else { return nil }
        let pages = Double(info.internal_page_count) - Double(info.purgeable_count)
            + Double(info.wire_count) + Double(info.compressor_page_count)
        return min(max(pages * pageSize / physicalMemory, 0), 1)
    }
}
