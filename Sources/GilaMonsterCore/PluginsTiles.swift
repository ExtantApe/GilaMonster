import Foundation

package struct PluginsTileSnapshot {
    package var supportsPlugins = true
    package var plugins: [InstalledPlugin] = []
    package var records: [String: PluginRecord] = [:]
    package var pending: [PendingChange] = []
    package var installing: Set<String> = []
    package var queued: Set<String> = []
    package var failures: [String: String] = [:]
    package var activity: String?
    package var checking = false
    package var stopped = false
    package var trialRunning = false
    package var hasArchive = false
    package var gameVersion: GameVersion?

    package init() {}
}

package struct PluginsTiles {
    package struct Row: Identifiable {
        package let plugin: InstalledPlugin
        package let record: PluginRecord
        package let actionName: String
        package let state: String
        package let checked: String?
        package let problem: String?
        package let failure: String?
        package let conflict: String?
        package let offer: UpdateCandidate?
        package let updateBlocked: String?
        package let updateRefused: Bool
        package let installing: Bool

        package var id: String { plugin.id }
        package var version: String? { plugin.version.isEmpty ? nil : plugin.version }
        package var spoken: String {
            [actionName, version.map { "Version \($0)" } ?? "Version unknown",
             plugin.enabled ? "Enabled" : "Disabled", state].joined(separator: ", ")
        }
    }

    package struct Message: Identifiable {
        package enum Kind { case info, warning, error }
        package let id: String
        package let kind: Kind
        package let title: String
        package var detail: String? = nil
    }

    package let installedCount: Int?
    package let updateCount: Int?
    package let rows: [Row]
    package let messages: [Message]
    package let checkBlocked: String?
    package let restoreBlocked: String?
    package let trialBlocked: String?
    package let updateAllBlocked: String?
    package var updates: [Row] { rows.filter { $0.offer != nil } }
}

package func pluginTileMessage(_ text: String) -> String {
    text.replacingOccurrences(of: #"(?i)\b(?:[a-z][a-z0-9+.-]*://|www\.)[^\s<>"]+|\b(?:\d{1,3}\.){3}\d{1,3}(?::\d+)?"#,
                              with: "[address hidden]", options: .regularExpression)
}

