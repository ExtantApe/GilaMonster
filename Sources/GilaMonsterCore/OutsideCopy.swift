import Darwin
import Foundation

/// Finds a copy of a server that GilaMonster didn't start (K898). Paper's own restart-on-crash can relaunch a server
/// from its start script after a freeze, as its own process with no GilaMonster parent. Before this, GilaMonster only
/// knew a server it had started or one named in its pid file, so it showed that copy as Stopped and would have started
/// a second one on the same folder and ports.
///
/// Read-only: it lists processes and reads their program, folder and arguments from the kernel, and tries to bind the
/// server's ports for a moment. It never signals or stops anything. When it can't tell, the answer is unsure, and
/// GilaMonster refuses to start.
public enum OutsideCopy {
    /// What one process looks like from outside. Any part can be unreadable (nil).
    public struct Facts: Equatable, Sendable {
        public var executable: String?
        public var workingDirectory: String?
        public var arguments: [String]?
        /// Whether it belongs to the same Mac user as GilaMonster. Another user's processes can't be looked into.
        public var sameUser: Bool?
        public init(executable: String?, workingDirectory: String?, arguments: [String]? = nil, sameUser: Bool? = true) {
            self.executable = executable; self.workingDirectory = workingDirectory; self.arguments = arguments; self.sameUser = sameUser
        }
    }

    /// How processes and ports are read. The app uses `system`; checks pass made-up answers.
    public struct Probe: Sendable {
        /// Every process number, or nil when the list can't be read.
        public var listPIDs: @Sendable () -> [Int32]?
        /// One process, or nil when it has gone since the list was read.
        public var facts: @Sendable (Int32) -> Facts?
        /// Whether something holds the port: true, false, or nil when that can't be told.
        public var portHeld: @Sendable (Int) -> Bool?
        public init(listPIDs: @escaping @Sendable () -> [Int32]?, facts: @escaping @Sendable (Int32) -> Facts?, portHeld: @escaping @Sendable (Int) -> Bool?) {
            self.listPIDs = listPIDs; self.facts = facts; self.portHeld = portHeld
        }

        public static let system = Probe(listPIDs: SystemProcesses.allPIDs, facts: SystemProcesses.facts, portHeld: SystemProcesses.portHeld)
    }

    /// For checks only: replaces the system probe, so a check suite can describe processes and ports without starting
    /// any. The app never sets it.
    nonisolated(unsafe) public static var probeStandIn: Probe?
    public static var probe: Probe { probeStandIn ?? .system }

    public enum Finding: Equatable, Sendable {
        /// No copy of this server is running outside GilaMonster, as far as can be seen.
        case none
        /// A Java process is running in this server's folder. `how` says what matched, in plain words.
        case running(pid: Int32, how: String)
        /// Nothing visible runs in the folder, but one of this server's ports is held.
        case portHeld(Int)
        /// It couldn't be told. Start is refused.
        case unsure(String)
    }

    /// Looks for a server running in `root` that isn't `own` (the process GilaMonster started, if any).
    /// `ports` are the game port and, when the remote console is on, its port.
    public static func find(root: URL, jarName: String, ports: [Int], own: Int32?, probe: Probe = OutsideCopy.probe) -> Finding {
        let folder = canonical(root.path)
        guard let pids = probe.listPIDs() else {
            return .unsure("GilaMonster couldn't read the list of programs running on this Mac")
        }
        var found: [(pid: Int32, how: String)] = []
        var hidden = 0
        for pid in pids where pid > 0 && pid != own && pid != getpid() {
            guard let facts = probe.facts(pid) else { continue }   // gone since the list was read
            guard let program = facts.executable, isJava(program) else { continue }
            guard let directory = facts.workingDirectory else {
                // Another user's Java can't be looked into, and isn't GilaMonster's to manage. One of ours can't
                // hide its folder, so when it does, it could be this server.
                if facts.sameUser != false { hidden += 1 }
                continue
            }
            guard canonical(directory) == folder else { continue }
            found.append((pid, describe(facts.arguments, jarName: jarName)))
        }
        if let first = found.min(by: { $0.pid < $1.pid }) {
            let more = found.count > 1 ? " \(found.count) Java programs are running in it." : ""
            return .running(pid: first.pid, how: first.how + more)
        }
        if hidden > 0 {
            return .unsure("GilaMonster couldn't see which folder \(hidden == 1 ? "a Java program" : "\(hidden) Java programs") of yours \(hidden == 1 ? "is" : "are") running in")
        }
        for port in ports {
            switch probe.portHeld(port) {
            case .some(true): return .portHeld(port)
            case .some(false): continue
            case .none: return .unsure("GilaMonster couldn't check whether port \(port) is free")
            }
        }
        return .none
    }

