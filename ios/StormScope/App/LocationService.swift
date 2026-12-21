import CoreLocation
import Observation
import StormScopeKit

/// One-shot "use my location" (when-in-use), the counterpart of src/hooks/useGeolocation.ts.
@MainActor @Observable
final class LocationService: NSObject, CLLocationManagerDelegate {
    enum LocationError: LocalizedError {
        case denied, unavailable
        var errorDescription: String? {
            switch self {
            case .denied: "Location access is off for StormScope. Search for a place instead, or turn it on in Settings."
            case .unavailable: "Your location could not be found. Try again or search for a place."
            }
        }
    }

    private(set) var status: CLAuthorizationStatus
    private(set) var locating = false
    private let manager = CLLocationManager()
    private var authWaiters: [CheckedContinuation<Void, Never>] = []
    private var fixWaiters: [CheckedContinuation<CLLocation, Error>] = []

    override init() {
        status = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    var isDenied: Bool { status == .denied || status == .restricted }

    func currentLocation() async throws -> LngLat {
        locating = true
        defer { locating = false }
        if status == .notDetermined {
            await withCheckedContinuation { c in
                authWaiters.append(c)
                manager.requestWhenInUseAuthorization()
            }
        }
        guard !isDenied else { throw LocationError.denied }
        let loc = try await withCheckedThrowingContinuation { c in
            fixWaiters.append(c)
            manager.requestLocation()
        }
        return LngLat(lng: loc.coordinate.longitude, lat: loc.coordinate.latitude)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        let s = m.authorizationStatus
        Task { @MainActor in
            self.status = s
            guard s != .notDetermined else { return }
            let w = self.authWaiters
            self.authWaiters = []
            w.forEach { $0.resume() }
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in
            let w = self.fixWaiters
            self.fixWaiters = []
            w.forEach { $0.resume(returning: loc) }
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        let denied = (error as? CLError)?.code == .denied
        Task { @MainActor in
            let w = self.fixWaiters
            self.fixWaiters = []
            w.forEach { $0.resume(throwing: denied ? LocationError.denied : LocationError.unavailable) }
        }
    }
}