package func pluginsTiles(_ snapshot: PluginsTileSnapshot, now: Date = .now) -> PluginsTiles {
    let names = Dictionary(grouping: snapshot.plugins, by: \.key)
    var usedNames = Set(names.values.filter { $0.count == 1 }.compactMap { $0.first?.key })
    let problems = PluginScanner.staticProblems(snapshot.plugins, mc: snapshot.gameVersion)
    var messages: [PluginsTiles.Message] = []
    let checkBlocked = snapshot.checking ? "An update check is in progress." : nil
    let restoreBlocked = snapshot.stopped ? nil : "Stop the server before restoring an archived jar."
    let updateAllBlocked = snapshot.installing.isEmpty && snapshot.queued.isEmpty ? nil : "Wait for the current plugin updates to finish."
    let trialBlocked = snapshot.trialRunning ? "Wait for the current test copy to finish." : nil
    if !snapshot.supportsPlugins {
        messages.append(.init(id: "unsupported", kind: .info, title: "Vanilla servers don't run plugins",
                              detail: "Switch to Paper on the Software page to use them."))
    }
    if let checkBlocked {
        messages.append(.init(id: "checking", kind: .info, title: checkBlocked))
    }
    if let trialBlocked, snapshot.records.values.contains(where: { $0.available?.downloadURL != nil }) {
        messages.append(.init(id: "trial", kind: .warning, title: trialBlocked))
    }
    if snapshot.hasArchive, let restoreBlocked {
        messages.append(.init(id: "restore", kind: .warning, title: restoreBlocked))
    }
    if let activity = snapshot.activity, snapshot.installing.isEmpty {
        messages.append(.init(id: "activity", kind: .info, title: pluginTileMessage(activity)))
    }
    for change in snapshot.pending {
        switch change.kind {
        case .pluginInstall, .pluginToggle, .pluginRemove:
            messages.append(.init(id: change.id.uuidString, kind: change.conflict == nil ? .warning : .error,
                                  title: pluginTileMessage(change.summary),
                                  detail: change.conflict.map(pluginTileMessage) ??
                                    (snapshot.stopped ? "This change is queued." : "This change waits for the next restart.")))
        default: break
        }
    }
    let rows: [PluginsTiles.Row] = (snapshot.supportsPlugins ? snapshot.plugins : []).map { plugin in
        let record = snapshot.records[plugin.key] ?? PluginRecord()
        var actionName = plugin.name
        if names[plugin.key, default: []].count > 1 {
            actionName = "\(plugin.name) (\(plugin.fileName))"
            while !usedNames.insert(actionName.lowercased()).inserted {
                actionName += " (\(plugin.fileName))"
            }
        }
        let pending = snapshot.pending.filter { change in
            if case let .pluginInstall(name, _, _, replaces, _) = change.kind {
                return replaces == plugin.fileName || (replaces == nil && name.lowercased() == plugin.key)
            }
            return change.target == "file:\(plugin.fileName)"
        }
        let queued = snapshot.queued.contains(plugin.id)
        let installing = snapshot.installing.contains(plugin.id)
        let offer = record.policy == .pinned ? nil : record.available
        let refused = offer.flatMap { UpdateAll.blocker(plugin: plugin, offer: $0, plugins: snapshot.plugins) }
        let updateBlocked = refused ?? (offer?.downloadURL == nil ? "This update must be downloaded from its source." :
            installing ? "This update is being installed." :
            queued ? "This update is queued for installation." :
            updateAllBlocked ?? snapshot.activity.map { "Wait for the current server activity to finish. \(pluginTileMessage($0))" })
        let problem = problems[plugin.fileName].map(pluginTileMessage)
        let failure = snapshot.failures[plugin.id].map(pluginTileMessage)
        let conflict = pending.compactMap(\.conflict).first.map(pluginTileMessage)
        let state: String
        if installing { state = "Installing update" }
        else if queued { state = "Update queued" }
        else if failure != nil { state = "Update failed" }
        else if conflict != nil { state = "Change blocked" }
        else if pending.contains(where: { if case .pluginRemove = $0.kind { return true }; return false }) { state = "Removal pending" }
        else if !pending.isEmpty { state = snapshot.stopped ? "Change queued" : "Waiting for restart" }
        else if problem != nil { state = "Problem" }
        else if record.policy == .pinned { state = "Kept at this version" }
        else if refused != nil { state = "Update can't install" }
        else if offer != nil { state = "Update available" }
        else if record.lastError != nil { state = "Check failed" }
        else if record.note != nil && record.lastCheck != nil { state = "See details" }
        else if record.lastCheck != nil && record.source.isSet { state = "Up to date" }
        else { state = record.source.isSet ? "Not checked yet" : "No source" }

        func note(_ key: String, _ kind: PluginsTiles.Message.Kind, _ title: String, _ detail: String?) {
            messages.append(.init(id: "\(plugin.id):\(key)", kind: kind, title: title, detail: detail.map(pluginTileMessage)))
        }
        if let problem { note("problem", .warning, "Problem with plugin \(actionName)", problem) }
        if let failure { note("failure", .error, "Update failed for plugin \(actionName)", failure) }
        if let error = record.lastError { note("check", .error, "Update check failed for plugin \(actionName)", error) }
        if let sourceNote = record.note, record.lastCheck != nil {
            note("source", .info, "Source note for plugin \(actionName)", sourceNote)
        }
        if installing { note("installing", .info, "Installing update for plugin \(actionName)", nil) }
        if offer != nil, let updateBlocked { note("update", .warning, "Update for plugin \(actionName)", updateBlocked) }
        if let offer, [.unknown, .incompatible].contains(offer.compatibility.verdict) {
            note("compatibility", .warning, offer.compatibility.verdict == .unknown
                 ? "Compatibility is unknown for plugin \(actionName)" : "Incompatible update for plugin \(actionName)", offer.compatibility.reason)
        }
        return .init(plugin: plugin, record: record, actionName: actionName, state: state,
                     checked: record.lastCheck.map { backupRelativeTime($0, now: now) }, problem: problem,
                     failure: failure, conflict: conflict, offer: offer,
                     updateBlocked: offer == nil ? nil : updateBlocked.map(pluginTileMessage),
                     updateRefused: refused != nil, installing: installing)
    }
    let count = rows.filter { $0.offer != nil }.count
    let allChecked = !rows.isEmpty && rows.allSatisfy { $0.state == "Up to date" || $0.record.policy == .pinned }
    return .init(installedCount: snapshot.supportsPlugins ? rows.count : nil, updateCount: count > 0 || allChecked ? count : nil,
                 rows: rows, messages: messages, checkBlocked: checkBlocked, restoreBlocked: restoreBlocked, trialBlocked: trialBlocked,
                 updateAllBlocked: updateAllBlocked)
}
