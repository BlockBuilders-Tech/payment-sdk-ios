import UIKit
import WebKit

/// The payment screen. Loads the gateway in a `WKWebView` and listens for the
/// result on two transports (see `bridgeScript`).
public final class PaymentViewController: UIViewController {

    // MARK: - Constants

    private static let channelName = "PaymentChannel"

    /// The marker the gateway puts on everything it posts
    /// (`MerchantPaymentCallback.sourceId`). Part of the gateway's public
    /// contract — it does not change.
    private static let gatewaySource = "qredit-payment-gateway"

    private static let gatewayAddress = URLComponents(string: PaymentConfig.gatewayURL)

    /// `scheme://host` of the gateway, as `location.origin` writes it.
    private static let gatewayOrigin =
        "\(gatewayAddress?.scheme ?? "")://\(gatewayAddress?.host ?? "")"

    /// Asks the gateway what closing the screen means right now. `true` in
    /// return: it dealt with it. The name is part of the gateway's contract
    /// (`HostBack` in its source), shared with the Android SDK.
    private static let closeQuestion =
        "typeof window.qreditCheckoutBack === 'function'"
        + " && window.qreditCheckoutBack(true) === true"

    /// How long the page gets to answer ``closeQuestion`` before we cancel.
    private static let gatewayAnswerTimeout: TimeInterval = 1.5

    /// Title and close button. Matches the gateway's own header and Android.
    private static let headerInk = UIColor(
        red: 15 / 255, green: 23 / 255, blue: 42 / 255, alpha: 1
    )

    /// Listens on BOTH transports the gateway may use:
    ///
    ///  1. `payment-result` CustomEvent — the SDK/WebView path.
    ///  2. `postMessage` — the same path paymentwidget.js uses on the web.
    ///     Inside a WKWebView there is no parent frame, so the gateway's
    ///     `window.parent.postMessage(...)` lands back on this window.
    ///
    /// Listening to both means one gateway build drives web, Android and iOS
    /// with no user-agent branching. Duplicate payloads are de-duped here.
    ///
    /// Only the gateway may end the session, so the script does nothing on any
    /// other page, such as a bank's or Sadad Gate's own.
    ///
    /// WebKit injects this on every navigation automatically, so unlike Android
    /// there is no manual re-injection.
    private static let bridgeScript = """
    (function() {
      if (window.location.origin !== '\(gatewayOrigin)') return;
      if (window.__paymentBridgeInstalled) return;
      window.__paymentBridgeInstalled = true;

      var lastPayload = null;

      function post(payload) {
        try {
          window.webkit.messageHandlers.\(channelName).postMessage(payload);
        } catch (err) {
          console.error('PaymentSDK bridge error:', err);
        }
      }

      // Shim so gateway code written for the Android bridge works unchanged.
      if (!window.PaymentChannel) {
        window.PaymentChannel = { postMessage: post };
      }

      function forward(raw, requireSource) {
        if (!raw) return;
        var d = raw;
        if (typeof d === 'string') {
          try { d = JSON.parse(d); } catch (e) { return; }
        }
        if (!d || typeof d.status !== 'string') return;

        // `message` is a shared channel: CyberSource's card form posts its own
        // events on it, some with a `status` of their own. Only the gateway's
        // carry its marker, so anything without it is not a payment result.
        // The marker is no secret, so the listener below also checks that the
        // message comes from this window and not from an embedded frame.
        if (requireSource && d.source !== '\(gatewaySource)') return;

        var s = JSON.stringify(d);
        if (s === lastPayload) return;   // de-dupe both transports
        lastPayload = s;
        post(s);
      }

      window.addEventListener('payment-result', function(e) {
        forward(e.detail, false);   // ours alone: nothing else dispatches it
      });

      window.addEventListener('message', function(e) {
        if (e.source === window) forward(e.data, true);
      });
    })();
    """

    // MARK: - State

    private let config: PaymentConfig
    private let callbacks: PaymentCallbacks
    private var didFinish = false
    private var didFireOnLoad = false
    private var isAskingGateway = false

    // MARK: - Views

    private var webView: WKWebView!
    private let spinner = UIActivityIndicatorView(style: .large)
    private let errorContainer = UIStackView()
    private let errorDetail = UILabel()

    // MARK: - Init

    public init(config: PaymentConfig, callbacks: PaymentCallbacks) {
        self.config = config
        self.callbacks = callbacks
        super.init(nibName: nil, bundle: nil)
    }

    /// Convenience for callers that only care about the terminal result.
    public convenience init(
        config: PaymentConfig,
        onFinish: @escaping (PaymentResult) -> Void
    ) {
        self.init(config: config, callbacks: PaymentCallbacks(onFinish: onFinish))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported — use init(config:callbacks:)")
    }

