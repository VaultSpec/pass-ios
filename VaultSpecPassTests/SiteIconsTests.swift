import Foundation
import Testing
@testable import VaultSpecPass

struct SiteIconsTests {
    @Test func hostComesFromURLsAndDomainsOnly() {
        #expect(SiteIcons.host("https://www.amazon.in/ap/signin?x=1") == "www.amazon.in")
        #expect(SiteIcons.host("disneyplus.com") == "disneyplus.com")
        #expect(SiteIcons.host("Amazon") == nil)
        #expect(SiteIcons.host("AWS Console") == nil)
        #expect(SiteIcons.host("ftp://files.example.com") == nil)
    }

    @Test func nothingOnTheLocalNetwork() {
        #expect(SiteIcons.host("http://192.168.1.1") == nil)
        #expect(SiteIcons.host("https://nas.local") == nil)
        #expect(SiteIcons.host("http://[::1]:8080") == nil)
        #expect(SiteIcons.host("https://router.home") == nil)
    }

    @Test func pageLinksBestFirstWithoutSVG() {
        let html = """
        <head><link rel="icon" href="/favicon-32.png" sizes="32x32">
        <link rel='apple-touch-icon' href='https://cdn.example.com/touch.png'>
        <link rel="icon" type="image/svg+xml" href="/icon.svg"><link rel="mask-icon" href="/mask.png">
        <link rel="stylesheet" href="/a.css"><link href="/icon-192.png" rel="icon" sizes="192x192"></head>
        """
        let urls = SiteIcons.links(in: html, base: URL(string: "https://www.example.com/home")!).map(\.absoluteString)
        #expect(urls == ["https://cdn.example.com/touch.png", "https://www.example.com/icon-192.png",
                         "https://www.example.com/favicon-32.png"])
    }
}
