import Foundation

/// Which extensions Pathem may connect to, and when it stops connecting to one that keeps failing.
///
/// First-party extensions (the Pathem bundle prefix) connect by default, but the bundle id is only
/// a filter: before any request or file leaves, the connected peer's signature is checked against
/// a team requirement (`PeerCodeSigning`). Anything else stays off until the user approves it.
/// Containment: repeated failed exchanges, XPC interruptions, or a host crash while an exchange
/// was in flight disable that extension in Pathem's own settings, with a reason shown to the user.
public final class ExtensionPolicy: @unchecked Sendable {
    public enum Decision: Equatable, Sendable {
        case connect(requirement: String?)
        case needsApproval
        case disabled(reason: String)
    }

    public static let teamID = "K466Z7J2AS"
    public static let firstPartyPrefix = "com.scarcrux.pathem."
    static let firstPartyRequirement =
        "anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""
    public static let defaultThreshold = 3
    public static let containmentChanged = Notification.Name("PathemExtensionContainmentChanged")

    public static let shared: ExtensionPolicy = {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if environment["PATHEM_EXTENSIONKIT_TRANSPORT_TEST"] == "third-party",
            let suite = environment["PATHEM_EXTENSIONKIT_THIRD_PARTY_SUITE"],
            suite.hasPrefix("pathem-third-party-"),
            let defaults = UserDefaults(suiteName: suite)
        {
            return ExtensionPolicy(defaults: defaults)
        }
        if environment["PATHEM_EXTENSIONKIT_TRANSPORT_TEST"] == "containment",
            let suite = environment["PATHEM_EXTENSIONKIT_CONTAINMENT_SUITE"],
            suite.hasPrefix("pathem-containment-"),
            let defaults = UserDefaults(suiteName: suite)
        {
            return ExtensionPolicy(
                defaults: defaults,
                threshold: environment["PATHEM_EXTENSIONKIT_CONTAINMENT_INJECT"] == "ignore-limit"
                    ? Int.max : defaultThreshold)
        }
        #endif
        let policy = ExtensionPolicy(defaults: .standard)
        policy.recoverInterruptedAttempts()
        return policy
    }()

    private enum Key {
        static let approved = "pathem.extensions.approvedThirdPartyTeams"
        static let disabled = "pathem.extensions.disabledReasons"
        static let failures = "pathem.extensions.failureCounts"
        static let inFlight = "pathem.extensions.inFlight"
    }

    private let defaults: UserDefaults
    private let threshold: Int
    private let lock = NSLock()
    private var active: [String: Int] = [:]

    public init(defaults: UserDefaults, threshold: Int = ExtensionPolicy.defaultThreshold) {
        self.defaults = defaults
        self.threshold = max(1, threshold)
    }

    /// The signature requirement a connected peer must satisfy, or nil for third parties.
    public static func requirement(for bundleID: String) -> String? {
        if bundleID == ExtensionKitHost.fileToolsID { return ExtensionKitHost.fileToolsRequirement }
        return bundleID.hasPrefix(firstPartyPrefix) && bundleID.count > firstPartyPrefix.count
            ? firstPartyRequirement : nil
    }

    public func decide(_ bundleID: String) -> Decision {
        lock.lock()
        defer { lock.unlock() }
        if let reason = disabledReasons()[bundleID] { return .disabled(reason: reason) }
        if let requirement = Self.requirement(for: bundleID) {
            return .connect(requirement: requirement)
        }
        guard let team = approvedTeams()[bundleID],
            let pin = PeerCodeSigning.thirdPartyRequirement(bundleID: bundleID, teamID: team)
        else { return .needsApproval }
        return .connect(requirement: pin)
    }

    public func approve(_ bundleID: String, signingTeam: String) {
        guard Self.requirement(for: bundleID) == nil,
            PeerCodeSigning.thirdPartyRequirement(bundleID: bundleID, teamID: signingTeam) != nil
        else { return }
        lock.lock()
        defer { lock.unlock() }
        var teams = approvedTeams()
        teams[bundleID] = signingTeam
        defaults.set(teams, forKey: Key.approved)
    }

    public func revoke(_ bundleID: String) {
        lock.lock()
        defer { lock.unlock() }
        var teams = approvedTeams()
        teams[bundleID] = nil
        defaults.set(teams, forKey: Key.approved)
    }

