import Darwin
import Foundation

/// Whether an app is open: a process runs its executable, was not started as `<binary> mcp`, and
/// is not a server process that `ergon catalog mcp` started (ours or another client's). Read from
/// the process table, so it needs no cooperation from the app. A plain stdio server that a client
/// starts directly, not through the catalog, still counts as open.
public enum RunningApps {
    /// The resolved executables of processes that are not `mcp` servers.
    public static func openExecutables() -> Set<String> {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        guard capacity > 64 else { return [] }
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size)))
        var open = Set<String>()
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids.prefix(max(0, count)) where pid > 0 {
            guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { continue }
            let path = String(cString: buffer)
            if arguments(of: pid).dropFirst().first == "mcp" { continue }
            if parentIsCatalog(pid, buffer: &buffer) { continue }
            open.insert(resolved(path))
        }
        return open
    }

    private static func parentIsCatalog(_ pid: pid_t, buffer: inout [CChar]) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        let parent = pid_t(info.pbi_ppid)
        guard parent > 1, proc_pidpath(parent, &buffer, UInt32(buffer.count)) > 0 else { return false }
        guard URL(filePath: String(cString: buffer)).lastPathComponent == "ergon" else { return false }
        return arguments(of: parent).dropFirst().prefix(2) == ["catalog", "mcp"]
    }

    public static func resolved(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    /// argv of a process, or empty when it cannot be read (another user's process).
    static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var data = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &data, &size, nil, 0) == 0 else { return [] }
        let argc = data.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        // Skip the executable path and the padding after it.
        while index < size, data[index] != 0 { index += 1 }
        while index < size, data[index] == 0 { index += 1 }
        var arguments: [String] = []
        while arguments.count < Int(argc), index < size {
            let start = index
            while index < size, data[index] != 0 { index += 1 }
            arguments.append(String(decoding: data[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments
    }
}
