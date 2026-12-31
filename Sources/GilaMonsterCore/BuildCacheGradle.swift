import Darwin
import Foundation

// K1330, store 2: the Maven artifacts the plugin builds resolve, such as the floating Paper API line.
//
// GilaMonster keeps a tiny Gradle project of its own that declares the same repositories and the same floating
// lines, and runs it with --refresh-dependencies. Gradle then refreshes the shared ~/.gradle/caches the plugin
// builds read. The project holds no code of its own and builds nothing.
//
// It borrows a Gradle that is already on this Mac (one a plugin's wrapper downloaded), so nothing new is fetched
// to get started. With none, or with no Java, it says so and the jar refresh carries on without it.

public enum BuildCacheGradle {
    /// What the plugin builds resolve. Floating on the build number, as the plugins' own files are.
    public static let coordinates = [
        "io.papermc.paper:paper-api:26.1.2.build.+",
        "io.papermc.paper:paper-api:26.2.build.+",
        "io.papermc.paper:paper-api:26.3.build.+",
        "de.bluecolored:bluemap-api:+",
    ]
    public static let javaMinimum = 17

    public static func projectFolder(_ env: BuildCacheEnvironment) -> URL { env.folder.appendingPathComponent("resolver", isDirectory: true) }

    public static let settingsFile = "rootProject.name = \"gilamonster-resolver\"\n"

    public static var buildFile: String {
        let list = coordinates.map { "    \"\($0)\"" }.joined(separator: ",\n")
        return """
        // Written by GilaMonster. It only resolves, so Gradle refreshes its shared cache. Edits are overwritten.
        plugins { `java-library` }

        repositories {
            mavenCentral()
            maven("https://repo.papermc.io/repository/maven-public/")
            maven("https://repo.bluecolored.de/releases") { content { includeGroupAndSubgroups("de.bluecolored") } }
        }

        val coordinates = listOf(
        \(list)
        )

        tasks.register("refreshAll") {
            doLast {
                for (c in coordinates) {
                    try {
                        val cfg = configurations.detachedConfiguration(dependencies.create(c))
                        // What a plugin build asks for, so Gradle picks the same files for the cache.
                        cfg.attributes {
                            attribute(Usage.USAGE_ATTRIBUTE, objects.named(Usage::class.java, Usage.JAVA_API))
                            attribute(Category.CATEGORY_ATTRIBUTE, objects.named(Category::class.java, Category.LIBRARY))
                            attribute(LibraryElements.LIBRARY_ELEMENTS_ATTRIBUTE, objects.named(LibraryElements::class.java, LibraryElements.JAR))
                            attribute(TargetJvmVersion.TARGET_JVM_VERSION_ATTRIBUTE, 25)
                        }
                        val files = cfg.resolve()
                        println("GM-OK $c ${files.size}")
                    } catch (e: Exception) {
                        println("GM-FAIL $c ${generateSequence<Throwable>(e) { it.cause }.last().message?.lineSequence()?.firstOrNull()?.take(200) ?: "no reason given"}")
                    }
                }
            }
        }

        """
    }

    public struct Line: Equatable, Sendable { public var coordinate: String; public var ok: Bool; public var note: String }

    /// Reads the task's own lines. Anything else Gradle printed is ignored.
    public static func parse(_ output: String) -> [Line] {
        output.components(separatedBy: .newlines).compactMap { raw in
            let parts = raw.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2, parts[0] == "GM-OK" || parts[0] == "GM-FAIL" else { return nil }
            return Line(coordinate: parts[1], ok: parts[0] == "GM-OK", note: parts.count > 2 ? parts[2] : "")
        }
    }

    /// The newest Gradle a plugin's wrapper has already unpacked on this Mac.
    public static func findGradle(in gradleHome: URL) -> URL? {
        let dists = gradleHome.appendingPathComponent("wrapper/dists", isDirectory: true)
        var found: [(version: String, url: URL)] = []
        for dist in FileOps.children(dists) where dist.lastPathComponent.hasPrefix("gradle-") && dist.lastPathComponent.hasSuffix("-bin") {
            for hash in FileOps.children(dist) {
                for unpacked in FileOps.children(hash) where unpacked.lastPathComponent.hasPrefix("gradle-") {
                    let bin = unpacked.appendingPathComponent("bin/gradle")
                    if FileManager.default.isExecutableFile(atPath: bin.path) {
                        found.append((unpacked.lastPathComponent.replacingOccurrences(of: "gradle-", with: ""), bin))
                    }
                }
            }
        }
        return found.max { $0.version.compare($1.version, options: .numeric) == .orderedAscending }?.url
    }

