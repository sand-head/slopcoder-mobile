// What the app says about repo links: the session banner's offer, the
// Connections rows, and the linked-CI sheet. The banner's and rows' sentences
// are the web's (`RepoLinkBanner.razor`, `RepoLinksRows.razor`); the web has no
// linked-CI view, so that sheet's words are this app's own.
//
// The one rule that matters: only a host that was read and answered `passing`,
// and only a verdict of `passing` over counted hosts that all were, look like a
// pass. "Not mirrored yet", "unavailable" and any word this build doesn't know
// are never shown in the pass tone.

import Foundation

/// How a CI answer is drawn.
public enum LinkedCiTone: String, Sendable, Hashable {
    /// Green: passing, and nothing else.
    case pass
    /// Red: failing.
    case fail
    /// Amber: waiting, incomplete, not mirrored yet, unavailable, unknown.
    case pending
    /// Grey: no CI ran.
    case none
}

public enum RepoLinkWords {
    // MARK: names

    /// A URL without its `https://`, as the web shows it.
    public static func short(_ url: String) -> String {
        url.hasPrefix("https://") ? String(url.dropFirst("https://".count)) : url
    }

    /// "git.sand.town/sand_head/slopcoder-mobile → github.com/sand-head/slopcoder-mobile"
    public static func linkName(_ link: RepoLinkSummary) -> String {
        "\(short(link.codeRepoUrl)) → \(short(link.peerRepoUrl))"
    }

    // MARK: the banner

    /// The offer for one suggestion. `repo` is the session directory it was found
    /// for; nil for a session's only repository or a client session's root.
    public static func offer(_ suggestion: RepoLinkSuggestion, repo: String?) -> String {
        let peer = short(suggestion.peerRepoUrl)
        let of = repo ?? "this repository"
        if suggestion.connectionAvailable {
            return "\(peer) looks like a mirror of \(of)\(bannerSource(suggestion.source)). Link it to see its CI beside this one?"
        }
        // Without a connection to the peer there is nothing to link with: the
        // server's note says which one to add.
        let note = suggestion.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let why = note.isEmpty ? "Connect \(suggestion.peerHost.isEmpty ? "its host" : suggestion.peerHost) under Settings › Connections to link it." : note
        return "\(peer) looks like a mirror of \(of). \(why)"
    }

    static func bannerSource(_ source: RepoLinkSource) -> String {
        switch source {
        case .forgeDeclared: return " (its push mirror)"
        case .gitRemote: return " (a remote of the checkout)"
        default: return ""
        }
    }

    public static func linked(_ suggestion: RepoLinkSuggestion) -> String {
        "Linked \(short(suggestion.peerRepoUrl)). The agent's CI reads now include it; change what counts under Settings › Connections."
    }

    // MARK: Connections rows

    public static let emptyLinks =
        "No linked repositories. When a session's repository has a mirror on another of your git connections "
        + "(a Forgejo push mirror, or another remote of the checkout), the session offers to link it so the "
        + "agent reads CI from both."

    /// "mirror · found as a push mirror · linked 2026-12-02"
    public static func linkMeta(_ link: RepoLinkSummary, in context: TimeContext = .current) -> String {
        var parts = [link.kind.rawValue.isEmpty ? "mirror" : link.kind.rawValue]
        switch link.source {
        case .forgeDeclared: parts.append("found as a push mirror")
        case .gitRemote: parts.append("found as a remote of the checkout")
        case .manual: parts.append("added by hand")
        default: break
        }
        if let at = link.confirmedAt {
            let day = SettingsLogic.day(at, in: context)
            parts.append(day.isEmpty ? "linked" : "linked \(day)")
        }
        return parts.joined(separator: " · ")
    }

    /// The counting choices a link offers, in the web's order and words.
    public static func countOptions(_ link: RepoLinkSummary) -> [(counts: RepoLinkCiCounts, label: String)] {
        RepoLinkCiCounts.allKnown.map { ($0, countsLabel($0, link)) }
    }

    /// "count both hosts", "count github.com only", "count git.sand.town only";
    /// a word this build doesn't know is shown as it came.
    public static func countsLabel(_ counts: RepoLinkCiCounts, _ link: RepoLinkSummary) -> String {
        switch counts {
        case .both: return "count both hosts"
        case .peerOnly: return "count \(link.peerHost) only"
        case .codeHostOnly: return "count \(link.codeHost) only"
        default: return counts.rawValue.isEmpty ? "counting unknown" : "counting \(counts.rawValue)"
        }
    }

