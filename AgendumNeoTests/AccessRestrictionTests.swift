import Testing
import Foundation
@testable import AgendumNeo

@Suite("AccessRestriction")
struct AccessRestrictionTests {

    @Test("Absent or empty header is not a restriction")
    func absentHeader() {
        #expect(AccessRestriction.parse(ssoHeader: nil) == nil)
        #expect(AccessRestriction.parse(ssoHeader: "") == nil)
        #expect(AccessRestriction.parse(ssoHeader: "   ") == nil)
    }

    @Test("partial-results header parses to ssoPartialResults")
    func partialResults() {
        let r = AccessRestriction.parse(ssoHeader: "partial-results; organizations=12345,67890")
        #expect(r == .ssoPartialResults)
        #expect(r?.authorizationURL == nil)
    }

    @Test("required header parses with its authorization URL")
    func requiredWithURL() {
        let header = "required; url=https://github.com/orgs/acme/sso?authorization_request=ABC123"
        let r = AccessRestriction.parse(ssoHeader: header)
        #expect(r == .ssoRequired(url: URL(string: "https://github.com/orgs/acme/sso?authorization_request=ABC123")))
        #expect(r?.authorizationURL?.absoluteString == "https://github.com/orgs/acme/sso?authorization_request=ABC123")
    }

    @Test("required header without a url still parses, URL nil")
    func requiredWithoutURL() {
        let r = AccessRestriction.parse(ssoHeader: "required")
        #expect(r == .ssoRequired(url: nil))
        #expect(r?.authorizationURL == nil)
    }

    @Test("Directive matching is case- and whitespace-insensitive")
    func looseDirective() {
        #expect(AccessRestriction.parse(ssoHeader: "  PARTIAL-RESULTS ; organizations=1") == .ssoPartialResults)
        #expect(AccessRestriction.parse(ssoHeader: "Required; URL=https://x.test/sso")
                == .ssoRequired(url: URL(string: "https://x.test/sso")))
    }

    @Test("Unknown directive is not a restriction")
    func unknownDirective() {
        #expect(AccessRestriction.parse(ssoHeader: "some-new-thing; foo=bar") == nil)
    }

    @Test("User-facing copy names the owner")
    func copyNamesOwner() {
        let r = AccessRestriction.ssoPartialResults
        #expect(r.title(owner: "acme").contains("acme"))
        #expect(r.detail(owner: "acme", wording: .ghCLI).contains("acme"))
        #expect(r.bannerText(owner: "acme", wording: .ghCLI).contains("acme"))
    }

    @Test("gh wording keeps the Mac copy unchanged")
    func ghWordingUnchanged() {
        #expect(AccessRestriction.ssoRequired(url: nil).detail(owner: "acme", wording: .ghCLI)
                == "Your GitHub CLI token isn't authorized for acme's SAML single sign-on, so its pull requests and issues are hidden. Authorize the token for acme, then refresh.")
        #expect(AccessRestriction.ssoPartialResults.detail(owner: "acme", wording: .ghCLI)
                == "Your GitHub CLI token isn't authorized for acme's SAML single sign-on, so its pull requests and issues are hidden. Authorize the token under GitHub Settings > Applications (or run `gh auth login` again and complete the SSO prompt), then refresh.")
        #expect(AccessRestriction.ssoPartialResults.bannerText(owner: "acme", wording: .ghCLI)
                == "Some acme results may be hidden. Your GitHub CLI token isn't authorized for its SAML single sign-on.")
    }
}