    /// Clears containment so the user can try an extension again.
    public func reenable(_ bundleID: String) {
        lock.lock()
        var reasons = disabledReasons()
        reasons[bundleID] = nil
        defaults.set(reasons, forKey: Key.disabled)
        var counts = failureCounts()
        counts[bundleID] = nil
        defaults.set(counts, forKey: Key.failures)
        lock.unlock()
        NotificationCenter.default.post(name: Self.containmentChanged, object: nil)
    }

    // MARK: Containment

    /// Runs one extension exchange. A contained extension is never launched again.
    public func guarded<T>(
        _ bundleID: String, _ body: () async throws -> T
    ) async throws -> T {
        if case .disabled(let reason) = decideContainment(bundleID) {
            throw ExtensionKitHost.HostError.disabledByContainment(reason)
        }
        beginAttempt(bundleID)
        do {
            let value = try await body()
            endAttempt(bundleID)
            recordSuccess(bundleID)
            return value
        } catch is CancellationError {
            endAttempt(bundleID)
            throw CancellationError()
        } catch {
            endAttempt(bundleID)
            recordFailure(bundleID, because: String(describing: error))
            throw error
        }
    }

    /// Marks an exchange as started. If the host dies before `endAttempt`, the next launch counts
    /// it as a crash.
    public func beginAttempt(_ bundleID: String) {
        lock.lock()
        defer { lock.unlock() }
        active[bundleID, default: 0] += 1
        defaults.set(Array(Set(inFlightIDs()).union([bundleID])).sorted(), forKey: Key.inFlight)
    }

    public func endAttempt(_ bundleID: String) {
        lock.lock()
        defer { lock.unlock() }
        let remaining = max(0, (active[bundleID] ?? 0) - 1)
        active[bundleID] = remaining == 0 ? nil : remaining
        if remaining == 0 {
            defaults.set(
                Array(Set(inFlightIDs()).subtracting([bundleID])).sorted(), forKey: Key.inFlight)
        }
    }

    /// Call once at launch: an exchange that never ended means Pathem itself crashed inside it.
    public func recoverInterruptedAttempts() {
        lock.lock()
        let stale = inFlightIDs().filter { active[$0] == nil }
        defaults.set(active.keys.sorted(), forKey: Key.inFlight)
        lock.unlock()
        for id in stale { recordFailure(id, because: "Pathem crashed during an exchange") }
    }

    public func recordSuccess(_ bundleID: String) {
        lock.lock()
        defer { lock.unlock() }
        var counts = failureCounts()
        guard counts[bundleID] != nil else { return }
        counts[bundleID] = nil
        defaults.set(counts, forKey: Key.failures)
    }

    /// Counts a failed exchange, XPC interruption, or invalidation. Returns true if this disabled it.
    @discardableResult
    public func recordFailure(_ bundleID: String, because detail: String) -> Bool {
        lock.lock()
        var counts = failureCounts()
        let count = (counts[bundleID] ?? 0) + 1
        counts[bundleID] = count
        defaults.set(counts, forKey: Key.failures)
        var reasons = disabledReasons()
        guard count >= threshold, reasons[bundleID] == nil else {
            lock.unlock()
            return false
        }
        let kind = detail.contains("crashed") ? "crash" : "failure"
        reasons[bundleID] =
            "Turned off after \(count) repeated \(kind)s. Last problem: \(detail)"
        defaults.set(reasons, forKey: Key.disabled)
        lock.unlock()
        NotificationCenter.default.post(name: Self.containmentChanged, object: nil)
        return true
    }

    public func disabledReason(_ bundleID: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return disabledReasons()[bundleID]
    }

    private func decideContainment(_ bundleID: String) -> Decision {
        lock.lock()
        defer { lock.unlock() }
        if let reason = disabledReasons()[bundleID] { return .disabled(reason: reason) }
        return .connect(requirement: nil)
    }

    private func approvedTeams() -> [String: String] {
        defaults.dictionary(forKey: Key.approved) as? [String: String] ?? [:]
    }
    private func disabledReasons() -> [String: String] {
        defaults.dictionary(forKey: Key.disabled) as? [String: String] ?? [:]
    }
    private func failureCounts() -> [String: Int] {
        defaults.dictionary(forKey: Key.failures) as? [String: Int] ?? [:]
    }
    private func inFlightIDs() -> [String] { defaults.stringArray(forKey: Key.inFlight) ?? [] }
}
