import FamilyControls
import Foundation
import ManagedSettings

// Stand-ins for the opaque Screen Time tokens and a clean shared store. A
// token decodes from any byte payload; equal seeds give equal tokens.
enum Fixture {
    static func app(_ seed: UInt8) -> ApplicationToken { token(seed) }
    static func site(_ seed: UInt8) -> WebDomainToken { token(seed) }
    static func category(_ seed: UInt8) -> ActivityCategoryToken { token(seed) }

    private static func token<T: Decodable>(_ seed: UInt8) -> T {
        let payload = Data(repeating: seed, count: 128).base64EncodedString()
        let json = Data("{\"data\":\"\(payload)\"}".utf8)
        return try! JSONDecoder().decode(T.self, from: json)
    }

    static func selection(apps: [UInt8] = [], sites: [UInt8] = [], categories: [UInt8] = []) -> FamilyActivitySelection {
        var selection = FamilyActivitySelection()
        selection.applicationTokens = Set(apps.map(app))
        selection.webDomainTokens = Set(sites.map(site))
        selection.categoryTokens = Set(categories.map(category))
        return selection
    }

    // Wipes every key the app stores so each test starts from nothing.
    static func resetStore() {
        let defaults = UserDefaults(suiteName: AppGroup.suite)!
        for key in defaults.dictionaryRepresentation().keys {
            defaults.removeObject(forKey: key)
        }
    }

    // A fixed local date at the given hour and minute.
    static func date(day: Int = 4, hour: Int, minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
}
