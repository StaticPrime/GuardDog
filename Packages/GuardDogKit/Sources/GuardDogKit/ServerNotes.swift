import Foundation

/// What a well-known server is, and what denying it does, in a plain sentence or two: for connection alerts and the
/// inspector. The notes are compiled in; nothing is looked up.
///
/// A note is kept under a domain and covers the names under it; the most specific domain that has one wins
/// (`ocsp.apple.com` before `apple.com`). The notes describe what the servers do rather than who runs them: the name
/// itself says that.
public enum ServerNotes {
    public struct Note: Hashable, Sendable {
        /// What the server is for.
        public let about: String
        /// What denying connections to it does, when that's worth saying.
        public let ifDenied: String?
    }

    /// The note for a host name, from the most specific domain GuardDog has one for.
    public static func note(for host: String) -> Note? {
        let host = HostName.normalized(host)
        guard !host.isEmpty else { return nil }
        for suffix in HostName.suffixes(of: host) {
            if let note = notes[String(suffix)] { return note }
        }
        return nil
    }

    /// How many domains GuardDog has a note for.
    public static var count: Int { notes.count }

    private static let notes: [String: Note] = {
        var notes: [String: Note] = [:]
        for (kind, domains) in table {
            for domain in domains where notes[domain] == nil { notes[domain] = kind.note }
        }
        return notes
    }()

    // MARK: The notes

    /// What a group of servers does.
    struct Kind: Hashable, Sendable {
        let about: String
        let ifDenied: String?

        var note: Note { Note(about: about, ifDenied: ifDenied) }
    }

