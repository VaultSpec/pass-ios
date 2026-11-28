import Foundation
import Testing
@testable import VaultSpecPass
import PassCore

/// The brand icon pack lives in the app (it's UI); the rest of the tests are in PassCore.
struct BrandIconPackTests {
    @Test func brandIconPackMatchesGitHub() {
        // App host bundles the flattened brand_icons pack at the Resources root.
        if Bundle.main.url(forResource: "index", withExtension: "tsv") != nil {
            #expect(BrandIconPack.find("GitHub")?.slug == "github"
                    || BrandIconPack.find("https://github.com")?.slug == "github")
        }
    }
}
