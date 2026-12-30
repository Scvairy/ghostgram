import Foundation

/// Which Apple push service this copy's device tokens belong to. Telegram takes it from DEBUG, but the signature decides
/// it: an optimized build signed with a development profile gets sandbox tokens too, and pushes sent for it to the
/// production service never arrive.
enum GGPushEnvironment {
    static let usesSandbox: Bool = {
        #if DEBUG
        return true
        #else
        guard let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"), let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            // App Store and TestFlight copies carry no profile.
            return false
        }
        return usesSandbox(profile: data)
        #endif
    }()

    /// The profile is a signed envelope around a plist.
    static func usesSandbox(profile: Data) -> Bool {
        guard let start = profile.range(of: Data("<?xml".utf8)), let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound ..< profile.endIndex) else {
            return false
        }
        let plist = try? PropertyListSerialization.propertyList(from: profile.subdata(in: start.lowerBound ..< end.upperBound), options: [], format: nil)
        let entitlements = (plist as? [String: Any])?["Entitlements"] as? [String: Any]
        return entitlements?["aps-environment"] as? String == "development"
    }
}