    static let contentDelivery = Kind(
        about: "A content delivery network: copies of pages, files, updates and video kept close to you, for many companies’ apps and websites.",
        ifDenied: "Whatever an app or website loads through it fails to load: which one depends on the connection.")
    static let cloud = Kind(
        about: "A cloud platform where many companies run their servers; the part of the name in front says whose this is.",
        ifDenied: "Whatever the app or website keeps there stops working.")
    static let hosting = Kind(
        about: "A website or service hosted on a platform for developers; the part of the name in front says whose this is.",
        ifDenied: "That website or service doesn’t load.")
    static let certificates = Kind(
        about: "A certificate authority: it answers whether a website’s or app’s security certificate is still valid, or wasn’t revoked.",
        ifDenied: "Revocation checks fail. Websites and apps usually still work, sometimes more slowly.")
    static let certificateIssuing = Kind(
        about: "Issues free certificates for websites: a tool on this Mac asks for one, or renews one.",
        ifDenied: "The certificate isn’t issued or renewed.")
    static let analytics = Kind(
        about: "An analytics service: the app or website reports how it’s used to the people who make it.",
        ifDenied: "Usually nothing you’d notice: the app works the same.")
    static let crashReports = Kind(
        about: "A crash and error reporting service: the app sends details of its errors to the people who make it.",
        ifDenied: "Its makers don’t hear about crashes; the app works the same.")
    static let featureFlags = Kind(
        about: "A service apps ask which of their features to turn on, often to try changes out on some of the people using them.",
        ifDenied: "The app usually falls back to its usual features.")
    static let sessionRecording = Kind(
        about: "Records how people use a website or app (clicks, scrolling, typing) for the people who make it.",
        ifDenied: "Nothing you’d notice: the website or app works the same.")
    static let advertising = Kind(
        about: "An advertising or tracking service: it picks ads, counts them, or follows visits across websites and apps.",
        ifDenied: "Ads may not show, and pages and apps usually work the same.")
    static let encryptedDNS = Kind(
        about: "An encrypted DNS service: a program looks up names there itself, rather than through macOS (and GuardDog’s DNS settings).",
        ifDenied: "Most programs look names up through macOS instead; one that insists on its own may stop working.")
    static let publicAddress = Kind(
        about: "Tells a program this Mac’s public internet address, as the rest of the internet sees it.",
        ifDenied: "The program can’t learn the address this way. Some use it to pick a server, others to identify you.")
    static let time = Kind(
        about: "Network time: it keeps the clock right.",
        ifDenied: "The clock may drift, and secure connections fail once it’s far off.")
    static let codeHosting = Kind(
        about: "A code hosting service: developers’ tools fetch and send code, and apps download updates and files from it.",
        ifDenied: "Downloads and updates kept there fail, and Git can’t reach the code.")
    static let packages = Kind(
        about: "A package registry: developers’ tools download the libraries and tools a project uses from it.",
        ifDenied: "Packages from it can’t be installed or updated, so builds that need new ones fail.")
    static let webLibraries = Kind(
        about: "Serves common code, fonts or icons that many websites load from it rather than from their own servers.",
        ifDenied: "Websites that use it may look wrong or not work.")
    static let humanCheck = Kind(
        about: "Checks that a visitor is a person, not a program, before a website or form lets them go on.",
        ifDenied: "Websites that use it can’t be signed in to or used.")
    static let payments = Kind(
        about: "A payment service: card payments, purchases and subscriptions on websites and in apps.",
        ifDenied: "Purchases through it fail.")
    static let appSales = Kind(
        about: "Sells and licenses apps for their developers: purchases, license checks and sometimes updates.",
        ifDenied: "Buying the app and checking its license fail; some apps stop working after a while.")
    static let pushService = Kind(
        about: "Sends notifications and messages to apps from their makers’ servers.",
        ifDenied: "The app’s notifications stop arriving.")
    static let tunnel = Kind(
        about: "A tunnel that makes a server running on someone’s computer reachable from the internet.",
        ifDenied: "The tunnel can’t open, so what it shares can’t be reached.")
    static let speedTest = Kind(
        about: "A speed test: it measures how fast the connection is.",
        ifDenied: "The test can’t run.")
    static let connectivityCheck = Kind(
        about: "Checks whether the network reaches the internet, or needs a sign-in page first (as in hotels and on trains).",
        ifDenied: "The program can’t tell when a network needs you to sign in.")
    static let browserServices = Kind(
        about: "A web browser’s maker: updates, add-ons, sync and the browser’s usage reports.",
        ifDenied: "The browser can’t update, sync or fetch add-ons.")
    static let softwareMaker = Kind(
        about: "A large software maker’s servers: sign-in, updates, licenses and the online parts of its apps.",
        ifDenied: "Its apps can’t sign in, update or reach their online features.")
    static let telemetry = Kind(
        about: "Usage and diagnostic reports a software maker’s apps send it.",
        ifDenied: "Usually nothing you’d notice: the apps work the same.")
    static let socialWidgets = Kind(
        about: "A social network’s code on other websites and in apps: sharing buttons, signing in with it, and measuring its ads.",
        ifDenied: "Signing in with it and its buttons stop working; elsewhere pages usually work the same.")