    /// Shown under a link while write-back is on.
    public static func writeBackLine(_ link: RepoLinkSummary) -> String {
        "Writes the combined verdict of \(link.peerHost) to \(link.codeHost) as the slopcoder/linked-ci status when the agent reads CI."
    }

    /// Why the switch can't be turned on, in the server's words for refusing it
    /// (`RepoLinkService.UpdateAsync`); nil when it can.
    public static func writeBackUnavailable(_ link: RepoLinkSummary) -> String? {
        link.writeBackAvailable ? nil : "\(link.codeHost) does not take commit statuses, so there is nothing to write back to."
    }

    public static func unlinkQuestion(_ link: RepoLinkSummary) -> String {
        "Unlink \(short(link.peerRepoUrl))? The agent's CI reads of \(short(link.codeRepoUrl)) stop including it."
    }

    public static func unlinked(_ link: RepoLinkSummary) -> String {
        "Unlinked \(short(link.peerRepoUrl)). A session may offer it again."
    }

    public static let linkGone = "That link is gone."

    // MARK: linked CI

    /// "Passing", "Not mirrored yet", …; an unknown word reads as unknown.
    public static func answerTitle(_ answer: LinkedCiAnswer) -> String {
        switch answer {
        case .failing: return "Failing"
        case .waitingForApproval: return "Waiting for approval"
        case .incomplete: return "Incomplete"
        case .passing: return "Passing"
        case .noneRan: return "No CI ran"
        case .notMirrored: return "Not mirrored yet"
        case .unavailable: return "Unavailable"
        case .noCi: return "No CI of its own"
        default: return answer.rawValue.isEmpty ? "Unknown" : "Unknown (\(answer.rawValue))"
        }
    }

    /// Tone by the word alone; pass for `passing` and nothing else.
    public static func tone(_ answer: LinkedCiAnswer) -> LinkedCiTone {
        switch answer {
        case .passing: return .pass
        case .failing: return .fail
        case .noneRan, .noCi: return .none
        default: return .pending
        }
    }

    /// A host's answer as shown: one that wasn't read (not mirrored yet,
    /// unavailable, or a state this build doesn't know) is that, whatever its
    /// `answer` claims.
    public static func hostAnswer(_ host: LinkedCiHost) -> LinkedCiAnswer {
        switch host.state {
        case .read: return host.answer
        case .notMirrored: return .notMirrored
        case .unavailable: return .unavailable
        case .noCi: return .noCi
        default: return LinkedCiAnswer(rawValue: host.state.rawValue)
        }
    }

    public static func hostTone(_ host: LinkedCiHost) -> LinkedCiTone { tone(hostAnswer(host)) }

    /// A host's answer in words; its `detail` (why there is no CI, what was
    /// missing) shows below.
    public static func hostTitle(_ host: LinkedCiHost) -> String { answerTitle(hostAnswer(host)) }

    /// The verdict as shown. The server's precedence already makes a pass
    /// impossible over a counted host that wasn't read; this holds it here too,
    /// so a disagreeing answer reads as incomplete rather than as a pass. A
    /// host with no CI of its own is never counted (the verdict is the peers'),
    /// so it takes no part here even if a server marked it counted.
    public static func shownVerdict(_ status: LinkedCiStatus) -> LinkedCiAnswer {
        guard status.verdict == .passing else { return status.verdict }
        let counted = status.hosts.filter { $0.counted && hostAnswer($0) != .noCi }
        return counted.allSatisfy({ hostAnswer($0) == .passing }) ? .passing : .incomplete
    }

    public static func verdictTone(_ status: LinkedCiStatus) -> LinkedCiTone { tone(shownVerdict(status)) }

    /// The Kubai icon a tone is drawn with: a pass's check is the only check.
    public static func icon(_ tone: LinkedCiTone) -> String {
        switch tone {
        case .pass: return "circle-check"
        case .fail: return "circle-x"
        case .pending: return "circle-alert"
        case .none: return "info"
        }
    }

    /// "Counting github.com" / "Counting git.sand.town and github.com" / "No host is counted".
    public static func countedLine(_ status: LinkedCiStatus) -> String {
        let counted = status.hosts.filter { $0.counted && hostAnswer($0) != .noCi }.map(\.host)
        switch counted.count {
        case 0: return "No host is counted."
        case 1: return "Counting \(counted[0]) only."
        default: return "Counting \(counted.dropLast().joined(separator: ", ")) and \(counted.last!)."
        }
    }

