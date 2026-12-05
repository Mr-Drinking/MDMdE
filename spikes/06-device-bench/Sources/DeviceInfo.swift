// 设备信息、进程内存和结果输出：两页共用。
import Foundation
import UIKit

enum DeviceInfo {
    static let isSimulator: Bool = {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }()

    static let buildConfiguration: String = {
        #if DEBUG
        return "Debug"
        #else
        return "Release"
        #endif
    }()

    /// 机型标识，例如 iPad13,8；模拟器上是它模拟的机型
    static var model: String {
        let env = ProcessInfo.processInfo.environment
        if let simulated = env["SIMULATOR_MODEL_IDENTIFIER"] {
            return "模拟器 \(env["SIMULATOR_DEVICE_NAME"] ?? "")（\(simulated)）"
        }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    /// 系统给出的英文串，含构建号，例如 iPadOS Version 27.3 (Build 24C5049f)
    @MainActor static var system: String {
        "\(UIDevice.current.systemName) \(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    static var physicalMemory: String {
        String(format: "%.0f GB", Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824)
    }

    @MainActor static var summary: String {
        "\(model)，\(system)，内存 \(physicalMemory)，\(buildConfiguration) 构建"
    }
}

/// 本进程的内存。phys_footprint 就是 Xcode 内存仪表和系统按内存终止进程时看的那个数。
/// 网页内容在单独的 WebContent 进程里，不算在这里，也没有公开接口能读到它。
enum MemoryProbe {
    struct Snapshot {
        var footprint: UInt64
        /// 进程有史以来的峰值，系统账本里的数，不能清零
        var lifetimePeak: UInt64
        /// 离系统给本进程定的内存上限还有多少（os_proc_available_memory）。模拟器上没有上限，返回 0
        var available: UInt64
    }

    static func snapshot() -> Snapshot {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return Snapshot(footprint: 0, lifetimePeak: 0, available: 0) }
        return Snapshot(footprint: info.phys_footprint,
                        lifetimePeak: UInt64(max(0, info.ledger_phys_footprint_peak)),
                        available: UInt64(os_proc_available_memory()))
    }

    static var footprint: UInt64 { snapshot().footprint }
}

/// 在一段操作期间每隔几毫秒采一次 phys_footprint，记下最大值。系统的峰值账本不能清零，只好自己采。
final class PeakSampler: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: UInt64 = 0
    private var timer: DispatchSourceTimer?

    func start(intervalMilliseconds: Int = 2) {
        lock.lock()
        peak = MemoryProbe.footprint
        lock.unlock()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
        timer.schedule(deadline: .now(), repeating: .milliseconds(intervalMilliseconds))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let value = MemoryProbe.footprint
            self.lock.lock()
            if value > self.peak { self.peak = value }
            self.lock.unlock()
        }
        self.timer = timer
        timer.resume()
    }

    func stop() -> UInt64 {
        timer?.cancel()
        timer = nil
        let last = MemoryProbe.footprint
        lock.lock()
        defer { lock.unlock() }
        return max(peak, last)
    }
}

enum Format {
    static func ms(_ value: Double?) -> String {
        guard let value else { return "—" }
        if value >= 100 { return String(format: "%.0f ms", value) }
        return String(format: "%.1f ms", value)
    }

    static func mb(_ bytes: UInt64) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }

    static func bytes(_ count: Int64) -> String {
        count >= 1_048_576 ? mb(UInt64(count)) : String(format: "%.0f KB", Double(count) / 1024)
    }

    static func signedMB(_ delta: Int64) -> String {
        String(format: "%+.1f MB", Double(delta) / 1_048_576)
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }

    static func list(_ values: [Double]) -> String {
        values.map { ms($0) }.joined(separator: "、")
    }
}

/// 结果写进 App 的「文稿」目录（模拟器上用 simctl get_app_container 取），界面上另有「复制结果」。
enum ResultStore {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static func write(_ text: String, name: String) {
        let url = documents.appendingPathComponent(name)
        try? Data(text.utf8).write(to: url, options: .atomic)
    }
}

func now() -> Double { CACurrentMediaTime() * 1000 }
