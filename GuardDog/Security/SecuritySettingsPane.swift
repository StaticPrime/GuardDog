import AppKit
import GuardDogKit
import SwiftUI

/// Settings ▸ Security: which changes need an administrator, whether names an app gives only in its connection may
/// allow it, whether people see each other's connections, and the `guarddog` command.
struct SecuritySettingsPane: View {
    let app: AppModel
    private var settings: FilterSettingsBindings { FilterSettingsBindings(app: app) }
    private var security: SecuritySettings { app.state.settings.security }

    var body: some View {
        Form {
            Section {
                Toggle("Changing rules", isOn: settings[\.security.locksRules])
                Toggle("Changing rules for everyone", isOn: settings[\.security.locksGlobalRules])
                    .disabled(security.locksRules)
                    .help("Rules about everyone’s programs or macOS’s, groups, blocklists and profiles. Each person can still change the rules about their own programs.")
                Toggle("Switching the mode, the filter or the profile", isOn: settings[\.security.locksSwitching])
                Toggle("Changing other settings", isOn: settings[\.security.locksSettings])
                if security.isLocking {
                    LabeledContent("Status") {
                        TimelineView(.periodic(from: .now, by: 5)) { context in
                            HStack(spacing: 8) {
                                Text(statusText(at: context.date))
                                    .foregroundStyle(app.state.unlockedUntil.map { $0 > context.date } ?? false ? Theme.accentText : .secondary)
                                if app.state.unlockedUntil.map({ $0 > context.date && $0 != .distantFuture }) ?? false {
                                    Button("Lock Now") { Task { await app.state.lockNow() } }
                                } else if app.state.unlockedUntil == nil || app.state.unlockedUntil! <= context.date {
                                    Button("Unlock…") { app.actions.run("GuardDog couldn’t be unlocked.") { try await app.state.unlock() } }
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("Require an Administrator For")
            } footer: {
                Text("What’s checked asks for an administrator’s name and password, in GuardDog, GuardDog Helper and the guarddog command alike. Once given, changes go through until five minutes after the last one. “Rules for everyone” are the ones not about one person’s own programs: with only those locked, each person can still make and change rules for themselves. Changing this page always needs an administrator, so no one can turn the lock off without one.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Verify server names", isOn: settings[\.security.verifiesServerNames])
            } header: {
                Text("Server Names")
            } footer: {
                Text("Some connections name their server only in their first bytes (the name a secure connection asks for, or a web request’s Host), which the app writes itself. With this on, when no DNS lookup gave the address for that name, rules for the name can deny the connection but not allow it, so a program can’t get through by claiming a name you allowed.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Allow GUI scripting of alerts", isOn: settings[\.security.allowsGUIScripting])
            } header: {
                Text("Connection Alerts")
            } footer: {
                Text("Alerts take only your own keyboard, mouse and trackpad, and VoiceOver and Switch Control, so a program can’t click Allow for you. Turn this on if you answer alerts with a script, Voice Control or remote control.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Hide other users’ connections", isOn: settings[\.security.hidesOtherUsers])
            } header: {
                Text("Other Users")
            } footer: {
                Text("For a Mac several people use: each person sees only their own programs’ connections and those macOS makes for itself, in the list, the log and the map. The traffic chart still counts everyone’s traffic. sudo guarddog sees everyone’s.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Allow the guarddog command", isOn: settings[\.security.allowsCommandLine])
                VStack(alignment: .leading, spacing: 6) {
                    Text("To use it in Terminal, run this there once:")
                    HStack(alignment: .top, spacing: 8) {
                        Text(Self.installCommand)
                            .font(.code(11))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(Self.installCommand, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .help("Copy the command")
                        .accessibilityLabel("Copy the install command")
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.hover))
                }
            } header: {
                Text("Command Line")
            } footer: {
                Text("guarddog does in Terminal what GuardDog does in its windows: it shows the status, connections, traffic, the log and DNS, and changes the mode, rules, alerts, profiles, blocklists and every setting. guarddog help lists its commands, and --json writes JSON for scripts. GuardDog can’t put it where Terminal finds it by itself, hence the command. With this off, guarddog works only with sudo.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .disabled(!app.state.isLoaded)
        .task { await app.state.refreshAccess() }
    }

    private func statusText(at now: Date) -> String {
        guard let until = app.state.unlockedUntil, until > now else { return "Locked" }
        if until == .distantFuture { return "Unlocked: GuardDog runs as root" }
        return "Unlocked until \(until.formatted(date: .omitted, time: .shortened))"
    }

    /// Where the command is, inside GuardDog.
    static var toolPath: String { Bundle.main.bundleURL.appending(path: "Contents/Helpers/guarddog").path }

    /// What links the command where Terminal finds it (/usr/local/bin, which may not exist yet on a new Mac).
    static var installCommand: String {
        let path = toolPath.contains(" ") ? "'\(toolPath)'" : toolPath
        return "sudo mkdir -p /usr/local/bin && sudo ln -sf \(path) /usr/local/bin/guarddog"
    }
}
