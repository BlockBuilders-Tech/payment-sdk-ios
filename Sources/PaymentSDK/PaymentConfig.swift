import Foundation

/// Configuration for initiating a payment session.
public struct PaymentConfig {

    /// Where the hosted checkout lives.
    ///
    /// The branch decides: `Test` opens portaltest.qredit.tech and `Production`
    /// opens portal.qredit.tech. This line is the only difference between the
    /// two. It is not a parameter, as in the Android SDK and the web widget.
    static let gatewayURL = "https://portaltest.qredit.tech/plugin/"

    /// What the gateway accepts as a version (`_captureClientVersion` in its
    /// nav.dart). It drops anything else without an error, and the backend
    /// would then get an empty or an older Client-Version, so a bad value is
    /// refused in ``validate()``. Android and the web widget apply the same
    /// rule.
    private static let clientVersionFormat = "^[A-Za-z0-9._+-]{1,32}$"

    public let ereference: String
    public let token: String

    /// The signing endpoint on your server. The checkout calls it before every
    /// request to get the request's signature.
    public let url: String

    public let lang: String

    /// The client version BlockBuilders registered for you. The gateway sends
    /// it as the `Client-Version` header on every backend call, and the
    /// backend refuses a version it does not know.
    ///
    /// Letters, digits and `. _ + -` only, up to 32 characters.
    public let clientVersion: String

    /// `clientVersion` has no default on purpose: code that does not pass it
    /// should fail to compile, not fail at the first payment.
    public init(
        ereference: String,
        token: String,
        url: String,
        lang: String = "en",
        clientVersion: String
    ) {
        self.ereference = ereference
        self.token = token
        self.url = url
        self.lang = lang
        self.clientVersion = clientVersion
    }

    /// Basic validation before launching the payment screen.
    /// Returns `nil` when the config is valid, or a message describing the problem.
    public func validate() -> String? {
        if ereference.trimmed.isEmpty { return "ereference is required" }
        if token.trimmed.isEmpty { return "token is required" }
        if url.trimmed.isEmpty { return "url is required" }

        guard let parsed = URL(string: url),
              let scheme = parsed.scheme,
              !scheme.isEmpty
        else {
            return "url is not a valid URL"
        }

        if clientVersion.trimmed.isEmpty { return "clientVersion is required" }

        guard clientVersion.trimmed.range(
            of: Self.clientVersionFormat,
            options: .regularExpression
        ) != nil else {
            return "clientVersion must be a version such as \"1.0.0\" "
                + "(letters, digits and . _ + - only, up to 32 characters)"
        }

        return nil // nil == valid
    }

    /// The config as query items appended to the gateway URL.
    public var queryItems: [URLQueryItem] {
        [
            URLQueryItem(name: "ereference", value: ereference),
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "url", value: url),
            URLQueryItem(name: "lang", value: lang),
            URLQueryItem(name: "clientVersion", value: clientVersion.trimmed)
        ]
    }
}

private extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
