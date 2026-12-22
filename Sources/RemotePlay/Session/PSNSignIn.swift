// SPDX-License-Identifier: AGPL-3.0-only
// Sony sign-in: the OAuth code exchange and token refresh for local pairing and internet Remote Play.
import Foundation

package enum PSNSignIn {
    // Public Remote Play client credentials used by chiaki-ng and PXPlay's documented flow.
    private static let clientID = "ba495a24-818c-472b-b12d-ff231c1b5745"
    private static let clientSecret = "mvaiZkRsAsI1IBkY"
    private static let redirect = "https://remoteplay.dl.playstation.net/remoteplay/redirect"
    private static let tokenURL = URL(string: "https://auth.api.sonyentertainmentnetwork.com/2.0/oauth/token")!
    private static let basicAuthorization = "Basic " + Data("\(clientID):\(clientSecret)".utf8).base64EncodedString()
    /// RFC 3986 unreserved characters: everything else is percent-escaped (a '+' in a form value would
    /// otherwise arrive as a space).
    private static let unreserved = CharacterSet.alphanumerics.union(.init(charactersIn: "-._~"))
    static let scope = "psn:clientapp referenceDataService:countryConfig.read pushNotification:webSocket.desktop.connect sessionManager:remotePlaySession.system.update"
    static let clientDeviceID: String = {
        let key = DefaultsKey.psnClientDeviceID
        if let saved = UserDefaults.standard.string(forKey: key), saved.count == 48, saved.allSatisfy({ $0.isASCII && $0.isHexDigit }) { return saved }
        let generated = "0000000700410080" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        UserDefaults.standard.set(generated, forKey: key)
        return generated
    }()

    package static let loginURL: URL = {
        var components = URLComponents(string: "https://auth.api.sonyentertainmentnetwork.com/2.0/oauth/authorize")!
        components.queryItems = [
            .init(name: "service_entity", value: "urn:service-entity:psn"),
            .init(name: "response_type", value: "code"),
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "scope", value: scope),
            .init(name: "duid", value: clientDeviceID),
            .init(name: "request_locale", value: "en_US"),
            .init(name: "ui", value: "pr"),
            .init(name: "service_logo", value: "ps"),
            .init(name: "layout_type", value: "popup"),
            .init(name: "smcid", value: "remoteplay"),
            .init(name: "prompt", value: "always"),
            .init(name: "PlatformPrivacyWs1", value: "minimal"),
        ]
        return components.url!
    }()

    enum Failure: LocalizedError {
        case noCode, http(Int), badResponse, signInRequired, differentAccount
        var errorDescription: String? {
            switch self {
            case .noCode: "Sign-in did not return a code. Try again."
            case let .http(code): "Sony's server answered with error \(code). Please try again."
            case .badResponse: "Sony's answer did not contain valid sign-in details."
            case .signInRequired: "Sign in with PlayStation in Settings › Stream › Internet Play."
            case .differentAccount: "Sign in with the same PlayStation account used to pair this PS5."
            }
        }
    }

    /// The one-time code if `url` is the Remote Play redirect, else nil.
    package static func code(fromRedirect url: URL) -> String? {
        guard url.scheme == "https", url.host == "remoteplay.dl.playstation.net",
              url.path == "/remoteplay/redirect", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value,
              !code.isEmpty else { return nil }
        return code
    }

    package struct Account {
        /// Base64 of the 8-byte little-endian user id.
        package let accountIDBase64: String
        package let onlineID: String?
        var authorization: PSNAuthorization? = nil
    }

    /// Exchanges the redirect code for tokens, then asks for the account they belong to.
    package static func accountID(code: String) async throws -> Account {
        var tokenRequest = URLRequest(url: tokenURL)
        tokenRequest.httpMethod = "POST"
        tokenRequest.setValue(basicAuthorization, forHTTPHeaderField: "Authorization")
        tokenRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        func formEncoded(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value }
        tokenRequest.httpBody = Data(
            "grant_type=authorization_code&code=\(formEncoded(code))&redirect_uri=\(formEncoded(redirect))&scope=\(formEncoded(scope))".utf8)
        tokenRequest.timeoutInterval = 30
        let session = URLSession(configuration: .ephemeral)
        let (tokenData, tokenResponse) = try await session.data(for: tokenRequest)
        try check(tokenResponse)
        guard let tokens = try JSONSerialization.jsonObject(with: tokenData) as? [String: Any],
            let token = tokens["access_token"] as? String,
            let escaped = token.addingPercentEncoding(withAllowedCharacters: unreserved),
            let accountURL = URL(string: tokenURL.absoluteString + "/" + escaped)
        else { throw Failure.badResponse }

        // GET <token endpoint>/<quoted token>, built as a string so the token is escaped exactly once.
        var accountRequest = URLRequest(url: accountURL)
        accountRequest.timeoutInterval = 30
        accountRequest.setValue(basicAuthorization, forHTTPHeaderField: "Authorization")
        let (accountData, accountResponse) = try await session.data(for: accountRequest)
        try check(accountResponse)
        let json = try JSONSerialization.jsonObject(with: accountData) as? [String: Any]
        let rawUserID = json?["user_id"]
        guard let userID = (rawUserID as? String).flatMap(UInt64.init) ?? (rawUserID as? NSNumber)?.uint64Value else {
            throw Failure.badResponse
        }
        var littleEndianUserID = userID.littleEndian
        let accountID = Data(bytes: &littleEndianUserID, count: 8).base64EncodedString()
        let onlineID = json?["online_id"] as? String
        let authorization = try parseAuthorization(tokens, accountID: accountID, onlineID: onlineID)
        return Account(accountIDBase64: accountID, onlineID: onlineID, authorization: authorization)
    }

    static func parseAuthorization(_ json: [String: Any], accountID: String, onlineID: String?, now: Date = Date()) throws -> PSNAuthorization {
        guard let access = json["access_token"] as? String, !access.isEmpty,
              let refresh = json["refresh_token"] as? String, !refresh.isEmpty,
              let expires = json["expires_in"] as? NSNumber, expires.doubleValue.isFinite,
              expires.doubleValue > 0, expires.doubleValue < 31_536_000 else { throw Failure.badResponse }
        return PSNAuthorization(accessToken: access, refreshToken: refresh,
            expiresAt: now.addingTimeInterval(expires.doubleValue), accountIDBase64: accountID, onlineID: onlineID)
    }

    static func refresh(_ current: PSNAuthorization) async throws -> PSNAuthorization {
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue(basicAuthorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let encoded = current.refreshToken.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        request.httpBody = Data("grant_type=refresh_token&refresh_token=\(encoded)".utf8)
        let session = URLSession(configuration: .ephemeral)
        let (data, response) = try await session.data(for: request)
        try check(response)
        guard var json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.badResponse }
        if json["refresh_token"] == nil { json["refresh_token"] = current.refreshToken }
        return try parseAuthorization(json, accountID: current.accountIDBase64, onlineID: current.onlineID)
    }

    private static func check(_ response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure.http(status) }
    }
}
