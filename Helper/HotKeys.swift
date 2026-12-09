import AppKit
import Carbon.HIToolbox
import GuardDogKit
import os

/// Keyboard shortcuts that work in every app (Settings ▸ Menu Bar): one opens or closes the panel, one brings up
/// GuardDog's Monitor. They're registered with macOS's hot key service, which works in the sandbox, needs no
/// Accessibility access, and tells GuardDog Helper only that one of its own shortcuts was pressed.
@MainActor
final class GlobalHotKeys {
    enum Action: UInt32, CaseIterable {
        case panel = 1
        case monitor = 2
    }

    /// Called when a shortcut is pressed.
    var onPress: ((Action) -> Void)?
    private var registered: [Action: (key: HotKey, ref: EventHotKeyRef)] = [:]
    private var handler: EventHandlerRef?
    private let log = Logger(subsystem: GuardDogBundles.helperIdentifier, category: "Helper")

    /// "GDhk": whose shortcuts they are.
    private static let signature: OSType = 0x4744_686B

    /// The shortcuts registered now, by what they do.
    var current: [Action: HotKey] { registered.mapValues(\.key) }

    /// Registers the shortcuts given (nil: none for that action), in place of the ones registered before. One that
    /// macOS turns down (another app has it, say) is left out, and logged.
    func set(_ keys: [Action: HotKey?]) {
        for action in Action.allCases {
            let wanted = keys[action] ?? nil
            if registered[action]?.key == wanted { continue }
            if let old = registered.removeValue(forKey: action) { UnregisterEventHotKey(old.ref) }
            guard let wanted, wanted.isValid else { continue }
            installHandler()
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: action.rawValue)
            let status = RegisterEventHotKey(UInt32(wanted.keyCode), wanted.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                registered[action] = (wanted, ref)
            } else {
                log.error("The shortcut \(wanted.title, privacy: .public) couldn’t be registered: \(status)")
            }
        }
    }

    private func installHandler() {
        guard handler == nil else { return }
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), hotKeyPressed, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(),
                                         &handler)
        if status != noErr { log.error("GuardDog Helper couldn’t listen for its shortcuts: \(status)") }
    }

    fileprivate func pressed(_ id: UInt32) {
        guard let action = Action(rawValue: id) else { return }
        onPress?(action)
    }
}

/// macOS's hot key service calls this on the main thread when one of GuardDog Helper's shortcuts is pressed.
private nonisolated func hotKeyPressed(_ call: EventHandlerCallRef?, _ event: EventRef?, _ context: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let context else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                   MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard status == noErr else { return status }
    let hotKeys = Unmanaged<GlobalHotKeys>.fromOpaque(context).takeUnretainedValue()
    let action = id.id
    MainActor.assumeIsolated { hotKeys.pressed(action) }
    return noErr
}
