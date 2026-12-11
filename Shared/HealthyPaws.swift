import AppKit
import GuardDogKit

/// GuardDog's side of working with HealthyPaws, PuggleSoft's malware scanner, as GuardDog's app and its helper both need
/// it: whether the two work together (kept where both read it), telling HealthyPaws so, and the menu item that has it
/// check a program.
///
/// There's one answer for the pair, given in either app and passed to the other, so turning it off in one turns it off in
/// both.
@MainActor
enum HealthyPaws {
    /// Posted (with no details: the sandbox drops them) when the answer changes, so the app and the helper read it again.
    static let consentChanged = Notification.Name("com.pugglesoft.GuardDog.HealthyPawsChanged")
    /// Posted by GuardDog's app as it opens, for the helper, which runs all the time, to look for HealthyPaws again.
    static let appOpened = Notification.Name("com.pugglesoft.GuardDog.Opened")
    private static let consentKey = "HealthyPawsConsent"

    static var consent: LinkConsent {
        HelperPreferences.sharedDefaults.data(forKey: consentKey)
            .flatMap { PuggleLink.decode(LinkConsent.self, from: $0) } ?? LinkConsent()
    }

    /// Whether someone has said the two should work together.
    static var isOn: Bool { consent.isOn == true }

    static func keep(_ consent: LinkConsent) {
        var kept = consent
        kept.isAsking = false
        guard kept != self.consent else { return }
        HelperPreferences.sharedDefaults.set(PuggleLink.encode(kept), forKey: consentKey)
        DistributedNotificationCenter.default().postNotificationName(consentChanged, object: nil, userInfo: nil,
                                                                     deliverImmediately: true)
    }

    static var appURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: PuggleLink.healthyPawsApp) }

    static var isInstalled: Bool { appURL != nil }

    /// The team that signed this copy of GuardDog, which HealthyPaws must be signed by too.
    static var team: String { CodeIdentityResolver.ownTeamID ?? PuggleLink.team }

    /// Sample runs never reach the person's real HealthyPaws.
    private static var isSample: Bool { HelperPreferences.sampleDefaults != nil }

    /// GuardDog has been opened: the helper looks for HealthyPaws, so one installed since it started is asked about
    /// without anything being reinstalled.
    static func announceOpening() {
        guard !isSample else { return }
        DistributedNotificationCenter.default().postNotificationName(appOpened, object: nil, userInfo: nil,
                                                                     deliverImmediately: true)
    }

    /// Tells HealthyPaws where GuardDog stands, takes HealthyPaws' answer if that's the later one, and returns what it
    /// said; nil when it said nothing: it isn't installed, or is a version that can't work with GuardDog.
    @discardableResult
    static func sync(isAsking: Bool = false) async -> LinkConsent? {
        guard isInstalled else { return nil }
        // A sample run acts as though HealthyPaws agreed with it.
        guard !isSample else { return consent }
        var mine = consent
        mine.isAsking = isAsking
        guard let theirs = try? await HealthyPawsClient(team: team).consent(mine, caller: .guardDog) else { return nil }
        keep(consent.merged(with: theirs))
        return theirs
    }

    /// The person's own answer, which HealthyPaws is told.
    static func answer(_ on: Bool) async {
        keep(LinkConsent(isOn: on, date: Date()))
        await sync()
    }

    /// Of these programs, those HealthyPaws can be asked to check: the ones whose file GuardDog knows, each app once.
    static func checkable(_ identities: [ProcessIdentity]) -> [ProcessIdentity] {
        var seen = Set<String>()
        return identities.filter { !$0.path.isEmpty && seen.insert($0.checkPath).inserted }
    }

    /// "Scan with HealthyPaws", for a menu about these programs; nil unless the two work together and one of them can be
    /// checked.
    static func menuItem(for identities: [ProcessIdentity]) -> NSMenuItem? {
        let programs = checkable(identities)
        guard isOn, !programs.isEmpty else { return nil }
        return closureMenuItem(scanTitle) { HealthyPawsPanel.check(programs) }
    }

    static let scanTitle = "Scan with HealthyPaws"
}
