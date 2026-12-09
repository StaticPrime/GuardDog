#if DEBUG
import AppKit
import CoreLocation
import GuardDogKit

extension SelfTest {
    /// This Mac's place from its public address (Settings ▸ Monitor ▸ My location ▸ Automatic): the sample never looks
    /// for it; an address taken for it (as `-GDPublicAddress` gives) places the Mac in its town and starts the map's
    /// lines there; what's kept for the next launch is the place, never the address; Location Services and a place
    /// chosen come first, and Find My Location Automatically goes back; an address the databases don't place leaves the
    /// region's country; and Settings says where, or why not and where the lines start instead. It passes with or
    /// without the bundled places.dat. Everything changed is put back.
    static func checkMyPlace(_ app: AppModel, _ controller: MainWindowController) async {
        let settings = app.settings, myPlace = app.myPlace
        check("with the sample traffic, this Mac’s public address is never looked for",
              myPlace.looks == 0 && settings.publicPlace == .notLooked, "\(myPlace.looks) looks, \(settings.publicPlace)")
        let savedLocation = settings.myLocation, savedServices = settings.helper.usesLocationServices, savedLayout = settings.monitorLayout
        settings.myLocation = nil
        settings.helper.usesLocationServices = false

        // The sample's made-up Zurich, whatever the build has.
        let address = "198.51.100.25"
        myPlace.pretend(address)
        let zurich = PublicPlace(latitude: 47.3769, longitude: 8.5417, city: "Zurich", region: "Zurich", country: "CH")
        check("an address taken for this Mac’s public one places it in its town", settings.publicPlace == .found(zurich), "\(settings.publicPlace)")
        check("…which starts the map’s lines",
              settings.mapHome == MapHome(longitude: 8.5417, latitude: 47.3769, source: .publicAddress) && settings.mapLocation == [8.5417, 47.3769],
              String(describing: settings.mapHome))
        await showLayout(.map, app, controller)
        let map = await mapOnScreen(controller)
        check("…on the map too", await waitFor { map.map { homeIsAt($0, latitude: 47.3769, longitude: 8.5417) } ?? false },
              String(describing: map?.homeCoordinate))
        checkKept(zurich, address: address)
        check("Settings ▸ Monitor says where Automatic puts this Mac, and from what",
              MonitorSettings.automaticText(.found(zurich)) == "Zurich, \(Countries.name("CH")), from this Mac’s public address.",
              MonitorSettings.automaticText(.found(zurich)))
        await checkPrecedence(settings, map: map, zurich: zurich)
        checkUnplaced(app)
        checkAutomaticTexts()
        checkRealAddress(app)
        let interfaces = MyPlace.interfaceAddresses()
        check("the Mac’s own addresses are read, loopback’s left out",
              !interfaces.contains { $0.interface.hasPrefix("lo") || $0.address.scope == .loopback }, "\(interfaces.count) addresses")

        myPlace.pretend(nil)
        check("…and with none taken, the sample still looks for nothing", settings.publicPlace == .notLooked && myPlace.looks == 0,
              "\(myPlace.looks) looks, \(settings.publicPlace)")
        settings.myLocation = savedLocation
        settings.helper.usesLocationServices = savedServices
        await showLayout(savedLayout, app, controller)
    }

    /// What the next launch starts with: the place, and nothing of the address.
    private static func checkKept(_ place: PublicPlace, address: String) {
        let defaults = DebugLaunchOptions.sampleDefaults
        let next = AppSettings(defaults: defaults, sharedDefaults: defaults)
        let kept = (defaults.persistentDomain(forName: "com.pugglesoft.GuardDog.sample") ?? [:]).values.map { value in
            (value as? Data).map { String(decoding: $0, as: UTF8.self) } ?? String(describing: value)
        }
        check("…what’s kept for the next launch is the place, never the address",
              next.publicPlace == .found(place) && !kept.contains { $0.contains(address) }, "\(next.publicPlace)")
    }

