import Darwin
import Foundation

/// Finds a copy of a server that GilaMonster didn't start (K898). Paper's own restart-on-crash can relaunch a server
/// from its start script after a freeze, as its own process with no GilaMonster parent. Before this, GilaMonster only
/// knew a server it had started or one named in its pid file, so it showed that copy as Stopped and would have started
/// a second one on the same folder and ports.
///
/// Read-only: it lists processes and reads their program, folder and arguments from the kernel, and, before a start,
/// tries to bind the server's ports for a moment. It never signals or stops anything. When it can't tell, the answer
/// is unsure, and GilaMonster refuses to start.
public enum OutsideCopy {
    /// What one process looks like from outside. Any part can be unreadable (nil).
    public struct Facts: Equatable, Sendable {
        public var executable: String?
        public var workingDirectory: String?
        public var arguments: [String]?
        /// Whether it belongs to the same Mac user as GilaMonster. Another user's processes can't be looked into.
        public var sameUser: Bool?
        /// When it started, in microseconds since 1970. With the process number, this tells one process from a later
        /// one that was given the same number.
        public var started: UInt64?
        public init(executable: String?, workingDirectory: String?, arguments: [String]? = nil, sameUser: Bool? = true, started: UInt64? = nil) {
            self.executable = executable; self.workingDirectory = workingDirectory; self.arguments = arguments; self.sameUser = sameUser
            self.started = started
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
        /// More than one Java process runs in the folder and none is clearly the server (security review M4). Start is
        /// refused, and nothing is offered a stop, since a yes would be about a guess.
        case several(pids: [Int32], how: String)
        /// Nothing visible runs in the folder, but one of this server's ports is held.
        case portHeld(Int)
        /// It couldn't be told. Start is refused. The words name any process that couldn't be read and how to clear it.
        case unsure(String)
    }

    /// Looks for a server running in `root` that isn't `own` (the process GilaMonster started, if any).
    /// `ports` are the game port and, when the remote console is on, its port. The five-second look passes none, so
    /// nothing binds a port on every tick; Start's checks pass them (security review L7).
    public static func find(root: URL, jarName: String, ports: [Int], own: Int32?, probe: Probe = OutsideCopy.probe) -> Finding {
        let folder = canonical(root.path)
        guard let pids = probe.listPIDs() else {
            return .unsure("GilaMonster couldn't read the list of programs running on this Mac. Try again in a moment.")
        }
        var found: [(pid: Int32, how: String, jar: String?)] = []
        var hidden: [Int32] = []
        for pid in pids where pid > 0 && pid != own && pid != getpid() {
            guard let facts = probe.facts(pid) else { continue }   // gone since the list was read
            // Another user's processes can't be looked into, and aren't GilaMonster's to manage. One of ours that
            // hides its program or its folder could be this server, so it makes the answer unsure (review L5).
            guard let program = facts.executable else {
                if facts.sameUser != false { hidden.append(pid) }
                continue
            }
            guard isJava(program) else { continue }
            guard let directory = facts.workingDirectory else {
                if facts.sameUser != false { hidden.append(pid) }
                continue
            }
            guard canonical(directory) == folder else { continue }
            found.append((pid, describe(facts.arguments, jarName: jarName), jarArgument(facts.arguments)))
        }
        if !hidden.isEmpty {
            // A process caught exiting, or part-way through starting another program, can't be read for a moment.
            // Observed in the check suite, which starts and ends many short programs. Each is read once more after
            // a short pause; only one still hidden makes the answer unsure.
            usleep(100_000)
            hidden = hidden.filter { pid in
                guard let again = probe.facts(pid) else { return false }
                if again.sameUser == false { return false }
                guard let program = again.executable else { return true }
                guard isJava(program) else { return false }
                guard let directory = again.workingDirectory else { return true }
                if canonical(directory) == folder { found.append((pid, describe(again.arguments, jarName: jarName), jarArgument(again.arguments))) }
                return false
            }
        }
        found.sort { $0.pid < $1.pid }
        if found.count == 1 { return .running(pid: found[0].pid, how: found[0].how) }
        if found.count > 1 {
            // Several in one folder: the one running this server's jar is the server, if exactly one does (review M4).
            let matching = jarName.isEmpty ? [] : found.filter { $0.jar == jarName }
            if matching.count == 1 {
                let others = found.filter { $0.pid != matching[0].pid }.map(\.pid)
                return .running(pid: matching[0].pid, how: matching[0].how + " \(found.count) Java programs are running in it; the other \(others.count == 1 ? "is process" : "are processes") \(numbers(others)).")
            }
            let pids = found.map(\.pid)
            return .several(pids: pids, how: "\(found.count) Java programs are running in this server's folder, processes \(numbers(pids)), and GilaMonster can't tell which one is the server.")
        }
        if !hidden.isEmpty {
            hidden.sort()
            let one = hidden.count == 1
            return .unsure("GilaMonster couldn't see what \(one ? "process" : "processes") \(numbers(hidden)) of yours \(one ? "is" : "are") running, or in which folder, so \(one ? "it" : "one") could be this server. End \(one ? "that program" : "those programs"), then try again.")
        }
        for port in ports {
            switch probe.portHeld(port) {
            case .some(true): return .portHeld(port)
            case .some(false): continue
            case .none: return .unsure("GilaMonster couldn't check whether port \(port) is free. Try again in a moment.")
            }
        }
        return .none
    }

