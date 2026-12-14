import Darwin

/// The names of the processes running now, for the checks that keep a module off while
/// something that would fight it runs: another window manager, or mac-utils next to the
/// utilities. One pass over the process list: a fraction of a millisecond.
public enum RunningProcesses {
    /// Each process's name (`proc_name`: the executable's, up to 32 bytes), this one left out.
    public static func names() -> Set<String> {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let n = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard n > 0 else { return [] }
        var found: Set<String> = []
        var buf = [CChar](repeating: 0, count: 256)
        let me = getpid()
        for pid in pids.prefix(Int(n)) where pid > 0 && pid != me {
            guard proc_name(pid, &buf, UInt32(buf.count)) > 0 else { continue }
            found.insert(String(cString: buf))
        }
        return found
    }

    /// The running processes whose names are in `wanted`, compared without case, as they're
    /// actually spelt, sorted.
    public static func named(_ wanted: Set<String>) -> [String] {
        let lower = Set(wanted.map { $0.lowercased() })
        return names().filter { lower.contains($0.lowercased()) }.sorted()
    }
}