    deinit {
        // The user content controller retains message handlers strongly.
        webView?.configuration.userContentController
            .removeScriptMessageHandler(forName: Self.channelName)
    }

    // MARK: - Lifecycle

    public override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = .systemBackground

        setupHeader()
        setupWebView()
        setupOverlays()

        if let validationError = config.validate() {
            finish(with: .error(message: "Invalid config: \(validationError)"))
            return
        }

        loadPayment()
    }

    // MARK: - Setup

    /// Dark text on white, whatever the host app does.
    ///
    /// An app that styles its bars through `UINavigationBar.appearance()` had
    /// its colours applied here too, and white titles meant for a coloured bar
    /// came out white on white. An appearance set on the item wins over that.
    private func setupHeader() {
        overrideUserInterfaceStyle = .light
        title = "Payment"
        navigationItem.largeTitleDisplayMode = .never

        let close = UIBarButtonItem(
            barButtonSystemItem: .close,
            target: self,
            action: #selector(closeTapped)
        )
        close.tintColor = Self.headerInk
        navigationItem.leftBarButtonItem = close

        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = .white
        appearance.titleTextAttributes = [.foregroundColor: Self.headerInk]

        navigationItem.standardAppearance = appearance
        navigationItem.compactAppearance = appearance
        navigationItem.scrollEdgeAppearance = appearance
    }

    private func setupWebView() {
        let controller = WKUserContentController()

        // WeakScriptMessageHandler avoids the retain cycle:
        // controller -> handler -> self -> webView -> controller
        controller.add(
            WeakScriptMessageHandler(delegate: self),
            name: Self.channelName
        )

        controller.addUserScript(
            WKUserScript(
                source: Self.bridgeScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller

        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self

        // The gateway is a fixed, full-height page that scrolls inside itself,
        // so the web view's own scroll view has nothing to scroll. Left to
        // bounce, a drag that reaches the end of the card form rubber-bands
        // the whole checkout instead of stopping.
        webView.scrollView.bounces = false

        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)

        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func setupOverlays() {
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)

        let title = UILabel()
        title.text = "Something went wrong"
        title.font = .preferredFont(forTextStyle: .headline)
        title.textAlignment = .center

        errorDetail.font = .preferredFont(forTextStyle: .body)
        errorDetail.textColor = .secondaryLabel
        errorDetail.textAlignment = .center
        errorDetail.numberOfLines = 0

        let retry = UIButton(type: .system)
        retry.setTitle("Retry", for: .normal)
        retry.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)

        errorContainer.axis = .vertical
        errorContainer.spacing = 12
        errorContainer.alignment = .center
        errorContainer.isHidden = true
        errorContainer.backgroundColor = .systemBackground
        errorContainer.isLayoutMarginsRelativeArrangement = true
        errorContainer.layoutMargins = UIEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        errorContainer.translatesAutoresizingMaskIntoConstraints = false

        [title, errorDetail, retry].forEach { errorContainer.addArrangedSubview($0) }
        view.addSubview(errorContainer)

        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),

            errorContainer.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            errorContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }

    // MARK: - Loading

    private func loadPayment() {
        guard var components = URLComponents(string: PaymentConfig.gatewayURL) else {
            finish(with: .error(message: "Invalid gateway URL"))
            return
        }

        // Cache-buster, same as the web widget's `_t` param — stops WebKit
        // serving a stale gateway page.
        let cacheBuster = URLQueryItem(
            name: "_t",
            value: String(Int(Date().timeIntervalSince1970 * 1000))
        )
        components.queryItems = config.queryItems + [cacheBuster]

        // URLComponents leaves `+` as it is, and the gateway reads a bare `+`
        // in a query as a space. A clientVersion such as "1.0.0+5", or a token
        // with a `+` in it, would arrive changed.
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")

        guard let url = components.url else {
            finish(with: .error(message: "Could not build gateway URL"))
            return
        }

        errorContainer.isHidden = true
        webView.load(URLRequest(url: url))
    }

    // MARK: - Actions

    /// Lets the gateway answer the close button, and cancels when it has
    /// nothing to say.
    ///
    /// Only the page knows where the payer is. Once a payment has gone
    /// through, leaving is a success and not a cancel; the page then sends that
    /// result itself, through ``handleBridgeMessage(_:)``.
    ///
    /// A gateway without the function, an error page and a page that does not
    /// answer in time all end in a cancel, so the payer can always leave.
    @objc private func closeTapped() {
        guard !didFinish, !isAskingGateway else { return }
        isAskingGateway = true

        perform(
            #selector(gatewayDidNotAnswer),
            with: nil,
            afterDelay: Self.gatewayAnswerTimeout
        )

        webView.evaluateJavaScript(Self.closeQuestion) { [weak self] answer, _ in
            guard let self = self, self.isAskingGateway else { return }
            self.stopAskingGateway()
            if (answer as? Bool) != true {
                self.finish(with: .cancel())
            }
        }
    }

    @objc private func gatewayDidNotAnswer() {
        stopAskingGateway()
        finish(with: .cancel())
    }

    private func stopAskingGateway() {
        isAskingGateway = false
        NSObject.cancelPreviousPerformRequests(
            withTarget: self,
            selector: #selector(gatewayDidNotAnswer),
            object: nil
        )
    }

    @objc private func retryTapped() {
        loadPayment()
    }

    // MARK: - Result delivery

    private func showError(_ description: String) {
        spinner.stopAnimating()
        errorDetail.text = description
        errorContainer.isHidden = false

        // The web widget routes iframe-load failures to onError too. NOT
        // terminal — the user can still tap Retry.
        callbacks.onError?(.error(message: description))
    }

    /// Dispatches callbacks, dismisses, and delivers the terminal result (once).
    private func finish(with result: PaymentResult) {
        guard !didFinish else { return }
        didFinish = true
        stopAskingGateway()

        switch result.status {
        case .success:
            callbacks.onSuccess?(result)
        case .cancel:
            callbacks.onCancel?(result)
        case .error:
            // Web fires both onFail and onError for a failed payment.
            callbacks.onFail?(result)
            callbacks.onError?(result)
        case .pending:
            callbacks.onPending?(result)
        }

        // Annotated and multi-line, both deliberately. `onFinish?(result)` is
        // optional chaining, so it evaluates to Void? — and as the single
        // expression of a closure that made the whole thing infer as
        // `() -> Void?`, which `dismiss(completion:)` will not take. A
        // statement body returns Void and the optional result is discarded.
        let deliver: () -> Void = { [callbacks] in
            callbacks.onFinish?(result)
        }

        if let presenting = presentingViewController {
            presenting.dismiss(animated: true, completion: deliver)
        } else {
            navigationController?.popViewController(animated: true)
            deliver()
        }
    }

    /// Diagnostics, debug builds only.
    ///
    /// A published SDK writing to a merchant's console is noise they did not
    /// ask for and cannot switch off. `#if DEBUG` follows the package's own
    /// build configuration, so this is compiled out of their release builds
    /// while staying available while developing against the SDK.
    private func log(_ message: String) {
        #if DEBUG
        print("PaymentSDK: \(message)")
        #endif
    }

    /// Whether a page is the gateway. Others, such as a bank's or Sadad Gate's
    /// own, can be the main page for a while and must not send a result.
    fileprivate static func isGateway(_ origin: WKSecurityOrigin) -> Bool {
        origin.protocol == gatewayAddress?.scheme && origin.host == gatewayAddress?.host
    }

    /// Called by the JS bridge.
    fileprivate func handleBridgeMessage(_ body: Any) {
        guard let raw = body as? String,
              let result = PaymentResult.fromJSON(raw)
        else {
            log("failed to parse JS message")
            return
        }

        // `pending` is NOT terminal — keep the screen open so the user sees the
        // gateway's processing view. Same as the web widget's onPending.
        if result.isPending {
            log("status pending — staying on screen")
            callbacks.onPending?(result)
            return
        }

        finish(with: result)
    }
}

