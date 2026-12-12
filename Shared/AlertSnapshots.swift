#if DEBUG
import Foundation
import GuardDogKit

/// Made-up states of the connection alert, for its pictures. They're read only while a snapshot is drawn (`-GDSnapshot`,
/// which always uses the sample traffic), and change only what this run's alert shows:
/// `-GDAlertApp <name>` gives the app another name; `-GDAlertRemote <address or host name>` makes it connect elsewhere
/// (an IPv6 address, say); `-GDAlertIncoming YES` turns it round; `-GDAlertVia YES` has it connect through WebKit;
/// `-GDAlertWaited <minutes>` makes it older; `-GDAlertWaiting <n>` puts more alerts behind it;
/// `-GDAlertWarnings none|codeChanged` sets its warnings; `-GDAlertPolicy YES` gives the app a developer's policy;
/// `-GDAlertSection details|warnings|developer|notes|none` opens a section, `-GDAlertNotes <words>` writes notes;
/// `-GDAlertProfile <name>` turns a profile on; `-GDAlertMinimized YES`, `-GDAlertDenying YES` (asking again before
/// denying), `-GDAlertIgnoredInput YES`, `-GDAlertProblem <words>` and `-GDAlertModifier shift|option` show the rest.
@MainActor
enum AlertSnapshots {
    private static var defaults: UserDefaults { .standard }
    private static var isOn: Bool { defaults.string(forKey: "GDSnapshot") != nil }
    /// When the made-up alert was first seen, the same each time it's made.
    private static let start = Date()
    /// The made-up alerts behind it, the same each time they're made.
    private static var others: [UUID] = []

    /// The alerts to show, the first made up as asked.
    static func alerts(_ alerts: [PendingAlert]) -> [PendingAlert] {
        guard isOn, var first = alerts.first else { return alerts }
        if let name = defaults.string(forKey: "GDAlertApp") {
            first.facts.app = ProcessIdentity(signingID: "com.example.\(name.filter(\.isLetter).lowercased())", teamID: "A1B2C3D4E5",
                                              signer: .developerID, path: "/Applications/\(name).app/Contents/MacOS/\(name)",
                                              cdhash: "5e1f00")
        }
        if let remote = defaults.string(forKey: "GDAlertRemote") {
            if IPAddress(remote) != nil {
                first.facts.remote = NetworkEndpoint(address: remote, port: first.facts.remote?.port ?? 443)
                first.facts.remoteHostname = nil
                first.addresses = [remote]
            } else {
                first.facts.remoteHostname = remote
                first.warnings.removeAll { $0 == .noHostname }
            }
        }
        if defaults.bool(forKey: "GDAlertIncoming") { first.facts.direction = .incoming }
        if defaults.bool(forKey: "GDAlertVia") { first.facts.via = SampleTraffic.webKitNetworking }
        if defaults.double(forKey: "GDAlertWaited") > 0 { first.firstSeen = start.addingTimeInterval(-defaults.double(forKey: "GDAlertWaited") * 60) }
        switch defaults.string(forKey: "GDAlertWarnings") {
        case "none": first.warnings = []
        case "codeChanged": first.warnings = [.codeChanged(previous: first.facts.app), .signature(.adHoc)]
        default: break
        }
        let waiting = defaults.integer(forKey: "GDAlertWaiting")
        while others.count < waiting { others.append(UUID()) }
        let behind = others.prefix(waiting).map { id in
            PendingAlert(id: id, facts: first.facts, firstSeen: start, presenter: first.presenter)
        }
        return [first] + behind + alerts.dropFirst()
    }

    /// The alert's model, as a new alert begins.
    static func setUp(_ model: AlertModel) {
        guard isOn else { return }
        if defaults.bool(forKey: "GDAlertPolicy") || defaults.bool(forKey: "GDAlertDenying") {
            let entry = InternetAccessPolicy.Connection(purpose: "Copies your backups to the cloud as they're made.",
                                                        denyConsequences: "Backups stay on this Mac until it can connect again.")
            model.policy = InternetAccessPolicy(applicationDescription: "Keeps a copy of your files somewhere safe.",
                                                developerName: "Example Software", website: URL(string: "https://www.example.com/sync"),
                                                connections: [entry])
            model.policyEntry = entry
        }
        if defaults.bool(forKey: "GDAlertDenying") { model.confirmingDenial = true }
        switch defaults.string(forKey: "GDAlertSection") {
        case "details": model.section = .details
        case "warnings": model.section = .warnings
        case "developer": model.section = .developer
        case "notes": model.section = .notes
        case "none": model.section = nil
        default: break
        }
        if let notes = defaults.string(forKey: "GDAlertNotes") { model.notes = notes }
        if defaults.bool(forKey: "GDAlertMinimized") { model.isMinimized = true }
        if defaults.bool(forKey: "GDAlertIgnoredInput") { model.ignoredInput = true }
        if let problem = defaults.string(forKey: "GDAlertProblem") { model.problem = problem }
        switch defaults.string(forKey: "GDAlertModifier") {
        case "shift": model.modifiers = .shift
        case "option": model.modifiers = .option
        default: break
        }
        if let name = defaults.string(forKey: "GDAlertProfile"),
           let profile = model.state.library.profiles.first(where: { $0.name == name }) {
            let state = model.state
            Task { try? await state.activateProfile(profile.id) }
        }
    }
}
#endif
