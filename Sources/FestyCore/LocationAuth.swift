import Foundation

/// Pure so FestyCore stays free of CoreLocation. A `.denied` error can arrive while the user still grants access
/// (e.g. a transient failure), so it only counts as a denial when the authorization status says denied too.
public enum LocationAuth {
    public static func deniedOnError(isDeniedError: Bool, isDeniedStatus: Bool) -> Bool {
        isDeniedError && isDeniedStatus
    }
}
