import CoreLocation
import Foundation

/// What the user chose to tell about themselves: nothing here is needed, and every field can be empty. Kept in ~/.squaddive/about.json
/// on this Mac, and given to the agents so they can suggest things that fit. The name is `Personality.callMe`.
@MainActor
final class AboutYou: NSObject, ObservableObject {
    static let shared = AboutYou()

    struct Details: Codable, Equatable {
        var age: Int?
        var gender: String?
        /// Town and country, never an exact place.
        var place: String?
        var latitude: Double?, longitude: Double?
        var isEmpty: Bool { age == nil && gender == nil && place == nil }
    }

    static let genders = ["Woman", "Man", "Non-binary"]

    @Published private(set) var details = Details()
    /// The Mac is being asked where it is.
    @Published private(set) var locating = false
    /// Why there is no place, in words for the user.
    @Published private(set) var problem: String?

    private var file: URL { Brand.dataDir.appendingPathComponent("about.json") }
    private var manager: CLLocationManager?

    override init() {
        super.init()
        details = SafeStore.load(file) { r in
            Details(age: r.value("age"), gender: r.value("gender"), place: r.value("place"), latitude: r.value("latitude"), longitude: r.value("longitude"))
        } ?? Details()
    }

    func set(_ change: (inout Details) -> Void) {
        var d = details
        change(&d)
        guard d != details else { return }
        details = d
        if d == Details() { try? FileManager.default.removeItem(at: file); return }
        SafeStore.write(try? JSONEncoder().encode(d), to: file)
        chmod(file.path, 0o600)
    }

    static func age(from typed: String) -> Int? { Int(typed.filter(\.isNumber).prefix(3)).flatMap { (1...120).contains($0) ? $0 : nil } }

    /// "Alex, 34, Lisbon", for Settings.
    var summary: String {
        [Personality.shared.callMe, details.age.map(String.init), details.gender, details.place].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The same with only the town, for the front page of Settings.
    var short: String {
        [Personality.shared.callMe, details.age.map(String.init), details.place?.split(separator: ",").first.map(String.init)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Changes when a detail does, so a pinned conversation prompt is rebuilt.
    var signature: String { "\(details.age ?? 0)|\(details.gender ?? "")|\(details.place ?? "")" }

    /// For the system prompt.
    var section: String {
        Self.section(details)
    }

    nonisolated static func section(_ d: Details) -> String {
        var facts: [String] = []
        if let a = d.age { facts.append("\(a) years old") }
        if let g = d.gender { facts.append(g.lowercased()) }
        if let p = d.place { facts.append("lives in or near \(p)") }
        guard !facts.isEmpty else { return "" }
        return "\n# About the user\nThey told you: \(facts.joined(separator: ", ")). Let this shape what you suggest, without bringing it up yourself. Never pass it on to a site, form or person unless they ask you to.\n"
    }

    // MARK: Place

    /// Asks macOS for the town, once. macOS asks the user first.
    func locate() {
        guard !locating else { return }
        problem = nil
        let m = manager ?? CLLocationManager()
        manager = m
        m.delegate = self
        m.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        switch m.authorizationStatus {
        case .denied, .restricted: problem = "Location is off for \(Brand.appName) in System Settings."
        case .notDetermined: locating = true; m.requestWhenInUseAuthorization(); m.requestLocation()
        default: locating = true; m.requestLocation()
        }
    }

    /// The answer isn't wanted any more: one that still comes is dropped.
    func stopLocating() { locating = false }

    func forgetPlace() { set { $0.place = nil; $0.latitude = nil; $0.longitude = nil } }

    fileprivate func found(_ l: CLLocation) {
        guard locating else { return }
        Task {
            let mark = try? await CLGeocoder().reverseGeocodeLocation(l).first
            guard locating else { return }
            locating = false
            guard let mark, let town = mark.locality ?? mark.subAdministrativeArea ?? mark.administrativeArea ?? mark.country else {
                problem = "Couldn't tell which town this is."; return
            }
            let country = mark.country.map { $0 == town ? "" : ", " + $0 } ?? ""
            // To a tenth of a degree, about 10 km: enough for the weather.
            set { $0.place = town + country; $0.latitude = (l.coordinate.latitude * 10).rounded() / 10; $0.longitude = (l.coordinate.longitude * 10).rounded() / 10 }
        }
    }

    fileprivate func failed(_ denied: Bool) {
        guard locating else { return }
        locating = false
        problem = denied ? "Location is off for \(Brand.appName) in System Settings." : "Couldn't find where this Mac is."
    }
}

extension AboutYou: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last else { return }
        Task { @MainActor in AboutYou.shared.found(l) }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let denied = (error as? CLError)?.code == .denied
        Task { @MainActor in
            // The first request fails at once while macOS is still asking.
            if denied, AboutYou.shared.manager?.authorizationStatus == .notDetermined { return }
            AboutYou.shared.failed(denied)
        }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        Task { @MainActor in
            guard AboutYou.shared.locating else { return }
            if s == .denied || s == .restricted { AboutYou.shared.failed(true) }
            else if s != .notDetermined { AboutYou.shared.manager?.requestLocation() }
        }
    }
}