    // Apple's own
    static let apple = Kind(
        about: "Apple’s servers: software updates, the App Store, iCloud, Apple’s apps and services.",
        ifDenied: "Whatever part of macOS or Apple’s apps uses it stops working.")
    static let applePush = Kind(
        about: "Apple’s push notification service: one connection that stays open to bring notifications to every app, and to Messages, FaceTime and Find My.",
        ifDenied: "Notifications stop arriving, and Messages, FaceTime and Find My may stop working.")
    static let appleCertificates = Kind(
        about: "Apple’s certificate checks: whether an app’s or website’s certificate was revoked, and whether a developer’s apps may still open.",
        ifDenied: "Revoked certificates go unnoticed, and apps may take longer to open.")
    static let appleUpdates = Kind(
        about: "macOS Software Update: which updates there are, and their downloads.",
        ifDenied: "macOS can’t find or download updates.")
    static let applePersonalization = Kind(
        about: "Checks with Apple that a macOS update or restore may be installed on this Mac.",
        ifDenied: "macOS updates can’t be installed.")
    static let appleStore = Kind(
        about: "The App Store, Music, TV, Podcasts and Books: their catalogs, artwork and downloads.",
        ifDenied: "Those apps show blank artwork and can’t download.")
    static let appleCDN = Kind(
        about: "Apple’s content delivery network: downloads of software, apps and media, from servers close to you.",
        ifDenied: "Downloads from Apple fail: updates, apps and media.")
    static let appleTime = Kind(
        about: "Apple’s network time servers: they keep the Mac’s clock right.",
        ifDenied: "The clock may drift, and secure connections fail once it’s far off.")
    static let appleCaptive = Kind(
        about: "Checks whether the network needs a sign-in page first, as in hotels and on trains.",
        ifDenied: "macOS can’t tell when a network needs you to sign in first.")
    static let appleSuggestions = Kind(
        about: "Suggestions in Spotlight, Safari and Look Up: what you type is sent to Apple to suggest results from the web.",
        ifDenied: "Suggestions from the web stop; searching the Mac still works.")
    static let appleLocation = Kind(
        about: "Apple’s location services and Maps: map tiles, places, directions, and where the Mac is from the Wi-Fi networks nearby.",
        ifDenied: "Maps and the Mac’s location stop working: Find My, Weather, and setting the time zone by itself.")
    static let appleAccount = Kind(
        about: "Signing in with your Apple Account, in System Settings and in apps.",
        ifDenied: "Signing in with your Apple Account fails.")
    static let appleMessages = Kind(
        about: "Messages and FaceTime: registering this Mac and finding the people you reach.",
        ifDenied: "Messages and FaceTime stop working.")
    static let iCloud = Kind(
        about: "iCloud: mail, contacts, calendars, photos, iCloud Drive, Keychain, and the data apps keep in iCloud.",
        ifDenied: "iCloud stops syncing.")
    static let privateRelay = Kind(
        about: "iCloud Private Relay: Safari’s connections and the Mac’s name lookups go through Apple’s relays, hiding your address from websites.",
        ifDenied: "Private Relay stops: Safari asks whether to go on without it.")
    static let appleAnalytics = Kind(
        about: "Apple’s measurements of how its apps and services are used and how they perform.",
        ifDenied: "Usually nothing you’d notice.")
    static let appleSafeBrowsing = Kind(
        about: "Safari’s fraudulent website warning: checks addresses against lists of known deceptive websites, through Apple.",
        ifDenied: "Safari can’t warn about deceptive websites.")
    static let appleWeather = Kind(
        about: "Weather forecasts for the Weather app and widgets.",
        ifDenied: "Weather shows no forecast.")
    static let appleNews = Kind(
        about: "Apple News and Stocks: stories and quotes.",
        ifDenied: "News and Stocks can’t load.")
    static let appleDeviceManagement = Kind(
        about: "Device management: enrolling the Mac with an organization, and the settings and apps it sends.",
        ifDenied: "An organization can’t enroll or manage the Mac.")
    static let appleActivation = Kind(
        about: "Activates the Mac with Apple, as when it’s set up or after a restore.",
        ifDenied: "Setting up or restoring the Mac can’t finish.")