    /// Location Services and a place chosen come before the public address; Find My Location Automatically goes back.
    private static func checkPrecedence(_ settings: AppSettings, map: PlacesMapController?, zurich: PublicPlace) async {
        settings.helper.usesLocationServices = true
        if let paris = CoarseLocation(longitude: 2.35, latitude: 48.86) { ServicesLocation.save(.located(paris)) }
        check("Location Services comes before the public address",
              await waitFor { settings.mapHome?.source == .locationServices } && settings.mapLocation == [2.4, 48.9],
              String(describing: settings.mapHome))
        settings.helper.usesLocationServices = false
        check("…and turned off, the public address places this Mac again", await waitFor { settings.mapHome?.source == .publicAddress })

        settings.myLocation = [2.35, 48.86]
        check("a place chosen comes before the public address", settings.mapHome?.source == .chosen && settings.mapLocation == [2.35, 48.86])
        check("…and the place found is kept for Automatic", settings.publicPlace == .found(zurich))
        let title = "Find My Location Automatically"
        if let map {
            let point = CGPoint(x: map.mapView.bounds.midX, y: map.mapView.bounds.midY)
            check("…which the map’s menu offers", await waitFor { map.menu(at: point).items.first { $0.title == title }?.isEnabled == true })
            let menu = map.menu(at: point)
            if let index = menu.items.firstIndex(where: { $0.title == title }) { menu.performActionForItem(at: index) }
        } else {
            settings.myLocation = nil
        }
        check("…and which puts this Mac back where its public address does",
              await waitFor {
                  settings.myLocation == nil && settings.mapHome?.source == .publicAddress
                      && (map.map { homeIsAt($0, latitude: zurich.latitude, longitude: zurich.longitude) } ?? true)
              }, String(describing: settings.mapHome))
    }

    /// An address the databases place nowhere: the region's country, as before there was Automatic.
    private static func checkUnplaced(_ app: AppModel) {
        let settings = app.settings
        app.myPlace.pretend("192.168.1.1")
        let region = Locale.current.region?.identifier
        check("an address the databases don’t place leaves the lines at the region’s country",
              settings.publicPlace == .unknown(.notInDatabase) && settings.mapLocation == nil
                  && settings.mapHome == MapHome.resolve(locationServices: nil, chosen: nil, publicPlace: nil, region: region),
              "\(settings.publicPlace), \(String(describing: settings.mapHome))")
    }

    /// Settings ▸ Monitor's line under My location, for each answer.
    private static func checkAutomaticTexts() {
        let canada = Countries.name("CA")
        let instead = "The lines start from your region’s country, \(canada)."
        let texts = MyPlace.Reason.allCases.map { MonitorSettings.automaticText(.unknown($0), region: "CA") }
        check("Settings says why the public address isn’t known, each reason its own way, and that the lines start in the region’s country",
              texts.allSatisfy { $0.hasPrefix("Not known") && $0.hasSuffix(instead) } && Set(texts).count == texts.count,
              texts.joined(separator: " | "))
        let country = PublicPlace(latitude: 46.72, longitude: 7.46, country: "CH")
        check("…while looking, before anything’s found, and with only the country known",
              MonitorSettings.automaticText(.looking, region: "CA")
                  == "Looking for this Mac’s public address. Until it’s found, the lines start from your region’s country, \(canada)."
                  && MonitorSettings.automaticText(.notLooked, region: "CA") == instead
                  && MonitorSettings.automaticText(.found(country)) == "\(Countries.name("CH")), from this Mac’s public address (the town isn’t known).")
        check("…and with no region’s country, where to choose one",
              MonitorSettings.automaticText(.unknown(.noAnswer), region: nil).hasSuffix("for the lines to start from.")
                  && MonitorSettings.automaticText(.looking, region: "ZZ").hasSuffix("for the lines to start from."))
    }

    /// With the bundled places.dat, a real address is placed in its town as in a run without the sample traffic.
    private static func checkRealAddress(_ app: AppModel) {
        guard let places = PlaceDatabase.bundled(),
              let address = ["9.9.9.9", "1.1.1.1", "2606:4700:4700::1111"].first(where: { places.lookup($0) != nil }),
              let town = places.lookup(address) else { return }
        app.myPlace.pretend(address)
        let found = app.settings.publicPlace.place
        check("with the bundled places.dat, a real address places this Mac in its town",
              found?.city == town.city && found?.latitude == town.latitude && found?.longitude == town.longitude,
              "\(address): \(app.settings.publicPlace)")
    }

    /// The Map view's map in the main window, once it has a size.
    private static func mapOnScreen(_ controller: MainWindowController) async -> PlacesMapController? {
        var found: PlacesMapController?
        _ = await waitFor(8) {
            found = placesMaps(in: controller.window?.contentView).first
            return found.map { $0.mapView.bounds.width > 100 && $0.mapView.bounds.height > 100 } ?? false
        }
        return found
    }

    private static func placesMaps(in view: NSView?) -> [PlacesMapController] {
        guard let view else { return [] }
        if let container = view as? MapContainerView, !container.isHiddenOrHasHiddenAncestor, let map = container.controller,
           map.container === container {
            return [map]
        }
        return view.subviews.flatMap { placesMaps(in: $0) }
    }

    private static func homeIsAt(_ map: PlacesMapController, latitude: Double, longitude: Double) -> Bool {
        map.homeCoordinate.map { abs($0.latitude - latitude) < 1e-9 && abs($0.longitude - longitude) < 1e-9 } ?? false
    }
}
#endif