    /// True while another process holds one of Gradle's cache locks, so a build is using the cache right now.
    public static func cacheBusy(gradleHome: URL) -> Bool {
        let caches = gradleHome.appendingPathComponent("caches", isDirectory: true)
        var candidates = [caches.appendingPathComponent("journal-1/journal-1.lock")]
        for version in FileOps.children(caches) { candidates.append(version.appendingPathComponent("fileHashes/fileHashes.lock")) }
        for file in candidates {
            let fd = open(file.path, O_RDWR)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var probe = flock()
            probe.l_type = Int16(F_WRLCK)
            probe.l_whence = Int16(SEEK_SET)
            if fcntl(fd, F_GETLK, &probe) == 0, probe.l_type != Int16(F_UNLCK) { return true }
        }
        return false
    }

    public enum Outcome: Equatable, Sendable {
        case refreshed([Line])
        /// Not run, with the reason in words. The jar refresh isn't affected.
        case notRun(String)
    }

    /// Runs the resolver once. `runner` is the Gradle process, replaceable so the checks never start one.
    public static func refresh(
        _ env: BuildCacheEnvironment, gradleHome: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gradle"),
        java: JavaRuntime?,
        runner: @Sendable (_ gradle: String, _ javaHome: String, _ project: URL) async throws -> String = BuildCacheGradle.runGradle
    ) async -> Outcome {
        guard BuildCache.begin() else { return .notRun("A refresh is already running.") }
        defer { BuildCache.end() }
        var manifest = BuildCache.load(env)
        func finish(_ outcome: Outcome, _ note: String, good: Bool) -> Outcome {
            manifest.gradle.lastRun = env.now()
            if good { manifest.gradle.lastGoodRun = env.now() }
            manifest.gradle.lastNote = note
            BuildCache.log(&manifest, env, .gradle, nil, note)
            try? BuildCache.save(manifest, env)
            return outcome
        }
        if FileOps.exists(env.testServerLock) { return .notRun("A test server is running, so the library refresh waits.") }
        guard let free = env.freeSpace(gradleHome), free >= BuildCache.diskFloor else {
            return finish(.notRun("Not enough free disk for the library refresh."), "Library refresh stopped on the disk floor.", good: false)
        }
        guard let gradle = findGradle(in: gradleHome) else {
            return finish(.notRun("No Gradle found. Build a plugin once, and it will be picked up."), "Library refresh skipped: no Gradle on this Mac.", good: false)
        }
        guard let java, java.major >= javaMinimum else {
            return finish(.notRun("No Java \(javaMinimum) or newer found."), "Library refresh skipped: no usable Java.", good: false)
        }
        if cacheBusy(gradleHome: gradleHome) { return .notRun("A build is using Gradle's cache, so the library refresh waits.") }
        let project = projectFolder(env)
        do {
            try FileOps.ensureDir(project)
            try FileOps.writeAtomic(settingsFile, to: project.appendingPathComponent("settings.gradle.kts"))
            try FileOps.writeAtomic(buildFile, to: project.appendingPathComponent("build.gradle.kts"))
            let javaHome = URL(fileURLWithPath: java.path).deletingLastPathComponent().deletingLastPathComponent().path
            let lines = parse(try await runner(gradle.path, javaHome, project))
            guard !lines.isEmpty else {
                return finish(.notRun("Gradle ran but reported nothing."), "Library refresh: Gradle gave no answer.", good: false)
            }
            let bad = lines.filter { !$0.ok }
            let note = bad.isEmpty ? "Libraries refreshed (\(lines.count))." : "Libraries refreshed, \(bad.count) of \(lines.count) didn't resolve: \(bad.map(\.coordinate).joined(separator: ", "))."
            return finish(.refreshed(lines), note, good: bad.isEmpty)
        } catch {
            let message = (error as? AppError)?.message ?? error.localizedDescription
            return finish(.notRun(message), "Library refresh failed: \(message)", good: false)
        }
    }

    @Sendable public static func runGradle(_ gradle: String, _ javaHome: String, _ project: URL) async throws -> String {
        let result = try await Tool.run("/usr/bin/env", ["JAVA_HOME=\(javaHome)", gradle, "--no-daemon", "--console=plain", "-q",
                                                         "--refresh-dependencies", "refreshAll"],
                                        cwd: URL(fileURLWithPath: project.path).absoluteURL, timeout: 20 * 60)
        guard result.ok || result.out.contains("GM-") else {
            throw AppError("Gradle stopped: \(String(result.err.split(separator: "\n").first ?? "no reason given"))")
        }
        return result.out
    }
}
