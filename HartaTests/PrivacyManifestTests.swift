import Foundation
import Testing

struct PrivacyManifestTests {
    @Test func bundleDeclaresRequiredPrivacyManifestEntries() throws {
        let manifestURL = try #require(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let data = try Data(contentsOf: manifestURL)
        let manifest = try #require(
            try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )

        #expect(manifest["NSPrivacyTracking"] as? Bool == false)
        let trackingDomains = try #require(manifest["NSPrivacyTrackingDomains"] as? [String])
        #expect(trackingDomains.isEmpty)

        let apiTypes = try #require(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        var reasonsByType: [String: [String]] = [:]
        for entry in apiTypes {
            if let apiType = entry["NSPrivacyAccessedAPIType"] as? String,
               let reasons = entry["NSPrivacyAccessedAPITypeReasons"] as? [String] {
                reasonsByType[apiType] = reasons
            }
        }

        #expect(reasonsByType["NSPrivacyAccessedAPICategoryUserDefaults"]?.contains("CA92.1") == true)
        #expect(reasonsByType["NSPrivacyAccessedAPICategoryDiskSpace"]?.contains("E174.1") == true)
    }
}
