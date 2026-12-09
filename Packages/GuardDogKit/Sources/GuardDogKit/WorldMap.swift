import Foundation

/// The Equal Earth projection (Šavrič, Patterson and Jenny, 2018): the whole world at once, every country at its true
/// size relative to the others, with gently curved edges.
public enum EqualEarth {
    private static let a1 = 1.340264, a2 = -0.081106, a3 = 0.000893, a4 = 0.003796
    private static let m = 3.0.squareRoot() / 2

    /// The projection's half width and half height, in its own units.
    public static let halfWidth = project(longitude: 180, latitude: 0).x
    public static let halfHeight = project(longitude: 0, latitude: 90).y

    /// Width over height of the whole world.
    public static var aspectRatio: Double { halfWidth / halfHeight }

    /// A place on the projection, in its own units: x grows to the east, y to the north.
    public static func project(longitude: Double, latitude: Double) -> (x: Double, y: Double) {
        let lambda = longitude * .pi / 180, phi = latitude * .pi / 180
        let theta = asin(m * sin(phi))
        let t2 = theta * theta, t6 = t2 * t2 * t2
        let x = lambda * cos(theta) / (m * (a1 + 3 * a2 * t2 + t6 * (7 * a3 + 9 * a4 * t2)))
        let y = theta * (a1 + a2 * t2 + t6 * (a3 + a4 * t2))
        return (x, y)
    }

    /// A place as a fraction of the map's width and height, measured from its top left corner.
    public static func unit(longitude: Double, latitude: Double) -> (x: Double, y: Double) {
        let point = project(longitude: longitude, latitude: latitude)
        return ((point.x + halfWidth) / (2 * halfWidth), (halfHeight - point.y) / (2 * halfHeight))
    }

    /// The longitude and latitude of a place given as a fraction of the map's width and height; nil off the map.
    public static func inverse(unitX: Double, unitY: Double) -> (longitude: Double, latitude: Double)? {
        let x = unitX * 2 * halfWidth - halfWidth, y = halfHeight - unitY * 2 * halfHeight
        guard abs(y) <= halfHeight else { return nil }
        // Newton's method on y for theta, as the projection's authors give it.
        var theta = y
        for _ in 0..<12 {
            let t2 = theta * theta, t6 = t2 * t2 * t2
            let f = theta * (a1 + a2 * t2 + t6 * (a3 + a4 * t2)) - y
            let derivative = a1 + 3 * a2 * t2 + t6 * (7 * a3 + 9 * a4 * t2)
            let step = f / derivative
            theta -= step
            if abs(step) < 1e-9 { break }
        }
        let t2 = theta * theta, t6 = t2 * t2 * t2
        let lambda = m * x * (a1 + 3 * a2 * t2 + t6 * (7 * a3 + 9 * a4 * t2)) / cos(theta)
        let phi = asin(sin(theta) / m)
        guard abs(lambda) <= .pi + 1e-9 else { return nil }
        return (lambda * 180 / .pi, phi * 180 / .pi)
    }
}

/// The world's countries, outlined: Natural Earth's 1:110m map (public domain), made compact by
/// `Tools/fetch-data.sh` and shipped inside GuardDog.
public struct WorldMap: Codable, Sendable {
    public struct Country: Codable, Sendable, Identifiable {
        /// The ISO 3166 code ("FR").
        public var code: String
        public var name: String
        /// Where its name goes: longitude, latitude.
        public var label: [Double]
        /// Its outlines, each as longitude, latitude, longitude, latitude…
        public var rings: [[Double]]

        public var id: String { code }

        public init(code: String, name: String, label: [Double], rings: [[Double]]) {
            self.code = code
            self.name = name
            self.label = label
            self.rings = rings
        }

        /// Where the country is on the map, as a fraction of its width and height.
        public var unitLabel: (x: Double, y: Double) {
            EqualEarth.unit(longitude: label.first ?? 0, latitude: label.count > 1 ? label[1] : 0)
        }

        /// Its outlines on the map, as fractions of the map's width and height.
        public var unitRings: [[(x: Double, y: Double)]] {
            rings.map { ring in
                stride(from: 0, to: ring.count - 1, by: 2).map { EqualEarth.unit(longitude: ring[$0], latitude: ring[$0 + 1]) }
            }
        }