    /// Whether `pid` is still the process that was seen as `seen`: the same Java program, started at the same moment,
    /// owned by this Mac user, and running in `root`. Checked straight before any signal, after any wait, so a
    /// process number handed to something else in the meantime is never signalled (security review M2).
    public static func stillSame(pid: Int32, as seen: Facts, root: URL, probe: Probe = OutsideCopy.probe) -> Bool {
        guard pid > 0, let now = probe.facts(pid), let program = now.executable, isJava(program),
              program == seen.executable, now.sameUser == true, now.started == seen.started,
              let directory = now.workingDirectory, canonical(directory) == canonical(root.path) else { return false }
        return true
    }

    /// Only a copy that's clearly the server is offered a stop. Several in the folder, or unsure, offer none.
    public static func canOfferStop(_ finding: Finding) -> Bool {
        if case .running = finding { true } else { false }
    }

    /// Java itself, by the program's file name. A Java started as `java` from any JDK, or through a wrapper that
    /// keeps the name, counts.
    static func isJava(_ program: String) -> Bool {
        URL(fileURLWithPath: program).lastPathComponent.lowercased() == "java"
    }

    static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// "4100", "4100 and 4101", "4100, 4101 and 4102".
    static func numbers(_ pids: [Int32]) -> String {
        let words = pids.map(String.init)
        guard words.count > 1 else { return words.first ?? "" }
        return words.dropLast().joined(separator: ", ") + " and " + words.last!
    }

    /// The file name after `-jar`, exactly as given, for matching against the server's jar.
    static func jarArgument(_ arguments: [String]?) -> String? {
        guard let arguments, let at = arguments.firstIndex(of: "-jar"), at + 1 < arguments.count else { return nil }
        return URL(fileURLWithPath: arguments[at + 1]).lastPathComponent
    }

    /// The longest jar name shown, after cleaning.
    static let jarShown = 64

    /// What matched, for the banner and the session's status. Names the jar only, never anything players typed. The
    /// jar name comes from another program's arguments, so control characters, line breaks and bidi marks are taken
    /// out and it's cut short before it's shown or said (security review L6).
    static func describe(_ arguments: [String]?, jarName: String) -> String {
        let base = "A Java program is running in this server's folder."
        guard let raw = jarArgument(arguments) else { return base }
        var jar = AwayPassWords.clean(raw).trimmingCharacters(in: .whitespaces)
        if jar.count > jarShown { jar = String(jar.prefix(jarShown - 1)) + "\u{2026}" }
        guard !jar.isEmpty else { return base }
        if !jarName.isEmpty, raw == jarName { return "\(base) It runs \(jar), this server's jar." }
        return "\(base) It runs \(jar)."
    }

    public static let bannerTitle = "This server is already running outside GilaMonster"

    /// The banner's words: what was seen, then what that means here.
    public static func bannerDetail(_ finding: Finding, pid: Int32) -> String {
        switch finding {
        case let .running(_, how):
            return "\(how) Process \(pid). Its console isn't available here, and GilaMonster won't start a second copy while it runs. Stop it here, with a yes first, to take over."
        case let .several(_, how):
            return "\(how) GilaMonster won't start another, and won't offer to stop one while it can't tell. End the copies you don't want (Activity Monitor finds them by process number), and this banner updates."
        case let .unsure(why):
            return "Process \(pid) was seen running in this server's folder, and GilaMonster can't look again right now. \(why) It won't offer a stop until it can see that process again."
        case .none, .portHeld:
            return "A Java program is running in this server's folder. Process \(pid). GilaMonster won't start a second copy while it runs."
        }
    }

