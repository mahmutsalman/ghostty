import AppKit
import Darwin

/// What the kernel says about one process, reduced to what "is this still that `claude`?" needs.
struct ClaudeProcess: Equatable {
    /// `argv[0]`, last path component. For Claude Code this is `claude`.
    ///
    /// 🔴 Not `p_comm`: measured 2026-11-26, `ps -o ucomm=` prints `2.1.332` for a running `claude`,
    /// because the binary on disk is named after its version and `claude` is only a symlink to it.
    let name: String
    /// The executable's real path, e.g. `…/claude/versions/2.1.332`.
    let executable: String
    let started: Date
    let parent: pid_t
}

/// Custom fork: answers "is the pid in `tab-sessions.json` still the `claude` that wrote it?".
///
/// ## Why `kill(pid, 0)` was not enough
///
/// It only says that *some* process has that number. Measured 2026-11-26: an entry from before a
/// reboot pointed at pid 4385, which macOS had since given to `MessagesActionExtension`. The
/// conversation showed LIVE, and a LIVE row refuses to open — so it could not be resumed at all.
enum ClaudeProcessProbe {
    typealias Lookup = (pid_t) -> ClaudeProcess?

    /// The hook runs a moment after its `claude` started, never before. Anything that started
    /// later than the record (plus clock slack) is a different process wearing a recycled pid.
    static let startSlack: TimeInterval = 5

    /// 🔴 Pure. `process` is what the pid is NOW, `recordedAt` is when the hook wrote the entry.
    static func isSameClaude(_ process: ClaudeProcess?, recordedAt: Date?) -> Bool {
        guard let process else { return false }                   // nothing has that pid
        guard looksLikeClaude(process) else { return false }       // something else has it
        guard let recordedAt else { return true }                  // old entry without a time
        return process.started <= recordedAt.addingTimeInterval(startSlack)
    }

    static func looksLikeClaude(_ process: ClaudeProcess) -> Bool {
        // `node`: Claude Code installed through npm runs as node. The hook accepts both too.
        if process.name == "claude" || process.name == "node" { return true }
        return process.executable.contains("/claude/")
    }

    // MARK: - Reading the process table

    static func lookup(_ pid: pid_t) -> ClaudeProcess? {
        guard pid > 0 else { return nil }

        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0,
              size > 0,
              info.kp_proc.p_pid == pid
        else { return nil }

        let start = info.kp_proc.p_un.__p_starttime
        let started = Date(
            timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)

        let (executable, argv0) = arguments(of: pid)
        return ClaudeProcess(
            name: ((argv0 ?? executable ?? "") as NSString).lastPathComponent,
            executable: executable ?? "",
            started: started,
            parent: info.kp_eproc.e_ppid)
    }

    /// `KERN_PROCARGS2` is laid out as: argc (Int32), the executable path, NUL padding, argv[0], …
    private static func arguments(of pid: pid_t) -> (executable: String?, argv0: String?) {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 4 else { return (nil, nil) }

        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0, size > 4 else { return (nil, nil) }
        let bytes = buffer[4..<size]

        func string(from index: inout Int) -> String? {
            guard index < bytes.endIndex else { return nil }
            let end = bytes[index...].firstIndex(of: 0) ?? bytes.endIndex
            let value = String(bytes: bytes[index..<end], encoding: .utf8)
            index = end
            return value
        }

        var index = bytes.startIndex
        let executable = string(from: &index)
        while index < bytes.endIndex, bytes[index] == 0 { index += 1 }
        let argv0 = string(from: &index)
        return (executable, argv0)
    }

    // MARK: - Which app is it running in

    /// Walk up from a `claude` to the app whose window it lives in: claude ← zsh ← login ← Terminal.
    /// `isApp` is a parameter so the walk can be tested without real apps.
    static func owningApp(
        of pid: pid_t,
        lookup: Lookup = ClaudeProcessProbe.lookup,
        isApp: (pid_t) -> Bool = { NSRunningApplication(processIdentifier: $0)?.activationPolicy == .regular }
    ) -> pid_t? {
        var current = pid
        for _ in 0..<12 {
            guard let process = lookup(current) else { return nil }
            let parent = process.parent
            guard parent > 1 else { return nil }
            if isApp(parent) { return parent }
            current = parent
        }
        return nil
    }
}