        /// Whether a place (longitude, latitude) is inside the country's outlines.
        public func contains(longitude: Double, latitude: Double) -> Bool {
            var inside = false
            for ring in rings {
                var j = ring.count - 2
                for i in stride(from: 0, to: ring.count - 1, by: 2) {
                    let (xi, yi, xj, yj) = (ring[i], ring[i + 1], ring[j], ring[j + 1])
                    if (yi > latitude) != (yj > latitude), longitude < (xj - xi) * (latitude - yi) / (yj - yi) + xi { inside.toggle() }
                    j = i
                }
            }
            return inside
        }
    }

    public var countries: [Country]

    public init(countries: [Country]) {
        self.countries = countries
    }

    public init(data: Data) throws {
        self = try JSONDecoder().decode(WorldMap.self, from: data)
    }

    /// The map shipped inside GuardDog; nil when the build has none.
    public static func bundled(in bundle: Bundle = .main) -> WorldMap? {
        guard let url = bundle.url(forResource: "world", withExtension: "json"), let data = try? Data(contentsOf: url) else { return nil }
        return try? WorldMap(data: data)
    }

    public func country(_ code: String) -> Country? {
        countries.first { $0.code == code }
    }

    /// The country at a place on the map, given as a fraction of its width and height.
    public func country(atUnitX x: Double, y: Double) -> Country? {
        guard let place = EqualEarth.inverse(unitX: x, unitY: y) else { return nil }
        return countries.first { $0.contains(longitude: place.longitude, latitude: place.latitude) }
    }

    /// Reads Natural Earth's GeoJSON countries: each feature's ISO_A2_EH code, NAME and LABEL_X/LABEL_Y, with
    /// coordinates rounded to `precision` decimals and outlines of fewer than 4 points left out.
    public static func fromNaturalEarth(_ data: Data, precision: Int = 2) throws -> WorldMap {
        struct Collection: Decodable {
            var features: [Feature]
        }
        struct Feature: Decodable {
            var properties: [String: Value]
            var geometry: Geometry?
        }
        enum Value: Decodable {
            case text(String), number(Double), other
            init(from decoder: Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let text = try? value.decode(String.self) {
                    self = .text(text)
                } else if let number = try? value.decode(Double.self) {
                    self = .number(number)
                } else {
                    self = .other
                }
            }
            var text: String? { if case let .text(text) = self { text } else { nil } }
            var number: Double? { if case let .number(number) = self { number } else { nil } }
        }
        struct Geometry: Decodable {
            var type: String
            var polygons: [[[[Double]]]]
            enum Keys: String, CodingKey { case type, coordinates }
            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: Keys.self)
                type = try values.decode(String.self, forKey: .type)
                switch type {
                case "Polygon": polygons = [try values.decode([[[Double]]].self, forKey: .coordinates)]
                case "MultiPolygon": polygons = try values.decode([[[[Double]]]].self, forKey: .coordinates)
                default: polygons = []
                }
            }
        }
        let scale = pow(10, Double(precision))
        func round(_ value: Double) -> Double { (value * scale).rounded() / scale }
        let collection = try JSONDecoder().decode(Collection.self, from: data)
        var countries: [Country] = []
        for feature in collection.features {
            guard let code = feature.properties["ISO_A2_EH"]?.text ?? feature.properties["ISO_A2"]?.text, code.count == 2,
                  let geometry = feature.geometry else { continue }
            let name = feature.properties["NAME"]?.text ?? code
            var rings: [[Double]] = []
            for polygon in geometry.polygons {
                for ring in polygon {
                    var flat: [Double] = []
                    for point in ring where point.count >= 2 {
                        let (x, y) = (round(point[0]), round(point[1]))
                        if flat.count >= 2, flat[flat.count - 2] == x, flat[flat.count - 1] == y { continue }
                        flat.append(contentsOf: [x, y])
                    }
                    if flat.count >= 8 { rings.append(flat) }
                }
            }
            let label = [feature.properties["LABEL_X"]?.number, feature.properties["LABEL_Y"]?.number].compactMap { $0 }.map(round)
            if let index = countries.firstIndex(where: { $0.code == code }) {
                countries[index].rings += rings
            } else {
                countries.append(Country(code: code, name: name, label: label.count == 2 ? label : [0, 0], rings: rings))
            }
        }
        return WorldMap(countries: countries.sorted { $0.code < $1.code })
    }

    /// This map, with the countries a more detailed one has that it lacks: the 1:110m map leaves out small countries
    /// such as Singapore, Hong Kong and Malta, where many servers are.
    public func filledIn(from detailed: WorldMap) -> WorldMap {
        let known = Set(countries.map(\.code))
        return WorldMap(countries: (countries + detailed.countries.filter { !known.contains($0.code) }).sorted { $0.code < $1.code })
    }
}
