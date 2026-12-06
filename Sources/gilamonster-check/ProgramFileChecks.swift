import Foundation
import Security
@testable import GilaMonsterCore

// A rebuild during a run (K980). On 2026-12-01 a loaded run crashed at the session actions check: `swift build` had
// replaced this program's file 12 seconds into the run. macOS ties a Keychain item to the program that made it, so
// once the file on disk is a different program, the throwaway keychain stops handing back the token this run made.
// Every session call was then refused as a wrong token, nobody was asked, and `asked.last!` found nothing.
// Replacing the file mid-run does the same every time, and a later read can sit on a macOS password window instead.
// So the run notes a change to its own file and fails with the reason, Keychain checks after a change don't touch the
// Keychain, and the session checks stop with a plain failure instead of crashing.

enum ProgramFile {
    /// What identifies the file on disk: a rebuild writes a new file and renames it over the old one.
    struct Stamp: Equatable {
        var device: Int64, inode: UInt64, size: Int64, seconds: Int, nanoseconds: Int
    }

    static let path = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]

    static func stamp(_ path: String) -> Stamp? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Stamp(device: Int64(info.st_dev), inode: UInt64(info.st_ino), size: Int64(info.st_size),
                     seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec)
    }

    /// Taken once, as the run starts.
    nonisolated(unsafe) static var atStart: Stamp?

    /// As the run starts: takes the stamp, and turns off Keychain password windows for this process. The run is
    /// unattended and its throwaway keychains never need one, so a read that would ask fails at once instead of
    /// waiting on a window in front of whoever is at the Mac (after a rebuild, every read would ask).
    static func begin() {
        atStart = stamp(path)
        SecKeychainSetUserInteractionAllowed(false)
    }

    /// What to say when the file changed between two stamps, or nil when it didn't. A file that can't be read at
    /// one end counts as changed: the run can't show it wasn't.
    static func changeNote(from start: Stamp?, to now: Stamp?) -> String? {
        guard start == nil || start != now else { return nil }
        return "This check's program file changed while it ran (rebuilt?). macOS ties Keychain items to the program "
            + "that made them, so Keychain checks fail after that. Run it again once the build is done."
    }

    /// The note for this run so far.
    static func replacedNote() -> String? { changeNote(from: atStart, to: stamp(path)) }
}

/// Fails the run when its own file changed while it ran. Called just before the summary.
@MainActor func programFileUnchangedCheck() {
    let note = ProgramFile.replacedNote()
    check(note == nil, note ?? "")
}

/// Why a check's throwaway keychain can't be used for session calls, or nil when the token it was given reads back.
/// The token itself is never put in the words.
func sessionTokenProblem(made: String, readBack: SessionAccess.TokenRead) -> String? {
    if made.isEmpty { return "the throwaway keychain didn't keep a session token" }
    switch readBack {
    case .token(let value) where value == made: return nil
    case .token: return "the throwaway keychain gave back a different session token"
    case .denied: return "the throwaway keychain refused this program the session token"
    case .missing: return "the throwaway keychain lost the session token"
    case .failed(let status): return "the throwaway keychain couldn't read the session token (error \(status))"
    }
}

/// Makes the session token in a check's throwaway keychain and reads it back. Nil, with a failure that says why, when
/// that doesn't work: every session call after it would be refused, so the check stops there.
@MainActor func checkedSessionToken(_ keychain: SecKeychain, for what: String, line: Int = #line) -> String? {
    // After a rebuild a read can sit on a macOS password window, so the Keychain isn't touched at all.
    if let replaced = ProgramFile.replacedNote() {
        check(false, "\(what): not checked. \(replaced)", line: line)
        return nil
    }
    let made = SessionAccess.token(create: true, keychain: keychain) ?? ""
    guard let problem = sessionTokenProblem(made: made, readBack: SessionAccess.readToken(create: false, keychain: keychain)) else { return made }
    check(false, "\(what): \(problem), so the rest can't be checked. \(ProgramFile.replacedNote() ?? "")", line: line)
    return nil
}

@MainActor func programFileChecks() {
    section("A rebuild during a run (K980)")
    let dir = folder("program-file")
    let file = dir.appendingPathComponent("made-up-program")
    write("one", file)
    let first = ProgramFile.stamp(file.path)
    check(first != nil, "a file's stamp can be read")
    equal(ProgramFile.changeNote(from: first, to: ProgramFile.stamp(file.path)), nil, "an unchanged file says nothing")
    let next = dir.appendingPathComponent("made-up-program.next")
    write("two", next)
    _ = rename(next.path, file.path)
    let renamed = ProgramFile.stamp(file.path)
    check(ProgramFile.changeNote(from: first, to: renamed)?.contains("rebuilt") == true, "a new file renamed over it, as a rebuild does, is a change")
    if let handle = FileHandle(forWritingAtPath: file.path) { handle.seekToEndOfFile(); handle.write(Data("more".utf8)); handle.closeFile() }
    check(ProgramFile.changeNote(from: renamed, to: ProgramFile.stamp(file.path)) != nil, "so is the same file written in place")
    check(ProgramFile.changeNote(from: renamed, to: nil) != nil, "a file that's gone counts as changed")
    check(ProgramFile.changeNote(from: nil, to: nil) != nil, "and so does one that couldn't be read at the start")
    check(ProgramFile.atStart != nil, "this run took its own file's stamp as it started")

    equal(sessionTokenProblem(made: "made-up", readBack: .token("made-up")), nil, "a token that reads back is fine")
    for (read, words) in [(SessionAccess.TokenRead.denied, "refused"), (.missing, "lost"), (.failed(-25293), "-25293"),
                          (.token("other"), "different")] {
        let problem = sessionTokenProblem(made: "made-up", readBack: read)
        check(problem?.contains(words) == true && problem?.contains("made-up") == false, "a read that ends \(read) is a problem, said without the token: \(problem ?? "none")")
    }
    check(sessionTokenProblem(made: "", readBack: .missing) != nil, "and so is a token that was never kept")
    let (path, _) = throwawayKeychain("program-file")
    var kc: SecKeychain?
    if SecKeychainOpen(path, &kc) == errSecSuccess, let kc {
        check(checkedSessionToken(kc, for: "a fresh throwaway keychain")?.count == 64, "a fresh throwaway keychain keeps and gives back its token")
    } else {
        check(false, "couldn't open the throwaway keychain")
    }

    // After a rebuild a Keychain read would put a macOS password window in front of whoever is at the Mac and wait
    // for it. The check runs unattended, so it never lets the Keychain ask: such a read fails at once instead.
    var interaction: DarwinBoolean = true
    SecKeychainGetUserInteractionAllowed(&interaction)
    check(!interaction.boolValue, "the check never lets the Keychain show a password window")
}
