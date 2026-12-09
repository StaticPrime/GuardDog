import Foundation

/// The continents, for saying where a country is (the inspector's Continent).
public enum Continent: String, CaseIterable, Sendable {
    case africa, antarctica, asia, europe, northAmerica, oceania, southAmerica

    public var title: String {
        switch self {
        case .africa: "Africa"
        case .antarctica: "Antarctica"
        case .asia: "Asia"
        case .europe: "Europe"
        case .northAmerica: "North America"
        case .oceania: "Oceania"
        case .southAmerica: "South America"
        }
    }

    /// The continent a country is on, by its two-letter code ("FR"); nil for a code that isn't one place ("EU").
    public static func of(_ country: String) -> Continent? {
        countries[country.uppercased()]
    }

    /// Countries by continent as the Unicode region data has them (macOS's own), the Americas split into North and South,
    /// except where that data files a place by an administrative grouping rather than where it is: the islands around
    /// Antarctica go there, the Atlantic islands it lists under Oceania go to Africa and Clipperton to North America,
    /// and Cyprus, an EU member, goes to Europe, as location databases have it.
    static let countries: [String: Continent] = {
        let lists: [Continent: String] = [
            .africa: """
                AC AO BF BI BJ BW CD CF CG CI CM CV DG DJ DZ EA EG EH ER ET GA GH GM GN GQ GW IC IO KE KM LR LS LY MA MG ML \
                MR MU MW MZ NA NE NG RE RW SC SD SH SL SN SO SS ST SZ TA TD TG TN TZ UG YT ZA ZM ZW
                """,
            .antarctica: "AQ BV GS HM TF",
            .asia: """
                AE AF AM AZ BD BH BN BT CN GE HK ID IL IN IQ IR JO JP KG KH KP KR KW KZ LA LB LK MM MN MO MV MY NP OM PH PK \
                PS QA SA SG SY TH TJ TL TM TR TW UZ VN YE
                """,
            .europe: """
                AD AL AT AX BA BE BG BY CH CQ CY CZ DE DK EE ES FI FO FR GB GG GI GR HR HU IE IM IS IT JE LI LT LU LV MC MD \
                ME MK MT NL NO PL PT RO RS RU SE SI SJ SK SM UA VA XK
                """,
            .northAmerica: """
                AG AI AW BB BL BM BQ BS BZ CA CP CR CU CW DM DO GD GL GP GT HN HT JM KN KY LC MF MQ MS MX NI PA PM PR SV SX \
                TC TT US VC VG VI
                """,
            .oceania: "AS AU CC CK CX FJ FM GU KI MH MP NC NF NR NU NZ PF PG PN PW SB TK TO TV UM VU WF WS",
            .southAmerica: "AR BO BR CL CO EC FK GF GY PE PY SR UY VE",
        ]
        var table: [String: Continent] = [:]
        for (continent, codes) in lists {
            for code in codes.split(separator: " ") { table[String(code)] = continent }
        }
        return table
    }()
}
