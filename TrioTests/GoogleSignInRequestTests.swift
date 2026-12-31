import Foundation
import Testing
@testable import Trio

@Suite("FoodFinder Google Drive sign-in") struct GoogleSignInRequestTests {
    private let clientID = AIInsights.GoogleClientID("12-ab.apps.googleusercontent.com")!

    @Test("Builds without a client ID have no Google Drive") func missingClientID() {
        #expect(AIInsights.GoogleClientID(nil) == nil)
        #expect(AIInsights.GoogleClientID("") == nil)
        #expect(AIInsights.GoogleClientID("$(GOOGLE_DRIVE_CLIENT_ID)") == nil)
    }

    @Test("The redirect uses the reversed client ID") func redirect() {
        #expect(clientID.redirectURI == "com.googleusercontent.apps.12-ab:/oauth2redirect")
    }

    @Test("The challenge matches the example in RFC 7636") func challenge() {
        let request = AIInsights.GoogleSignInRequest(
            clientID: clientID,
            verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
            state: "state"
        )
        #expect(request.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test("Only an answer to this request is accepted") func callback() throws {
        let request = AIInsights.GoogleSignInRequest(clientID: clientID, verifier: "verifier", state: "state")
        let answer = clientID.redirectURI + "?state=state&code=4%2Fabc"
        #expect(try request.code(from: #require(URL(string: answer))) == "4/abc")
        for refused in ["?state=other&code=1", "?state=state&error=access_denied", "?code=1"] {
            #expect(throws: AIInsights.GoogleDriveError.signInFailed) {
                try request.code(from: #require(URL(string: clientID.redirectURI + refused)))
            }
        }
    }
}
