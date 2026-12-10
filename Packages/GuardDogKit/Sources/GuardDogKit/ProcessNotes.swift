import Foundation

/// One plain sentence about a program of Apple’s: what it is and why it goes online, for connection alerts and the
/// inspector. The notes are compiled in; nothing is looked up.
///
/// A note goes only to the program it describes. Anyone can name a program “curl” or “mDNSResponder”, so a note needs
/// Apple’s signature as well: programs at fixed places on the system volume, which only macOS can write to, are known by
/// their path; Apple’s apps, helpers and services, which move between macOS versions, by the identifier Apple signed
/// them with. Apple’s apps from the App Store are signed as App Store apps, so they need Apple’s team for that app too.
///
/// The tables are written as dictionary literals. They’re `KeyValuePairs` so that a key entered twice is caught by the
/// tests rather than stopping the app the first time a note is asked for.
public enum ProcessNotes {
    /// One sentence about a program, when GuardDog knows it.
    public static func note(for identity: ProcessIdentity) -> String? {
        switch identity.signer {
        case .apple:
            if let note = pathNotes[identity.path] { return note }
            guard let signingID = identity.signingID else { return nil }
            return signingIDNotes[signingID]
        case .appStore:
            guard let signingID = identity.signingID, let app = appStoreNotes[signingID], identity.teamID == app.team else { return nil }
            return app.note
        case .developerID, .development, .adHoc, .unsigned, .invalid, .unchecked:
            return nil
        }
    }

    /// How many programs GuardDog has a note for.
    public static var count: Int { pathNotes.count + signingIDNotes.count + appStoreNotes.count }

    /// Whether a program is one macOS updates itself with: denying it can stop an update from downloading or
    /// installing, which GuardDog points out when it happens. Apple's signature is needed, as for the notes.
    public static func isMacOSUpdater(_ identity: ProcessIdentity) -> Bool {
        guard identity.signer == .apple else { return false }
        if updaterPaths.contains(identity.path) { return true }
        return identity.signingID.map(updaterSigningIDs.contains) ?? false
    }

    private static let updaterPaths: Set<String> = ["/usr/sbin/softwareupdate"]
    private static let updaterSigningIDs: Set<String> = [
        "com.apple.softwareupdated", "com.apple.SoftwareUpdate", "com.apple.MobileSoftwareUpdate.UpdateBrainService",
        "com.apple.osinstallersetupd", "com.apple.installd", "com.apple.SoftwareUpdateNotificationManager",
    ]