// MARK: - WKNavigationDelegate

extension PaymentViewController: WKNavigationDelegate {

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        spinner.startAnimating()
        errorContainer.isHidden = true
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        spinner.stopAnimating()

        // Mirrors the web widget's onLoad, which fires once per init.
        if !didFireOnLoad {
            didFireOnLoad = true
            callbacks.onLoad?()
        }
    }

    public func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        handleNavigationError(error)
    }

    public func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        handleNavigationError(error)
    }

    private func handleNavigationError(_ error: Error) {
        // A load that another one replaces is reported as cancelled. That is
        // not a failure.
        let nsError = error as NSError
        guard nsError.code != NSURLErrorCancelled else {
            spinner.stopAnimating()
            return
        }
        showError(nsError.localizedDescription)
    }
}

// MARK: - JS bridge plumbing

/// `WKUserContentController` retains its message handlers strongly, which would
/// otherwise keep the view controller alive forever. This proxy breaks the cycle.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {

    private weak var delegate: PaymentViewController?

    init(delegate: PaymentViewController) {
        self.delegate = delegate
        super.init()
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        // Every frame can reach this handler, CyberSource's included. A payment
        // result only ever comes from the gateway itself, in the main frame:
        // nothing an embedded frame or an outside page posts may end the
        // session.
        guard message.frameInfo.isMainFrame,
              PaymentViewController.isGateway(message.frameInfo.securityOrigin)
        else { return }
        delegate?.handleBridgeMessage(message.body)
    }
}