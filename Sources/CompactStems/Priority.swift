import Darwin

/// Moves the whole process in and out of macOS background priority.
public enum ProcessPriority {
    public static func background() {
        _ = setpriority(PRIO_DARWIN_PROCESS, 0, PRIO_DARWIN_BG)
        _ = setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_PROCESS, IOPOL_THROTTLE)
    }

    public static func normal() {
        _ = setpriority(PRIO_DARWIN_PROCESS, 0, 0)
        _ = setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_PROCESS, IOPOL_DEFAULT)
    }
}
