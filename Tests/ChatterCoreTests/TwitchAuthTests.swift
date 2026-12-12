import XCTest
@testable import ChatterCore

final class TwitchAuthTests: XCTestCase {
    func testParseDeviceCodeJSON() {
        let json = """
        {
          "device_code": "dev_secret_123",
          "expires_in": 1800,
          "interval": 5,
          "user_code": "ABCD-EFGH",
          "verification_uri": "https://www.twitch.tv/activate?device-code=ABCDEFGH"
        }
        """
        let session = TwitchAuthService.parseDeviceCodeJSON(data: Data(json.utf8))
        XCTAssertNotNil(session)
        XCTAssertEqual(session?.deviceCode, "dev_secret_123")
        XCTAssertEqual(session?.userCode, "ABCD-EFGH")
        XCTAssertEqual(session?.verificationURI.host, "www.twitch.tv")
        XCTAssertEqual(session?.expiresIn, 1800)
        XCTAssertEqual(session?.interval, 5)
    }

    func testParseTokenAndValidationJSON() {
        let tokenJSON = """
        {
          "access_token": "tok_abc123",
          "refresh_token": "ref_xyz789",
          "expires_in": 14400,
          "scope": ["chat:read", "chat:edit", "user:read:follows"],
          "token_type": "bearer"
        }
        """
        let token = TwitchAuthService.parseTokenResponseJSON(data: Data(tokenJSON.utf8))
        XCTAssertEqual(token?.accessToken, "tok_abc123")
        XCTAssertEqual(token?.refreshToken, "ref_xyz789")
        XCTAssertEqual(token?.expiresIn, 14400)
        XCTAssertEqual(token?.scopes, ["chat:read", "chat:edit", "user:read:follows"])

        let validateJSON = """
        {
          "client_id": "pub_client_42",
          "login": "TestChatter",
          "scopes": ["chat:read", "chat:edit", "user:read:follows"],
          "user_id": "99887766",
          "expires_in": 13500
        }
        """
        let validated = TwitchAuthService.parseValidationJSON(data: Data(validateJSON.utf8))
        XCTAssertEqual(validated?.clientID, "pub_client_42")
        XCTAssertEqual(validated?.login, "testchatter")
        XCTAssertEqual(validated?.userID, "99887766")
        XCTAssertEqual(validated?.expiresIn, 13500)
    }

    func testParseFollowedLiveStreamsJSON() {
        let json = """
        {
          "data": [
            {
              "id": "501234",
              "user_id": "12345",
              "user_login": "Caedrel",
              "user_name": "Caedrel",
              "game_name": "League of Legends",
              "title": "Worlds Costream!",
              "viewer_count": 48200,
              "started_at": "2026-12-12T03:00:00Z"
            }
          ]
        }
        """
        let streams = TwitchAuthService.parseFollowedStreamsJSON(data: Data(json.utf8))
        XCTAssertEqual(streams.count, 1)
        XCTAssertEqual(streams[0].login, "caedrel")
        XCTAssertEqual(streams[0].displayName, "Caedrel")
        XCTAssertEqual(streams[0].gameName, "League of Legends")
        XCTAssertEqual(streams[0].formattedViewers, "48.2K")
        XCTAssertNotNil(streams[0].startedAt)
    }

    func testTokenBundleRefreshTimingAndLegacyAccountDecoding() throws {
        let now = Date()
        let expiringSoon = TwitchTokenBundle(
            accessToken: "a",
            refreshToken: "r",
            clientID: "cid",
            expiresAt: now.addingTimeInterval(600)
        )
        XCTAssertTrue(expiringSoon.canAutoRefresh)
        XCTAssertTrue(expiringSoon.needsRefresh(within: 1200, now: now))

        let fresh = TwitchTokenBundle(
            accessToken: "a",
            refreshToken: "r",
            clientID: "cid",
            expiresAt: now.addingTimeInterval(7200)
        )
        XCTAssertFalse(fresh.needsRefresh(within: 1200, now: now))

        let manualOnly = TwitchTokenBundle(accessToken: "a")
        XCTAssertFalse(manualOnly.canAutoRefresh)
        XCTAssertFalse(manualOnly.effectiveCanAutoRefresh(fallbackClientID: "cid"))

        // Bundle missing clientID still supports auto-refresh when fallback Client ID is stored on account/settings
        let missingCIDBundle = TwitchTokenBundle(
            accessToken: "a",
            refreshToken: "r",
            clientID: nil,
            expiresAt: now.addingTimeInterval(25 * 60)
        )
        XCTAssertFalse(missingCIDBundle.canAutoRefresh)
        XCTAssertTrue(missingCIDBundle.effectiveCanAutoRefresh(fallbackClientID: "fallback_cid"))
        XCTAssertEqual(missingCIDBundle.effectiveClientID(fallback: "fallback_cid"), "fallback_cid")
        XCTAssertTrue(missingCIDBundle.needsRefresh(within: 30 * 60, now: now))

        // Legacy TwitchAccount JSON without authMethod/clientID/tokenExpiresAt/scopes decodes cleanly
        let legacyJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "username": "LegacyUser",
          "displayName": "LegacyUser",
          "userID": "42",
          "isAnonymous": false
        }
        """
        let decoded = try JSONDecoder().decode(TwitchAccount.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.username, "legacyuser")
        XCTAssertEqual(decoded.authMethod, .manualToken)
        XCTAssertNil(decoded.clientID)
        XCTAssertTrue(decoded.scopes.isEmpty)

        // Official Helix /helix/channels/followed date parsing
        let followJSON = """
        {
          "total": 1,
          "data": [
            {
              "broadcaster_id": "92038375",
              "broadcaster_login": "caedrel",
              "broadcaster_name": "Caedrel",
              "followed_at": "2023-05-14T18:22:10Z"
            }
          ]
        }
        """
        XCTAssertNotNil(TwitchAuthService.parseUserFollowDateJSON(data: Data(followJSON.utf8)))
    }
}