    /// "code host" or "mirror".
    public static func role(_ role: LinkedCiRole) -> String {
        switch role {
        case .codeHost: return "code host"
        case .peer: return "mirror"
        default: return role.rawValue.isEmpty ? "unknown role" : role.rawValue
        }
    }

    /// "read", "not mirrored yet", "unavailable".
    public static func state(_ state: LinkedCiHostState) -> String {
        switch state {
        case .read: return "read"
        case .notMirrored: return "not mirrored yet"
        case .unavailable: return "unavailable"
        case .noCi: return "no CI of its own"
        default: return state.rawValue.isEmpty ? "unknown" : "unknown (\(state.rawValue))"
        }
    }

    /// "mirror · counted · read"
    public static func hostMeta(_ host: LinkedCiHost) -> String {
        // A host with no CI of its own says so in its title; the state would only repeat it.
        let parts = [role(host.role), host.counted ? "counted" : "not counted"]
        return (host.state == .noCi ? parts : parts + [state(host.state)]).joined(separator: " · ")
    }

    /// "#138 ci · push · success"
    public static func runLine(_ run: LinkedCiRun) -> String {
        var head = run.pipeline.isEmpty ? "run \(run.id)" : run.pipeline
        if let number = run.number, !number.isEmpty { head = "#\(number) \(head)" }
        var parts = [head]
        if !run.trigger.isEmpty { parts.append(run.trigger) }
        parts.append(runOutcome(run))
        return parts.joined(separator: " · ")
    }

    public static func runOutcome(_ run: LinkedCiRun) -> String {
        if let result = run.result {
            switch result {
            case .timedOut: return "timed out"
            default: return result.rawValue.isEmpty ? "unknown result" : result.rawValue
            }
        }
        return run.state.rawValue.isEmpty ? "unknown state" : run.state.rawValue
    }

    /// Only a completed run's success is a pass.
    public static func runTone(_ run: LinkedCiRun) -> LinkedCiTone {
        guard let result = run.result else { return .pending }
        switch result {
        case .success: return .pass
        case .failure, .error, .timedOut: return .fail
        case .cancelled, .skipped, .neutral: return .none
        default: return .pending
        }
    }

    /// "lint · success — the app that posted it"
    public static func checkLine(_ check: LinkedCiCheck) -> String {
        var line = "\(check.name) · \(check.state.isEmpty ? "unknown" : check.state)"
        if let description = check.description, !description.isEmpty { line += " — \(description)" }
        return line
    }

    /// "production · success · 2026-12-02 10:00"
    public static func deploymentLine(_ deployment: LinkedDeployment, in context: TimeContext = .current) -> String {
        var parts = [deployment.environment.isEmpty ? "deployment" : deployment.environment]
        if let state = deployment.state, !state.isEmpty { parts.append(state) }
        if let at = deployment.at {
            let stamp = SettingsLogic.stamp(at, in: context)
            if !stamp.isEmpty { parts.append(stamp) }
        }
        return parts.joined(separator: " · ")
    }

    /// "push mirror · last synced 2026-12-02 08:00 · every 8h0m0s · syncs on push"
    public static func mirrorLine(_ mirror: LinkedMirrorInfo, in context: TimeContext = .current) -> String {
        var parts = ["push mirror"]
        if let at = mirror.lastSyncedAt {
            let stamp = SettingsLogic.stamp(at, in: context)
            parts.append(stamp.isEmpty ? "synced" : "last synced \(stamp)")
        } else {
            parts.append("never synced")
        }
        if let interval = mirror.interval, !interval.isEmpty { parts.append("every \(interval)") }
        if mirror.syncOnCommit == true { parts.append("syncs on push") }
        return parts.joined(separator: " · ")
    }

    /// A run's, check's or deployment's link, when it is an absolute http(s) URL; nil otherwise.
    /// The server already nulls anything else; the app opens nothing else either.
    public static func openable(_ url: String?) -> URL? {
        guard let url, let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = parsed.host, !host.isEmpty else { return nil }
        return parsed
    }

    /// "efe5f7dd8190"
    public static func shortSha(_ sha: String) -> String { String(sha.prefix(12)) }
}
