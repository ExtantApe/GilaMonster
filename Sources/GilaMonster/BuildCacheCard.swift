import AppKit
import GilaMonsterCore
import SwiftUI

/// K1330: keeps the bot tests' jars and the plugin builds' libraries current. Off until the owner turns it on once.
/// Runs on launch, on wake and every 12 hours while the app is open, when the last good run is over a day old.
/// Nothing runs after the app quits.
@MainActor @Observable
final class BuildCacheModel {
    private(set) var manifest = BuildCache.load(.live())
    private(set) var running = false
    private(set) var message: String?
    private var timer: Timer?

    var enabled: Bool {
        get { AppDefaults.store.bool(forKey: BuildCache.enabledKey) }
        set {
            AppDefaults.store.set(newValue, forKey: BuildCache.enabledKey)
            if newValue { start(); Task { await refresh(force: true) } } else { stop() }
        }
    }
    var jarFolder: URL { BuildCacheEnvironment.live().jarFolder }

    /// Called once when the app opens. Does nothing in a snapshot run or the Advisor trial, which only draw pages.
    func start() {
        guard enabled, !AppMode.isSnapshot, !AdvisorTrial.isOn, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: BuildCache.tickEvery, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh(force: false) }
        }
        Task { await refresh(force: false) }
    }
    func stop() { timer?.invalidate(); timer = nil }

    func wake() { if enabled, timer != nil { Task { await refresh(force: false) } } }

    func reload() { manifest = BuildCache.load(.live()) }

    func refresh(force: Bool) async {
        guard enabled, !running else { return }
        let env = BuildCacheEnvironment.live()
        if !force, !BuildCache.isDue(BuildCache.load(env), now: Date()) { return }
        running = true
        message = "Checking Paper and each plugin's own page…"
        let report = await BuildCache.refresh(env)
        switch report.outcome {
        case .skipped(let why): message = why
        case .stoppedLowDisk(let free): message = "Stopped: only \(free / 1_000_000_000) GB free, and the floor is 50 GB."
        case .finished:
            message = "Checked. \(report.proposed.count) waiting to accept, \(report.failed.count) failed."
            let java = JavaManager.best(for: BuildCacheGradle.javaMinimum, in: await JavaManager.discover())
            switch await BuildCacheGradle.refresh(env, java: java) {
            case .refreshed(let lines): message = (message ?? "") + " Libraries: \(lines.filter(\.ok).count) of \(lines.count) refreshed."
            case .notRun(let why): message = (message ?? "") + " Libraries: \(why)"
            }
        }
        reload()
        running = false
        Announcer.say(message ?? "Done.", urgent: false)
    }

    func accept(_ id: String) {
        do { try BuildCache.accept(id, .live()); reload() } catch { message = (error as? AppError)?.message ?? error.localizedDescription }
    }
    func decline(_ id: String) { try? BuildCache.decline(id, .live()); reload() }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "Use This Folder"
        panel.message = "Where the test jars are kept."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if BuildCache.isInside(url, AppPaths.servers) {
            message = "That folder is inside your servers folder. Pick one outside it."
            return
        }
        AppDefaults.store.set(url.path, forKey: BuildCache.jarFolderKey)
        reload()
    }

    var overviewLine: String? { BuildCache.overviewLine(manifest, enabled: enabled, now: Date()) }
}

struct BuildCacheCard: View {
    @Bindable var cache: BuildCacheModel

    private static let day: Date.FormatStyle = .dateTime.month(.abbreviated).day().hour().minute()

    var body: some View {
        Card(title: "Tests and builds", systemImage: "arrow.triangle.2.circlepath",
             subtitle: "Keeps the jars the bot tests load, and the libraries the plugin builds use, up to date.") {
            Toggle("Keep test jars and build libraries current", isOn: Binding(get: { cache.enabled }, set: { cache.enabled = $0 }))
                .toggleStyle(.checkbox)
            Hint("Jars come only from Paper's own service and each plugin's own release page, over https, and every file's hash is checked. Libraries come from Maven Central, Paper's and BlueMap's own repositories. Nothing is installed on any server.")
            Hint("A new jar is used only after you accept it here. It stops under 50 GB free and waits while a test server is running.")
            if cache.enabled { details }
        }
        .onAppear { cache.reload() }
    }

    @ViewBuilder private var details: some View {
        HStack {
            Button(cache.running ? "Checking…" : "Check Now") { Task { await cache.refresh(force: true) } }
                .buttonStyle(.themed).disabled(cache.running)
            if let good = cache.manifest.lastGoodRun { Hint("Last good run \(good.formatted(Self.day))") } else { Hint("No good run yet") }
        }
        if let message = cache.message { Hint(message) }
        Fact(label: "Jar folder", value: (cache.jarFolder.path as NSString).abbreviatingWithTildeInPath, wraps: true)
        Button("Change Folder…") { cache.chooseFolder() }.buttonStyle(.themed)

        let waiting = cache.manifest.entries.filter { $0.proposal != nil }
        if !waiting.isEmpty {
            Text("Updates to accept").type(.label()).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            ForEach(waiting) { entry in
                if let p = entry.proposal {
                    Callout(tone: .info, title: "\(entry.title) \(p.label)",
                            detail: entry.pinned.map { "Current: \($0.version)." } ?? "Nothing in use yet.") {
                        HStack {
                            Button("Accept") { cache.accept(entry.id) }.buttonStyle(.themedPrimary).disabled(cache.running)
                                .accessibilityLabel("Accept \(entry.title) \(p.label)")
                            Button("Keep Current") { cache.decline(entry.id) }.buttonStyle(.themed).disabled(cache.running)
                                .accessibilityLabel("Keep Current \(entry.title)")
                        }
                    }
                }
            }
        }

        Text("In use").type(.label()).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
        ForEach(cache.manifest.entries) { entry in
            Fact(label: entry.title, value: entry.pinned?.label ?? (entry.lastError ?? "Not checked yet"), wraps: true)
        }

        let events = cache.manifest.events.prefix(8)
        if !events.isEmpty {
            Text("Recent").type(.label()).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            ForEach(Array(events)) { event in
                // The word, not only a colour, says what went wrong.
                let failed = event.kind == .failed || event.kind == .stopped
                Text("\(event.date.formatted(Self.day))  \(failed ? "Problem: " : "")\(event.text)")
                    .type(.body).foregroundStyle(failed ? Theme.warning : Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
