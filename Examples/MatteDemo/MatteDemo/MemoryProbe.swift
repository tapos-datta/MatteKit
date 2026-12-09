import Darwin
import Dispatch
import os

/// Reads the physical footprint, the value that iOS compares with the memory limit of the app.
enum MemoryProbe {
    static func footprint() -> UInt64? {
        virtualMemoryInfo()?.phys_footprint
    }

    /// Bytes that the app can still allocate before iOS ends it, or `nil` where the system sets no limit,
    /// such as in the Simulator.
    static func availableBytes() -> UInt64? {
        let available = UInt64(os_proc_available_memory())
        return available > 0 ? available : nil
    }

    /// The highest footprint since the process started.
    static func lifetimePeakFootprint() -> UInt64? {
        // The ledger field is signed in the kernel header.
        virtualMemoryInfo().map { UInt64(max($0.ledger_phys_footprint_peak, 0)) }
    }

    private static func virtualMemoryInfo() -> task_vm_info_data_t? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { reboundPointer in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), reboundPointer, &count)
            }
        }
        return result == KERN_SUCCESS ? info : nil
    }
}

/// Finds the peak footprint of one run.
///
/// The system keeps only the lifetime peak, which never falls, so the sampler reads the footprint every few
/// milliseconds while the run lasts. A peak that lasts less than one interval can be missed.
final class MemorySampler: @unchecked Sendable {
    static let interval = DispatchTimeInterval.milliseconds(2)

    /// `timer` and `peak` are read and written only on this queue.
    private let queue = DispatchQueue(label: "MemorySampler", qos: .userInitiated)
    private var timer: (any DispatchSourceTimer)?
    private var peak: UInt64 = 0

    func start() {
        queue.sync {
            timer?.cancel()
            peak = MemoryProbe.footprint() ?? 0
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: Self.interval)
            timer.setEventHandler { [weak self] in
                self?.sample()
            }
            timer.resume()
            self.timer = timer
        }
    }

    /// Stops sampling and returns the peak in bytes. Calling it again returns the same peak.
    @discardableResult
    func stop() -> UInt64 {
        queue.sync {
            if let timer {
                timer.cancel()
                self.timer = nil
                sample()
            }
            return peak
        }
    }

    private func sample() {
        peak = max(peak, MemoryProbe.footprint() ?? 0)
    }
}
