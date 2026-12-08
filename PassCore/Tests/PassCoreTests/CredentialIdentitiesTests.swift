import Testing
@testable import PassCore

/// Which domains a login is suggested on above the keyboard.
struct CredentialIdentitiesTests {
    @Test func subdomainLoginIsSuggestedOnTheSiteToo() {
        #expect(CredentialIdentities.suggestionDomains(["https://accounts.google.com/signin"]) ==
                ["accounts.google.com", "google.com", "www.google.com"])
    }

    @Test func wwwAndBareFormsBothCovered() {
        #expect(CredentialIdentities.suggestionDomains(["https://www.netflix.com"]) == ["netflix.com", "www.netflix.com"])
        #expect(CredentialIdentities.suggestionDomains(["github.com"]) == ["github.com", "www.github.com"])
    }

    @Test func countryEndings() {
        #expect(CredentialIdentities.registrableDomain("netbanking.hdfcbank.co.in") == "hdfcbank.co.in")
        #expect(CredentialIdentities.registrableDomain("www.amazon.in") == "amazon.in")
        #expect(CredentialIdentities.registrableDomain("login.bbc.co.uk") == "bbc.co.uk")
        #expect(CredentialIdentities.registrableDomain("someone.github.io") == "someone.github.io")
    }

    @Test func appLinksAndJunkAreLeftOut() {
        #expect(CredentialIdentities.suggestionDomains(["androidapp://com.github.android", "otpauth://totp/x", "", "localhost"]).isEmpty)
    }

    @Test func duplicatesCollapse() {
        #expect(CredentialIdentities.suggestionDomains(["https://example.com", "https://www.example.com/login"]) ==
                ["example.com", "www.example.com"])
    }
}