    private static let pathNotes = Dictionary(byPath.map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
    private static let signingIDNotes = Dictionary(bySigningID.map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
    private static let appStoreNotes = Dictionary(byAppStoreApp.map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })

    // MARK: The notes

    /// Programs at fixed paths on the system volume, by executable path: the command-line tools, and the services in
    /// /usr/libexec and /usr/sbin.
    static let byPath: KeyValuePairs<String, String> = [
        // Command-line tools that go wherever they're told
        "/usr/bin/curl": "A command-line tool that transfers data to and from servers; what it reaches depends on the command or script that runs it.",
        "/usr/bin/nscurl": "Fetches web addresses the way Mac apps do, mostly to test a server’s secure connections; what it reaches depends on whoever runs it.",
        "/usr/bin/nc": "Netcat, a command-line tool that opens plain network connections; what it reaches depends on the command or script that runs it.",
        "/usr/bin/ssh": "The SSH client, for signing in to other computers securely; what it reaches depends on the person, script or tool, such as Git, using it.",
        "/usr/bin/scp": "Copies files to and from other computers over SSH; what it reaches depends on the command or script that runs it.",
        "/usr/bin/sftp": "Transfers files to and from servers over SSH; what it reaches depends on the command or script that runs it.",
        "/usr/bin/ssh-keyscan": "Fetches the keys computers use to prove who they are over SSH; what it reaches depends on the command or script that runs it.",
        "/usr/bin/rsync": "Copies and syncs files between folders or computers, often over SSH; what it reaches depends on whoever runs it.",
        "/usr/bin/tftp": "Sends and fetches files with TFTP, a simple method network equipment uses; what it reaches depends on whoever runs it.",
        "/usr/bin/smbutil": "A command-line tool for Windows (SMB) file sharing that looks up and checks file servers; what it reaches depends on whoever runs it.",
        "/usr/bin/ldapsearch": "Searches a directory server, as used at many workplaces and schools; what it reaches depends on the command or script that runs it.",
        "/usr/bin/kinit": "Signs in to Kerberos, used at many workplaces and schools, by asking the network’s Kerberos server for a ticket.",
        "/usr/bin/snmpget": "Asks a network device, such as a printer or router, for status details over SNMP; what it reaches depends on whoever runs it.",
        "/usr/bin/snmpwalk": "Lists a network device’s status details over SNMP, such as a printer’s or router’s; what it reaches depends on whoever runs it.",
        "/usr/bin/whois": "Looks up who registered a domain name or a block of addresses, by asking public registration (WHOIS) servers.",

        // Languages and automation
        "/usr/bin/git": "Apple’s stand-in for Git, which runs Git from Xcode or the Command Line Tools; Git reaches the servers your repositories use.",
        "/usr/bin/python3": "Apple’s stand-in for Python 3, which runs it from Xcode or the Command Line Tools; what it reaches depends on the script being run.",
        "/usr/bin/perl": "Picks a version of Perl and starts it to run a script; what it reaches depends on the script being run.",
        "/usr/bin/ruby": "The Ruby language, which runs scripts and tools written in it; what it reaches depends on the script being run.",
        "/usr/bin/osascript": "Runs AppleScript and JavaScript scripts from the command line; what it reaches depends on the script being run.",
        "/usr/bin/automator": "Runs Automator workflows from the command line; what it reaches depends on the workflow being run.",
        "/usr/bin/shortcuts": "Runs shortcuts from the command line; what it reaches depends on the shortcut, such as a web address one of its actions fetches.",

        // Shells
        "/bin/zsh": "zsh, the Mac’s standard command shell; what it reaches depends on the commands and scripts it runs.",
        "/bin/bash": "The bash command shell; what it reaches depends on the commands and scripts it runs.",
        "/bin/sh": "The basic command shell that many scripts use; what it reaches depends on the commands and scripts it runs.",
        "/bin/dash": "The dash command shell, a small, fast shell for scripts; what it reaches depends on the commands and scripts it runs.",
        "/bin/ksh": "The Korn command shell (ksh); what it reaches depends on the commands and scripts it runs.",
        "/bin/tcsh": "The tcsh command shell; what it reaches depends on the commands and scripts it runs.",
        "/bin/csh": "The C shell (csh); what it reaches depends on the commands and scripts it runs.",

        // Checking the network, names and time
        "/sbin/ping": "Checks whether another computer answers on the network, and how quickly, by sending it small test messages.",
        "/sbin/ping6": "Checks whether another computer answers over IPv6, and how quickly, by sending it small test messages.",
        "/usr/sbin/traceroute": "Shows the path traffic takes to another computer, by sending test messages and timing each step along the way.",
        "/usr/sbin/traceroute6": "Shows the path IPv6 traffic takes to another computer, by sending test messages and timing each step along the way.",
        "/usr/bin/dig": "Looks up a name’s DNS records and shows the answers in detail, asking DNS servers directly rather than through macOS.",
        "/usr/bin/nslookup": "Looks up the addresses for a name, or the name for an address, by asking DNS servers directly.",
        "/usr/bin/host": "Looks up a name’s addresses, or an address’s name, by asking DNS servers directly rather than through macOS.",
        "/usr/bin/networkQuality": "Tests the speed and responsiveness of the internet connection, using Apple’s test servers unless told to use others.",
        "/usr/bin/sntp": "Asks a network time server for the current time, and can set the Mac’s clock to match it.",
        "/usr/sbin/softwareupdate": "The command-line way to check for, download and install macOS updates from Apple.",

        // Sharing this Mac
        "/usr/sbin/sshd": "The Remote Login (SSH) server: while Remote Login is on, it waits for people signing in to this Mac from other computers.",
        "/usr/libexec/sshd-session": "Runs one Remote Login (SSH) session, for someone signed in to this Mac from another computer while Remote Login is on.",
        "/usr/sbin/smbd": "The file-sharing server: it lets other computers open the folders this Mac shares, while File Sharing is on.",
        "/usr/sbin/netbiosd": "Finds and announces computer names for Windows (SMB) file sharing on the local network.",
        "/usr/libexec/InternetSharing": "Shares this Mac’s internet connection with other devices, while Internet Sharing is on.",
        "/usr/libexec/bootpd": "Hands out network addresses to the devices that connect through this Mac, while Internet Sharing is on.",
        "/usr/sbin/sntpd": "A time server, off unless someone turns it on, that lets other computers on the network set their clocks from this Mac.",
        "/System/Library/CoreServices/appleeventsd": "Passes Apple events between apps, and between Macs when Remote Apple Events is on in Sharing settings.",
        "/usr/libexec/AirPlayXPCHelper": "Sends sound and video from this Mac to AirPlay speakers and TVs on your network.",

        // Printing
        "/usr/sbin/cupsd": "The printing system’s scheduler: it hands jobs to printers, and accepts jobs from other computers while Printer Sharing is on.",
        "/usr/libexec/cups/backend/ipp": "Sends print jobs to network printers, and checks on them, for macOS’s printing system.",
        "/usr/libexec/cups/backend/dnssd": "Sends print jobs to printers found with Bonjour on the network, for macOS’s printing system.",
        "/usr/libexec/cups/backend/socket": "Sends print jobs straight to a network printer over a plain connection, for macOS’s printing system.",
        "/usr/libexec/cups/backend/lpd": "Sends print jobs to network printers and print servers the older LPD way, for macOS’s printing system.",
        "/usr/libexec/cups/backend/smb": "Sends print jobs to printers shared from Windows computers (SMB), for macOS’s printing system.",
        "/usr/libexec/cups/backend/snmp": "Looks for printers on the local network by asking devices for their details over SNMP, for macOS’s printing system.",

        // Getting online and staying connected
        "/usr/sbin/mDNSResponder": "macOS’s DNS resolver: it looks names up for every app, and answers Bonjour on the local network.",
        "/usr/libexec/configd": "Sets up the Mac’s network connections, such as getting an address from the router, and keeps network settings up to date.",
        "/usr/libexec/captiveagent": "Checks whether a Wi-Fi network wants you to sign in first, as at hotels and airports, by loading a test page from Apple.",
        "/usr/libexec/wifip2pd": "Sets up the direct Wi-Fi links between Apple devices that AirDrop, AirPlay and other Continuity features use.",
        "/usr/libexec/networkserviceproxy": "Sets up iCloud Private Relay and Apple’s other privacy proxies, downloading their settings and sometimes carrying their traffic.",
        "/usr/libexec/symptomsd": "Watches how the Mac’s network connections are performing, so macOS can tell when the network has problems.",
        "/usr/libexec/nsurlsessiond": "Downloads and uploads in the background for apps and macOS, such as app updates and iCloud transfers.",
        "/usr/libexec/trustd": "Checks the certificates that secure connections for apps and macOS, which can mean asking whether one has been revoked.",
        "/usr/libexec/timed": "Keeps the Mac’s clock right by checking it against network time servers, Apple’s unless you’ve chosen others.",
        "/usr/libexec/locationd": "Works out where the Mac is for Location Services, mostly from nearby Wi-Fi networks, with help from Apple’s location servers.",

        // Your devices nearby
        "/usr/libexec/remoted": "Finds Apple devices connected to the Mac, such as an iPhone, and the services they offer, over a private link to each.",
        "/usr/libexec/rapportd": "Lets your nearby Apple devices find and talk to each other on the local network, for Continuity and similar features.",
        "/usr/libexec/sharingd": "Runs AirDrop, Handoff, Instant Hotspot and connections to shared computers, talking to your nearby devices.",

        // macOS itself: updates, security and setup
        "/usr/libexec/syspolicyd": "Gatekeeper: when you open new software, it checks with Apple whether the software is notarized.",
        "/usr/libexec/mobileassetd": "Downloads parts of macOS from Apple as they’re needed, such as fonts, voices, dictionaries and language data.",
        "/usr/libexec/mdmclient": "Talks to your organization’s device-management (MDM) server when the Mac is managed, and asks Apple whether it should be.",
        "/usr/libexec/mobileactivationd": "Activates the Mac with Apple, as during setup, which features such as Activation Lock rely on.",
        "/usr/libexec/triald": "Downloads settings and data Apple uses to adjust and try out macOS features between updates.",
        "/usr/libexec/tipsd": "Fetches tips about Mac features from Apple, for the Tips app and the tips macOS shows you.",
        "/usr/libexec/swcd": "Learns which apps go with which websites, for links that open in apps and for shared passwords, by fetching the sites’ details.",
        "/usr/libexec/transparencyd": "Checks iMessage’s encryption keys against Apple’s public, verifiable key log, which Contact Key Verification relies on.",
        "/usr/libexec/adprivacyd": "Manages your privacy choices for Apple’s ads, such as turning off personalized ads, and keeps them in step with Apple.",
        "/usr/libexec/AssetCache/AssetCache": "Content Caching: it keeps copies of Apple downloads, such as updates and apps, and hands them to Apple devices on your network.",
        "/System/Library/CoreServices/SubmitDiagInfo": "Sends crash reports and other diagnostics to Apple, if you’ve chosen to share Mac Analytics.",
        "/usr/libexec/rtcreportingd": "Gathers diagnostics about FaceTime and other live calls and sends them to Apple, if you’ve chosen to share analytics.",

        // Your accounts and features
        "/usr/libexec/avconferenced": "Carries the sound and video of FaceTime calls, straight to the other people on the call or through Apple’s relays.",
        "/usr/libexec/gamed": "Game Center’s service: it signs you in and keeps your friends, scores and achievements in step with Apple.",
        "/usr/libexec/findmydeviced": "Runs Find My Mac, so you can see, lock or erase this Mac from your other devices or iCloud.",
        "/usr/libexec/searchpartyd": "Part of Find My: it handles locating your devices and items, such as AirTags, through Apple’s Find My network.",
        "/usr/libexec/remindd": "Keeps your reminders in step with iCloud and other accounts, so they match on all your devices.",
    ]

    /// Apple’s apps, and the services and helpers inside frameworks and app bundles, by signing identifier: their paths
    /// change between macOS versions, and Safari’s comes from a separate, updatable volume.
    static let bySigningID: KeyValuePairs<String, String> = [
        // iCloud, push and messaging
        "com.apple.apsd": "Keeps a connection open to Apple’s push notification service, so apps and macOS get notifications and updates promptly.",
        "com.apple.cloudd": "iCloud’s data service (CloudKit): it syncs data with iCloud for apps and macOS features that store it there.",
        "com.apple.bird": "iCloud Drive’s sync service: it uploads and downloads your files in iCloud Drive, including Desktop and Documents if stored there.",
        "com.apple.syncdefaultsd": "Syncs small amounts of app data and settings through iCloud, so they match on your devices.",
        "com.apple.cloudphotod": "iCloud Photos’ service: it uploads and downloads your photos and videos, and your shared albums.",
        "com.apple.identityservicesd": "Runs the accounts and encryption keys behind iMessage, FaceTime and Continuity, registering this Mac and finding people with Apple.",
        "com.apple.imagent": "Messages’ background service: it sends and receives your messages, through Apple’s servers or your iPhone.",
        "com.apple.imtransferservices.IMTransferAgent": "Uploads and downloads the photos, videos and files sent in Messages.",
        "com.apple.CommCenter": "Lets the Mac make and take phone calls, through your iPhone or your carrier’s Wi-Fi Calling.",

        // Your Apple Account and family
        "com.apple.akd": "Signs you in to your Apple Account and handles two-factor authentication, talking to Apple’s servers.",
        "com.apple.accountsd": "Keeps the internet accounts set up on the Mac, checking and renewing their sign-ins with each account’s servers.",
        "com.apple.familycircled": "Looks after Family Sharing, fetching your family’s members and what they share from Apple.",
        "com.apple.askpermissiond": "Sends and answers Ask to Buy requests in Family Sharing, so a parent can approve a child’s purchases.",
        "com.apple.ScreenTimeAgent": "Runs Screen Time, keeping its reports and limits in step across your devices and family through iCloud.",

        // Siri, search and Apple Intelligence
        "com.apple.assistantd": "Siri’s background service: it takes your requests to Apple’s Siri servers and brings back the answers.",
        "com.apple.parsecd": "Fetches suggestions from Apple for Spotlight, Safari and Look Up, and results for #images and News searches.",
        "com.apple.mediaanalysisd": "Analyzes photos and videos on the Mac, and asks Apple’s servers when you use Visual Look Up or Enhanced Visual Search.",
        "com.apple.privatecloudcomputed": "Sends Apple Intelligence requests that need more than the Mac can do to Apple’s Private Cloud Compute, encrypted.",

        // The App Store and Apple’s media
        "com.apple.appstoreagent": "The App Store’s background service: it downloads, installs and updates apps from the App Store.",
        "com.apple.commerce": "Handles App Store purchases and your App Store account, talking to Apple’s store servers.",
        "com.apple.storedownloadd": "Downloads apps and app updates from the App Store.",
        "com.apple.amsaccountsd": "Keeps the account you use for the App Store, Apple Music and Apple TV signed in with Apple.",
        "com.apple.itunescloudd": "Keeps your music and video libraries in step with iCloud, for Music and TV features such as Sync Library.",
        "com.apple.AMPDeviceDiscoveryAgent": "Finds iPhones and iPads connected by cable or on the same Wi-Fi network, so Finder can sync them.",

        // News, weather, maps and your data
        "com.apple.newsd": "Fetches stories in the background for Apple News, its widgets and its notifications.",
        "com.apple.weatherd": "Fetches forecasts in the background for the Weather app, its widgets and anywhere else macOS shows the weather.",
        "com.apple.geod": "Downloads maps, places and directions for Maps and the other apps and widgets that show maps.",
        "com.apple.AddressBookSourceSync": "Keeps your contacts in step with iCloud, Exchange and other contact servers.",
        "com.apple.CalendarAgent": "Keeps your calendars in step with iCloud, Exchange and other calendar servers, for Calendar and other apps.",
        "com.apple.dataaccess.dataaccessd": "Syncs your calendars with the calendar servers your accounts use, for Calendar and other apps.",
        "com.apple.homed": "Runs HomeKit for the Home app: it talks to your accessories on the local network and keeps your home in step with iCloud.",
        "com.apple.passd": "Runs Wallet and Apple Pay, updating your cards and passes with Apple and the companies that issue them.",

        // macOS itself
        "com.apple.softwareupdated": "macOS’s update service: it checks Apple’s servers for macOS and security updates, and downloads them.",
        "com.apple.accessibility.axassetsd": "Downloads accessibility extras when they’re needed, such as voices for VoiceOver and Spoken Content.",
        "com.apple.webprivacyd": "Downloads updated lists for the protections against web tracking in Safari and other apps.",
        "com.apple.AssetCacheLocatorService": "Looks for a content cache on your network, so Apple downloads can come from it rather than the internet.",
        "com.apple.backupd": "Time Machine’s backup service: it backs up to the disk you choose, including disks on a file server or Time Capsule.",
        "com.apple.CaptiveNetworkAssistant": "Shows a Wi-Fi network’s sign-in page, as at hotels and airports, so you can get online.",
        "com.apple.controlcenter": "Runs Control Center and menu bar items; it’s also the AirPlay Receiver that lets your other devices play to this Mac.",
        "com.apple.screensharing.daemon": "The Screen Sharing server: it lets someone see and control this Mac from another computer, while Screen Sharing is on.",
        "com.apple.RemoteDesktopAgent": "Remote Management’s agent: while it’s on, it lets an administrator watch, control and manage this Mac from another computer.",

        // Safari and WebKit
        "com.apple.Safari": "Apple’s web browser: it connects to the websites you visit, mostly through WebKit’s networking process.",
        "com.apple.WebKit.Networking": "WebKit’s networking process: it loads web pages and everything on them for Safari, Mail and other apps that show web content.",
        "com.apple.WebKit.WebContent": "Shows a web page for Safari or another app; the page’s network traffic goes through WebKit’s networking process.",
        "com.apple.Safari.SafeBrowsing": "Safari’s Safe Browsing service: it downloads lists of fraudulent and harmful sites, so Safari can warn you before you open one.",
        "com.apple.SafariBookmarksSyncAgent": "Keeps Safari’s bookmarks and Reading List in step through iCloud.",

        // Apple’s apps
        "com.apple.mail": "Apple’s email app: it connects to your accounts’ mail servers to send and receive mail, and loads images in messages.",
        "com.apple.MobileSMS": "Apple’s app for iMessage and text messages, which it sends and receives through macOS’s messaging services.",
        "com.apple.FaceTime": "Apple’s app for audio and video calls, which travel through macOS’s calling services and Apple’s servers.",
        "com.apple.Music": "Apple’s music app: it streams Apple Music and radio, downloads music and keeps your library in step with iCloud.",
        "com.apple.TV": "Apple’s app for TV shows and films: it streams and downloads what you watch, rent or buy, and loads the catalog.",
        "com.apple.podcasts": "Apple’s podcast app: it loads the Apple Podcasts catalog, and streams and downloads episodes from podcasters’ servers.",
        "com.apple.news": "Apple’s news app: it loads stories from Apple News and the publications in it.",
        "com.apple.iBooksX": "Apple’s app for books and audiobooks: it loads the Book Store, downloads what you get and syncs your library.",
        "com.apple.Maps": "Apple’s maps app: it downloads maps, places, directions and traffic from Apple.",
        "com.apple.weather": "Apple’s weather app: it fetches forecasts and weather maps from Apple’s weather service.",
        "com.apple.stocks": "Apple’s stocks app: it fetches share prices and business news from Apple.",
        "com.apple.AppStore": "The App Store app: it loads the store from Apple, and buys, downloads and updates your apps.",
        "com.apple.systempreferences": "Where you change the Mac’s settings; some settings fetch details from Apple, such as your Apple Account and iCloud.",
        "com.apple.SoftwareUpdate": "Shows available macOS updates and installs them, working with macOS’s update service and Apple’s servers.",
        "com.apple.Notes": "Apple’s notes app: it keeps your notes in step with iCloud and any other accounts that store notes.",
        "com.apple.Photos": "Apple’s photo app, which works with iCloud Photos and shared albums through Apple’s servers.",
        "com.apple.iCal": "Apple’s calendar app; your calendars sync with iCloud and other accounts, mostly through macOS’s calendar service.",
        "com.apple.AddressBook": "Apple’s contacts app; your contacts sync with iCloud and other accounts, mostly through macOS’s contacts service.",
        "com.apple.reminders": "Apple’s reminders app; your lists sync with iCloud and other accounts through macOS’s reminders service.",
        "com.apple.finder": "The Finder, which shows your files and folders, including those on shared computers, file servers and iCloud Drive.",
        "com.apple.findmy": "Apple’s app for locating your devices, items and friends, whose locations come from Apple’s Find My service.",
        "com.apple.Home": "Apple’s app for HomeKit accessories, which it controls through macOS’s HomeKit service, on your network and through iCloud.",
        "com.apple.freeform": "Apple’s whiteboard app: it keeps your boards in step through iCloud, including boards you share with others.",
        "com.apple.Dictionary": "Apple’s dictionary app: it looks words up in dictionaries on the Mac, and in Wikipedia online.",
        "com.apple.ScreenSharing": "Apple’s app for seeing and controlling another computer’s screen; it connects to the computers you choose.",
        "com.apple.ScreenContinuity": "Shows and controls your iPhone from the Mac, connecting to it directly while it’s nearby.",
        "com.apple.MigrateAssistant": "Moves your files, apps and settings from another Mac or a PC, connecting to it over your local network.",
        "com.apple.airport.airportutility": "Sets up and manages Apple’s AirPort Wi-Fi base stations, finding them on your network.",
        "com.apple.shortcuts": "Apple’s app for building and running shortcuts; what it reaches depends on the shortcut, such as a web address it fetches.",
        "com.apple.Automator": "Apple’s app for building automated workflows; what it reaches depends on the workflow being run.",
        "com.apple.ScriptEditor2": "Apple’s app for writing and running AppleScript and JavaScript scripts; what it reaches depends on the script.",
        "com.apple.Terminal": "Apple’s command-line app; what it reaches depends on the commands and scripts run in it.",

        // Developer tools, from Xcode or the Command Line Tools
        "com.apple.dt.xcodebuild": "Builds Xcode projects from the command line, fetching the Swift packages they need and, when asked, signing certificates from Apple.",
        "com.apple.swift-package": "Swift’s package manager: it downloads the packages a Swift project depends on, from wherever the project says.",
        "com.apple.git": "Git, for working with code repositories: it fetches from and pushes to the servers your repositories use.",
        "com.apple.git-remote-http": "Git’s helper for web addresses: it fetches from and pushes to repositories over HTTPS, for Git commands.",
        "com.apple.python3": "Python 3 from Xcode or the Command Line Tools; what it reaches depends on the script or tool being run.",
        "com.apple.perl5": "The Perl language, which runs scripts written in it; what it reaches depends on the script being run.",
    ]

    /// Apple’s apps from the App Store, by signing identifier, with the team Apple signs that app as: only Apple holds it.
    static let byAppStoreApp: KeyValuePairs<String, (team: String, note: String)> = [
        "com.apple.dt.Xcode": (team: "59GAB85EFG", note: "Apple’s app for building software: it downloads platforms and documentation, fetches Swift packages and talks to Apple’s developer services."),
    ]
}
