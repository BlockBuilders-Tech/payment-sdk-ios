# PaymentSDK — iOS (Swift Package)

iOS port of the payment SDK. Same gateway, same `payment-result` JS bridge
contract, same result types as the Android and Flutter versions.

```
PaymentSDK-iOS/
├── Package.swift
├── README.md
└── Sources/PaymentSDK/
    ├── PaymentConfig.swift
    ├── PaymentResult.swift
    ├── PaymentViewController.swift
    └── PaymentSDK.swift
```

Requires iOS 13+. No third-party dependencies.

---

## Use it

```swift
import PaymentSDK

PaymentSDK.startPayment(
    from: self,
    config: PaymentConfig(
        ereference: "ORDER_123",
        token: "your_token",
        url: "https://your-server.com/sign",
        lang: "en",
        clientVersion: "your_client_version"
    )
) { result in
    switch result.status {
    case .success: print("Paid:", result.transactionId ?? "", result.amount ?? "")
    case .cancel:  print("Cancelled")
    case .error:   print("Error:", result.message ?? "")
    case .pending: break   // not normally delivered — screen stays open
    }
}
```

Or with async/await:
```swift
let result = await PaymentSDK.startPayment(from: self, config: config)
```

`url` is the signing endpoint on **your** server. Before every request, the
checkout POSTs `{ "body", "msgId" }` to it and expects `{ "signature" }` back. It
must be on HTTPS and allow the gateway's origin (CORS).

`clientVersion` is required. It is the client version BlockBuilders registered
for you: the checkout sends it as the `Client-Version` header on every request,
and the backend refuses one it does not know. Letters, digits and `. _ + -`
only, up to 32 characters. An empty or invalid value returns an error result
(`Invalid config: …`) and the payment screen does not open.

No `Info.plist` changes needed — the gateway is HTTPS, so App Transport
Security is satisfied out of the box.

Confirm a payment on your server before you deliver the order. The result in the
app is for the screen, not proof of payment.

### Leaving the payment screen

The Close button asks the checkout first. After a payment has gone through it
returns `.success`, also from the receipt; before that it returns `.cancel`. A
checkout that does not answer within 1.5 seconds is a `.cancel` too, so the
payer can always leave.

---

## Upgrading from 1.x to 2.0.0

- `PaymentConfig` has a new required parameter, `clientVersion:`. It comes last,
  after `lang:`.
- `serverURL:` and `PaymentConfig.defaultServerURL` are gone. The package
  decides which gateway opens, as in the Android SDK and the web widget. See
  [Branches](#branches).

**Security:** a payment result is now taken only from the gateway's own page. An
embedded frame could copy the gateway's marker, or open an old `payment-success`
link, and end the session with a result of its own. Those links are gone; no
gateway uses them.

Also fixed: closing the screen after a payment reported `.cancel`, the title
was unreadable in apps that style their navigation bars, and a `+` in the token
or any other value reached the checkout as a space.

The `.cancel` message has changed from "Payment cancelled by user" to *"The
customer closed the payment screen before completing the payment. The payment
request was not cancelled."* Closing the screen cancels nothing on the backend.

---

## Branches

| Branch | Opens |
| --- | --- |
| `Test` | `https://portaltest.qredit.tech/plugin/` |
| `Production` | `https://portal.qredit.tech/plugin/` |

`gatewayURL` in `PaymentConfig.swift` is the only line that differs. Make every
change on `Test`, then merge `Test` into `Production`; the merge leaves that line
alone.

To try a change in an app before it is released, point the app at the branch:

```swift
.package(url: "https://github.com/BlockBuilders-Tech/payment-sdk-ios.git", branch: "Test")
```

---

## Publish it

iOS is much simpler than Android here: **Swift Package Manager resolves straight
from Git tags.** There is no registry, no account, no signing, no upload, and
no propagation delay. Merchants need no tokens.

1. The repo is `github.com/BlockBuilders-Tech/payment-sdk-ios`
   (`Package.swift` must be at the repo root).
2. Tag it:
   ```bash
   git tag 1.0.0
   git push origin 1.0.0
   ```

That's the whole release. Merchants add it in Xcode via
**File → Add Package Dependencies →** paste the repo URL, or in their own
`Package.swift`:

```swift
.package(url: "https://github.com/BlockBuilders-Tech/payment-sdk-ios.git", from: "2.0.0")
```

A **private** repo works identically — merchants just need read access to it;
Xcode uses their existing Git credentials.

---

## Checking it builds

`codemagic.yaml` builds the package for iOS on every push and tag.

This is verification, not publication — see above, a tag *is* the release. It
earns its place for a different reason: this package is developed on Windows,
where there is no Swift compiler and no Xcode, so without a macOS runner the
first person to discover it does not compile is a merchant.

One trap it encodes: **`swift build` is the wrong command here.** On a macOS
runner it targets macOS, `PaymentViewController` imports UIKit, and the build
fails with `no such module 'UIKit'` — which reads like a broken package rather
than a toolchain mismatch. The workflow names an iOS destination instead, and
builds for device and simulator separately, since a package can pass one and
fail the other.

It also writes out the public API surface as a build artifact. Diff it between
two builds to tell a MINOR release from a MAJOR one instead of guessing.

---

## Versioning

The Git tag *is* the version — there's no version string in any file to keep in
sync. Same semver rules as the Android SDK:

| Change | Bump |
| --- | --- |
| Bug fix | `1.0.0 → 1.0.1` |
| New feature, existing code still compiles | `1.0.1 → 1.1.0` |
| Merchant code breaks | `1.1.0 → 2.0.0` |

`from: "1.0.0"` means "any 1.x", so merchants pick up your patches and minors
automatically but never a breaking 2.0.

Swift-specific breaking changes worth watching, both of which mirror Kotlin:

- **Adding a case to `PaymentStatus` breaks every exhaustive `switch`** a
  merchant wrote. That's a MAJOR bump.
- **Adding an `init` parameter without a default value** is MAJOR. With a
  default, it's MINOR.

And the same golden rule: never move a tag that's already published. Merchants'
`Package.resolved` files pin the commit hash, so a moved tag causes checksum
mismatches. Broke `1.0.1`? Ship `1.0.2`.

---

## Notes

- **Bridge injection is automatic.** On Android the bridge is re-injected
  manually on every `onPageFinished`. WebKit's `WKUserScript` does that for you
  on every navigation, including the gateway's internal ones.
- **Gateway compatibility shim.** The bridge installs `window.PaymentChannel`
  pointing at `webkit.messageHandlers`, so gateway JS written for the Android
  bridge works unchanged.
- **Swipe-to-dismiss is disabled by default** so an accidental swipe can't kill
  a transaction. Pass `allowSwipeToDismiss: true` to change that.
- **The gateway URL** is `gatewayURL` in `PaymentConfig.swift`, and is set by the
  branch. See [Branches](#branches).
- **`fromJSON`** makes the same assumptions as the Kotlin version: fields it
  does not map land in `extras`. If your real payload differs, both platforms
  need the same edit.
