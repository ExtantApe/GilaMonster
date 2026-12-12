import Foundation

package struct PlayersTileSnapshot {
    package var running: Bool
    package var online: Set<String>
    package var secondsOnline: [String: TimeInterval]
    package var allowed: [AllowlistEntry]
    package var typed: String

    package init(running: Bool, online: Set<String>, secondsOnline: [String: TimeInterval],
                 allowed: [AllowlistEntry], typed: String) {
        self.running = running
        self.online = online
        self.secondsOnline = secondsOnline
        self.allowed = allowed
        self.typed = typed
    }
}

package struct PlayersTiles {
    package struct OnlineRow: Equatable {
        package let name: String
        package let minutes: Int?

        package init(name: String, minutes: Int?) {
            self.name = name
            self.minutes = minutes
        }

        package var duration: String? {
            switch minutes {
            case nil: nil
            case 0: "on for less than a minute"
            case 1: "on for 1 minute"
            case let count?: "on for \(count) minutes"
            }
        }

        package var spokenLabel: String {
            duration.map { "\(name), \($0)" } ?? "\(name), online"
        }
    }

    package let online: [OnlineRow]
    package let allowed: [AllowlistEntry]
    package let nameToAdd: String?
    package let alreadyAllowed: Bool
    package let invalidName: Bool
}

package func playersTiles(_ snapshot: PlayersTileSnapshot) -> PlayersTiles {
    let typed = snapshot.typed.trimmingCharacters(in: .whitespaces)
    let duplicate = snapshot.allowed.contains { $0.name.lowercased() == typed.lowercased() }
    let valid = AccountLookup.isValidName(typed)
    let ordered = snapshot.running ? snapshot.online.sorted { $0.localizedStandardCompare($1) == .orderedAscending } : []
    let online = ordered.map { name in
        let minutes = snapshot.secondsOnline[name].flatMap {
            Int(exactly: (max(0, $0) / 60).rounded(.down))
        }
        return PlayersTiles.OnlineRow(name: name, minutes: minutes)
    }
    return PlayersTiles(online: online, allowed: snapshot.allowed,
                        nameToAdd: valid && !duplicate ? typed : nil,
                        alreadyAllowed: duplicate, invalidName: !typed.isEmpty && !valid)
}

package enum PlayerTileActions {
    package static func removeEnabled(_ state: ServerState) -> Bool {
        !state.isLive || state == .running
    }

    package static func canRemove(_ state: ServerState, confirmed: Bool) -> Bool {
        confirmed && removeEnabled(state)
    }

    package static func lookupTitle(looking: Bool) -> String {
        looking ? "Looking up player…" : "Look up player"
    }

    package static func addTitle(name: String, working: Bool, warnings: [String]) -> String {
        if working { return "Adding player" }
        if warnings.isEmpty { return "Add player \(name)" }
        return "Add anyway \(name). \(warnings.joined(separator: " "))"
    }
}

extension ServerController {
    package func playerSecondsOnline(at now: Date) -> [String: TimeInterval] {
        guard state == .running, let startedAt else { return [:] }
        var names = players
        var seconds: [String: TimeInterval] = [:]
        for session in playerHistory where session.start >= startedAt && session.start <= now {
            guard names.remove(session.name) != nil, session.end == nil else { continue }
            let elapsed = now.timeIntervalSince(session.start)
            seconds[session.name] = elapsed
            if names.isEmpty { break }
        }
        return seconds
    }
}