    /// Java itself, by the program's file name. A Java started as `java` from any JDK, or through a wrapper that
    /// keeps the name, counts.
    static func isJava(_ program: String) -> Bool {
        URL(fileURLWithPath: program).lastPathComponent.lowercased() == "java"
    }

    static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// What matched, for the banner and the session's status. Names the jar only, never anything players typed.
    static func describe(_ arguments: [String]?, jarName: String) -> String {
        let base = "A Java program is running in this server's folder."
        guard let arguments, let at = arguments.firstIndex(of: "-jar"), at + 1 < arguments.count else { return base }
        let jar = URL(fileURLWithPath: arguments[at + 1]).lastPathComponent
        if !jarName.isEmpty, jar == jarName { return "\(base) It runs \(jar), this server's jar." }
        return "\(base) It runs \(jar)."
    }

    public static let bannerTitle = "This server is already running outside GilaMonster"

    /// The banner's words: what was seen, then what that means here.
    public static func bannerDetail(_ finding: Finding, pid: Int32) -> String {
        let seen: String = if case let .running(_, how) = finding { how } else { "A Java program is running in this server's folder." }
        return "\(seen) Process \(pid). Its console isn't available here, and GilaMonster won't start a second copy while it runs. Stop it here, with a yes first, to take over."
    }

    /// The question before GilaMonster signals a process it didn't start. The owner's yes is the only way through.
    public static func stopQuestion(server: String) -> (title: String, message: String, button: String) {
        ("Stop the copy of \(server) running outside GilaMonster?",
         "GilaMonster didn't start it. It's sent the shutdown signal Paper saves its worlds on, and GilaMonster waits up to a minute for it to finish. If it was started by a script that restarts it, it may come back, and the banner will say so.",
         "Stop It")
    }

    /// The words for a refused start, and for the banner, in one place.
    public static func refusal(_ finding: Finding, server: String) -> (title: String, detail: String)? {
        switch finding {
        case .none: return nil
        case let .running(pid, how):
            return ("\(server) is already running outside GilaMonster",
                    "\(how) Process \(pid). It may have been started by a script, a terminal, or the server's own restart after a crash. GilaMonster won't start a second copy on the same folder and ports. Stop that copy first.")
        case let .portHeld(port):
            return ("Port \(port) is already in use",
                    "Something on this Mac holds port \(port), and GilaMonster can't see what. It could be a copy of \(server) it can't look into. GilaMonster won't start a second copy. Stop the other program, or change the port in server.properties.")
        case let .unsure(why):
            return ("GilaMonster couldn't tell whether \(server) is already running",
                    "\(why), so it won't start the server, in case a copy is already running. Try again in a moment.")
        }
    }
}

/// Reads processes from the kernel. Nothing is started to ask.
enum SystemProcesses {
    static func allPIDs() -> [Int32]? {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return nil }
        // Room for processes started between the two calls.
        var pids = [Int32](repeating: 0, count: Int(estimate) + 256)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard count > 0 else { return nil }
        return Array(pids.prefix(Int(count))).filter { $0 > 0 }
    }

    static func facts(_ pid: Int32) -> OutsideCopy.Facts? {
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let sameUser: Bool?
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size {
            sameUser = bsd.pbi_uid == getuid()
        } else {
            // Gone, or not ours to read.
            guard kill(pid, 0) == 0 || errno == EPERM else { return nil }
            sameUser = nil
        }
        // Only Java's folder and arguments are wanted, so the rest of the Mac's processes cost one read each.
        let program = SystemInfo.executablePath(pid: pid)
        guard let program, OutsideCopy.isJava(program) else {
            return OutsideCopy.Facts(executable: program, workingDirectory: nil, arguments: nil, sameUser: sameUser)
        }
        return OutsideCopy.Facts(executable: program, workingDirectory: SystemInfo.workingDirectory(pid: pid)?.path,
                                 arguments: arguments(pid), sameUser: sameUser)
    }

    /// A process's arguments from the kernel (KERN_PROCARGS2), without its environment.
    static func arguments(_ pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        // The program's path, then padding.
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var out: [String] = []
        while index < size, out.count < Int(argc) {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            out.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return out.count == Int(argc) ? out : nil
    }

    static func portHeld(_ port: Int) -> Bool? {
        guard (1...65535).contains(port) else { return nil }
        return SystemInfo.isPortBusy(port)
    }
}