    /// The question before GilaMonster signals a process it didn't start. The owner's yes is the only way through.
    public static func stopQuestion(server: String) -> (title: String, message: String, button: String) {
        ("Stop the copy of \(server) running outside GilaMonster?",
         "GilaMonster didn't start it. It's sent the shutdown signal Paper saves its worlds on, and GilaMonster waits up to a minute for it to finish. If it was started by a script that restarts it, it may come back, and the banner will say so.",
         "Stop It")
    }

    /// Why a stop of the outside copy isn't offered, or nil when it is.
    public static func stopRefusal(_ finding: Finding, server: String) -> String? {
        switch finding {
        case .running: return nil
        case let .several(_, how):
            return "\(how) Nothing was stopped, since a yes would be about a guess. End the copies that aren't the server first."
        case let .unsure(why):
            return "\(why) Nothing was stopped, since GilaMonster can't see that the process is still the copy of \(server)."
        case .none, .portHeld:
            return "GilaMonster can't see a copy of \(server) running in its folder now, so nothing was stopped."
        }
    }

    /// The words for a refused start, and for the banner, in one place.
    public static func refusal(_ finding: Finding, server: String) -> (title: String, detail: String)? {
        switch finding {
        case .none: return nil
        case let .running(pid, how):
            return ("\(server) is already running outside GilaMonster",
                    "\(how) Process \(pid). It may have been started by a script, a terminal, or the server's own restart after a crash. GilaMonster won't start a second copy on the same folder and ports. Stop that copy first.")
        case let .several(_, how):
            return ("\(server) is already running outside GilaMonster",
                    "\(how) GilaMonster won't start a second copy on the same folder and ports, and won't stop one while it can't tell which is the server. End the copies you don't want, then try again.")
        case let .portHeld(port):
            return ("Port \(port) is already in use",
                    "Something on this Mac holds port \(port), and GilaMonster can't see what. It could be a copy of \(server) it can't look into. GilaMonster won't start a second copy. Stop the other program, or change the port in server.properties.")
        case let .unsure(why):
            return ("GilaMonster couldn't tell whether \(server) is already running",
                    "\(why) It won't start the server while it can't tell, in case a copy is already running.")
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
        let started: UInt64?
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size {
            guard bsd.pbi_status != UInt32(SZOMB) else { return nil }   // exited, waiting for its parent: gone
            sameUser = bsd.pbi_uid == getuid()
            started = UInt64(bsd.pbi_start_tvsec) * 1_000_000 + UInt64(bsd.pbi_start_tvusec)
        } else if let info = kinfo(pid) {
            // Observed: proc_pidinfo fails for a zombie, which kill(pid, 0) still finds. The kernel's process
            // table says which it is, and whose.
            guard info.kp_proc.p_stat != CChar(SZOMB) else { return nil }
            sameUser = info.kp_eproc.e_ucred.cr_uid == getuid()
            let t = info.kp_proc.p_un.__p_starttime
            started = UInt64(t.tv_sec) * 1_000_000 + UInt64(t.tv_usec)
        } else {
            // Gone, or not ours to read.
            guard kill(pid, 0) == 0 || errno == EPERM else { return nil }
            sameUser = nil
            started = nil
        }
        // Only Java's folder and arguments are wanted, so the rest of the Mac's processes cost one read each.
        let program = SystemInfo.executablePath(pid: pid)
        if program == nil, kill(pid, 0) != 0, errno == ESRCH { return nil }   // exited between the two reads
        guard let program, OutsideCopy.isJava(program) else {
            return OutsideCopy.Facts(executable: program, workingDirectory: nil, arguments: nil, sameUser: sameUser, started: started)
        }
        return OutsideCopy.Facts(executable: program, workingDirectory: SystemInfo.workingDirectory(pid: pid)?.path,
                                 arguments: arguments(pid), sameUser: sameUser, started: started)
    }

    /// When a process started, in microseconds since 1970, or nil when it can't be read.
    static func startTime(_ pid: Int32) -> UInt64? { facts(pid)?.started }

    static func kinfo(_ pid: Int32) -> kinfo_proc? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size == MemoryLayout<kinfo_proc>.size, info.kp_proc.p_pid == pid else { return nil }
        return info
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
        return SystemInfo.portState(port)
    }
}