    /// The domains of each kind. Apple's domains come first, the most specific ahead of the general one.
    static let table: KeyValuePairs<Kind, [String]> = [
        applePush: ["push.apple.com"],
        appleCertificates: ["ocsp.apple.com", "ocsp2.apple.com", "crl.apple.com", "valid.apple.com"],
        appleUpdates: ["mesu.apple.com", "swscan.apple.com", "swcdn.apple.com", "swdist.apple.com", "swdownload.apple.com",
                       "updates.cdn-apple.com", "updates-http.cdn-apple.com", "oscdn.apple.com", "osrecovery.apple.com"],
        applePersonalization: ["gs.apple.com"],
        appleStore: ["mzstatic.com", "apps.apple.com", "itunes.apple.com"],
        appleCDN: ["cdn-apple.com", "aaplimg.com", "apple-dns.net"],
        appleTime: ["time.apple.com", "time-macos.apple.com", "time-ios.apple.com"],
        appleCaptive: ["captive.apple.com"],
        appleSuggestions: ["smoot.apple.com"],
        appleLocation: ["ls.apple.com", "apple-mapkit.com"],
        appleAccount: ["idmsa.apple.com", "gsa.apple.com", "appleid.apple.com"],
        appleMessages: ["ess.apple.com"],
        privateRelay: ["mask.icloud.com", "mask-h2.icloud.com", "mask-api.icloud.com", "doh.dns.apple.com"],
        iCloud: ["icloud.com", "icloud.com.cn", "icloud-content.com", "apple-cloudkit.com", "apple-livephotoskit.com", "me.com",
                 "icloud.apple.com"],
        appleAnalytics: ["xp.apple.com", "metrics.apple.com"],
        appleSafeBrowsing: ["safebrowsing.apple"],
        appleWeather: ["weatherkit.apple.com", "weather-data.apple.com"],
        appleNews: ["news-edge.apple.com", "apple.news"],
        appleDeviceManagement: ["deviceenrollment.apple.com", "mdmenrollment.apple.com", "iprofiles.apple.com",
                                "deviceservices-external.apple.com"],
        appleActivation: ["albert.apple.com"],
        apple: ["apple.com"],

        contentDelivery: ["akamai.net", "akamaiedge.net", "akamaihd.net", "akamaized.net", "akamaitechnologies.com", "akadns.net",
                          "edgekey.net", "edgesuite.net", "fastly.net", "fastlylb.net", "cloudfront.net", "azureedge.net", "azurefd.net",
                          "edgecastcdn.net", "llnwd.net", "llnw.net", "cdn77.org", "b-cdn.net", "bunnycdn.com", "kxcdn.com",
                          "cachefly.net", "stackpathdns.com", "netdna-cdn.com"],
        cloud: ["amazonaws.com", "awsglobalaccelerator.com", "cloudapp.net", "cloudapp.azure.com", "trafficmanager.net",
                "blob.core.windows.net", "digitaloceanspaces.com", "linodeobjects.com", "r2.cloudflarestorage.com"],
        hosting: ["herokuapp.com", "vercel.app", "netlify.app", "github.io", "pages.dev", "workers.dev", "fly.dev", "onrender.com",
                  "azurewebsites.net", "atlassian.net"],
        certificates: ["lencr.org", "digicert.com", "sectigo.com", "usertrust.com", "comodoca.com", "globalsign.com", "globalsign.net",
                       "entrust.net", "identrust.com", "amazontrust.com", "symcd.com", "symcb.com", "geotrust.com", "thawte.com",
                       "rapidssl.com", "ssl.com", "certum.pl", "godaddy.com", "starfieldtech.com", "buypass.com"],
        certificateIssuing: ["letsencrypt.org", "zerossl.com"],
        analytics: ["mixpanel.com", "amplitude.com", "segment.io", "segment.com", "heapanalytics.com", "posthog.com", "datadoghq.com",
                    "datadoghq.eu", "browser-intake-datadoghq.com", "nr-data.net", "newrelic.com", "appsflyer.com", "adjust.com",
                    "branch.io", "kochava.com", "braze.com", "telemetrydeck.com", "aptabase.com", "plausible.io", "usefathom.com",
                    "matomo.cloud", "chartbeat.com", "chartbeat.net", "cloudflareinsights.com", "omtrdc.net", "2o7.net",
                    "appcenter.ms", "countly.com", "flurry.com", "pendo.io", "mxpnl.com", "adobedtm.com"],
        crashReports: ["sentry.io", "sentry-cdn.com", "bugsnag.com", "rollbar.com", "raygun.io", "instabug.com", "embrace.io"],
        featureFlags: ["launchdarkly.com", "statsig.com", "featuregates.org", "split.io", "optimizely.com", "configcat.com",
                       "flagsmith.com"],
        sessionRecording: ["hotjar.com", "hotjar.io", "fullstory.com", "logrocket.com", "lr-ingest.io", "mouseflow.com",
                           "smartlook.com", "clarity.ms"],
        advertising: ["adnxs.com", "criteo.com", "criteo.net", "taboola.com", "outbrain.com", "rubiconproject.com", "pubmatic.com",
                      "openx.net", "scorecardresearch.com", "quantserve.com", "quantcount.com", "casalemedia.com", "adsrvr.org",
                      "bidswitch.net", "smartadserver.com", "moatads.com", "doubleverify.com", "adsafeprotected.com", "demdex.net",
                      "everesttech.net", "bluekai.com", "krxd.net", "agkn.com", "rlcdn.com", "mathtag.com", "sharethrough.com",
                      "teads.tv", "yieldmo.com", "3lift.com", "media.net", "amazon-adsystem.com", "ads-twitter.com",
                      "adcolony.com", "unityads.unity3d.com", "applovin.com", "applvn.com", "vungle.com", "chartboost.com",
                      "inmobi.com", "ironsrc.com", "liftoff.io", "mintegral.com"],
        encryptedDNS: ["cloudflare-dns.com", "one.one.one.one", "dns.quad9.net", "dns9.quad9.net", "dns10.quad9.net",
                       "dns11.quad9.net", "adguard-dns.com", "dns.adguard.com", "dns.mullvad.net", "dns.nextdns.io",
                       "dns.controld.com", "freedns.controld.com", "doh.opendns.com", "dns.opendns.com", "joindns4.eu"],
        publicAddress: ["ipinfo.io", "ifconfig.me", "ifconfig.co", "icanhazip.com", "ipify.org", "ip-api.com",
                        "checkip.amazonaws.com", "ipecho.net", "myip.com", "whatismyipaddress.com", "ident.me", "wtfismyip.com",
                        "ipapi.co", "geojs.io", "ip.sb"],
        time: ["pool.ntp.org", "time.cloudflare.com", "time.windows.com", "time.nist.gov", "ntp.ubuntu.com"],
        codeHosting: ["github.com", "githubusercontent.com", "githubassets.com", "gitlab.com", "bitbucket.org", "sourceforge.net",
                      "codeberg.org", "sr.ht"],
        packages: ["npmjs.org", "registry.yarnpkg.com", "pypi.org", "pythonhosted.org", "crates.io", "static.rust-lang.org",
                   "rubygems.org", "cdn.cocoapods.org", "formulae.brew.sh", "ghcr.io", "docker.io", "maven.org",
                   "plugins.gradle.org", "services.gradle.org", "nuget.org", "packagist.org", "hex.pm", "cpan.org", "anaconda.org",
                   "deno.land", "jsr.io", "cache.nixos.org", "quay.io"],
        webLibraries: ["jsdelivr.net", "unpkg.com", "cdnjs.cloudflare.com", "bootstrapcdn.com", "code.jquery.com",
                       "use.fontawesome.com", "kit.fontawesome.com", "typekit.net"],
        humanCheck: ["hcaptcha.com", "challenges.cloudflare.com", "arkoselabs.com", "funcaptcha.com"],
        payments: ["stripe.com", "stripe.network", "braintreegateway.com", "adyen.com", "squareup.com", "klarna.com"],
        appSales: ["paddle.com", "paddle.net", "fastspring.com", "onfastspring.com", "revenuecat.com", "lemonsqueezy.com",
                   "gumroad.com", "setapp.com"],
        pushService: ["onesignal.com", "pusher.com", "pusherapp.com", "pubnub.com", "ably.io", "intercom.io", "intercomcdn.com"],
        tunnel: ["ngrok.io", "ngrok-free.app", "ngrok.app", "trycloudflare.com", "loca.lt", "serveo.net"],
        speedTest: ["speedtest.net", "ookla.com", "measurementlab.net"],
        connectivityCheck: ["detectportal.firefox.com", "msftconnecttest.com", "msftncsi.com", "nmcheck.gnome.org",
                            "connectivity-check.ubuntu.com"],
        browserServices: ["mozilla.net", "services.mozilla.com", "aus5.mozilla.org", "addons.mozilla.org", "firefox.com",
                          "brave.com", "bravesoftware.com", "vivaldi.com", "vivaldi.net", "opera.com", "operacdn.com"],
        telemetry: ["events.data.microsoft.com", "vortex.data.microsoft.com", "telemetry.mozilla.org",
                    "dc.services.visualstudio.com"],
        softwareMaker: ["microsoft.com", "microsoftonline.com", "live.com", "office.com", "office.net", "office365.com", "msedge.net",
                        "msauth.net", "msftauth.net", "windowsupdate.com", "skype.com", "adobe.com", "adobe.io", "adobelogin.com",
                        "jetbrains.com", "atlassian.com"],
        socialWidgets: ["facebook.net", "platform.twitter.com", "platform.linkedin.com", "snap.licdn.com", "analytics.tiktok.com"],
    ]
}
