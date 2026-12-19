import Foundation
import Darwin

/// Lightweight process metrics for the live status strip above the composer.
enum ProcessMetrics {
    private static func taskVMInfo() -> task_vm_info_data_t? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        return result == KERN_SUCCESS ? info : nil
    }

    /// App memory footprint in bytes (`phys_footprint`), matching Xcode's gauge
    /// and the value jetsam enforces. Includes compressed and Metal/IOKit memory.
    static func memoryFootprintBytes() -> UInt64 {
        guard let info = taskVMInfo() else { return 0 }
        return info.phys_footprint
    }

    /// Resident memory in bytes, including resident file-backed pages such as
    /// memory-mapped model weights that `phys_footprint` can leave out.
    static func residentSizeBytes() -> UInt64 {
        guard let info = taskVMInfo() else { return 0 }
        return info.resident_size
    }

    /// Best-effort "RAM used" figure for the UI: the larger of the jetsam
    /// footprint and resident memory, so mapped model weights and GPU buffers
    /// are reflected without double-counting memory included in both.
    static func memoryUsageBytes() -> UInt64 {
        guard let info = taskVMInfo() else { return 0 }
        return max(info.phys_footprint, info.resident_size)
    }
}
