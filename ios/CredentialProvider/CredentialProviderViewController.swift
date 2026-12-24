import AuthenticationServices
import LocalAuthentication
import UIKit

final class CredentialProviderViewController: ASCredentialProviderViewController, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate {
    private let destination = UILabel()
    private let message = UILabel()
    private let password = UITextField()
    private let submit = UIButton(type: .system)
    private let bio = UIButton(type: .system)
    private let table = UITableView(frame: .zero, style: .plain)
    private let cover = UIView()
    private var hosts = Set<String>()
    private var requested: FillIdentity?
    private var snapshot: CredentialSnapshot?
    private var rows: [FillAccount] = []
    private var authentication: LAContext?
    private var request = UUID()
    private var busy = false
    private var ended = false
    private var autoAuthenticate = false
    private var interfaceVisible = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.tintColor = .systemTeal
        let title = UILabel()
        title.text = "秘箱自动填充"
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        let cancel = UIButton(type: .system)
        cancel.setTitle("取消", for: .normal)
        cancel.addTarget(self, action: #selector(cancelRequest), for: .touchUpInside)
        let heading = UIStackView(arrangedSubviews: [title, UIView(), cancel])
        heading.alignment = .center
        destination.font = .preferredFont(forTextStyle: .subheadline)
        destination.numberOfLines = 2
        destination.adjustsFontForContentSizeCategory = true
        message.font = .preferredFont(forTextStyle: .body)
        message.numberOfLines = 0
        message.adjustsFontForContentSizeCategory = true
        password.placeholder = "主密码"
        password.accessibilityLabel = "主密码"
        password.isSecureTextEntry = true
        password.keyboardType = .asciiCapable
        password.autocorrectionType = .no
        password.autocapitalizationType = .none
        password.smartQuotesType = .no
        password.smartDashesType = .no
        password.textContentType = UITextContentType(rawValue: "")
        password.borderStyle = .roundedRect
        password.returnKeyType = .go
        password.delegate = self
        submit.configuration = .filled()
        submit.setTitle("用主密码解锁", for: .normal)
        submit.addTarget(self, action: #selector(unlockPassword), for: .touchUpInside)
        bio.setTitle("使用生物识别解锁", for: .normal)
        bio.addTarget(self, action: #selector(unlockBiometric), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [heading, destination, message, password, submit, bio])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        table.dataSource = self
        table.delegate = self
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 60
        table.tableFooterView = UIView()
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            password.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            table.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 4),
            table.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
        ])
        cover.frame = view.bounds
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.backgroundColor = .systemBackground
        cover.isHidden = true
        view.addSubview(cover)
        displayUnlock(false)
        NotificationCenter.default.addObserver(self, selector: #selector(conceal), name: .NSExtensionHostWillResignActive, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reveal), name: .NSExtensionHostDidBecomeActive, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cancelRequest), name: .NSExtensionHostDidEnterBackground, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        interfaceVisible = true
        tryAutomaticUnlock()
    }

    override func viewWillDisappear(_ animated: Bool) {
        interfaceVisible = false
        super.viewWillDisappear(animated)
    }

    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        begin(serviceIdentifiers, identity: nil)
    }

    override func provideCredentialWithoutUserInteraction(for credentialIdentity: ASPasswordCredentialIdentity) {
        cancel(.userInteractionRequired)
    }

    override func prepareInterfaceToProvideCredential(for credentialIdentity: ASPasswordCredentialIdentity) {
        begin([credentialIdentity.serviceIdentifier], identity: FillIdentity(id: credentialIdentity.recordIdentifier, user: credentialIdentity.user))
    }

    @available(iOS 17.0, *)
    override func provideCredentialWithoutUserInteraction(for credentialRequest: any ASCredentialRequest) {
        cancel(credentialRequest.type == .password ? .userInteractionRequired : .credentialIdentityNotFound)
    }

    @available(iOS 17.0, *)
    override func prepareInterfaceToProvideCredential(for credentialRequest: any ASCredentialRequest) {
        guard credentialRequest.type == .password else { cancel(.credentialIdentityNotFound); return }
        let identity = credentialRequest.credentialIdentity
        begin([identity.serviceIdentifier], identity: FillIdentity(id: identity.recordIdentifier, user: identity.user))
    }

    private func begin(_ identifiers: [ASCredentialServiceIdentifier], identity: FillIdentity?) {
        loadViewIfNeeded()
        clearSensitiveState()
        ended = false
        hosts = Set(identifiers.compactMap { CredentialDomain.host($0.identifier) })
        requested = identity
        destination.text = hosts.sorted().joined(separator: "、")
        guard !hosts.isEmpty else {
            message.text = "当前登录页面没有提供网站域名。"
            return
        }
        do {
            snapshot = try CredentialSnapshot.read()
            displayUnlock(true)
            message.text = "解锁秘箱，使用此网站的账户。"
            autoAuthenticate = snapshot?.biometric == true
            tryAutomaticUnlock()
        } catch {
            message.text = "请先在这台 iPhone 上打开并解锁秘箱，更新自动填充账户后再试。"
        }
    }

    private func tryAutomaticUnlock() {
        guard autoAuthenticate, interfaceVisible, view.window != nil, cover.isHidden,
              !busy, !ended else { return }
        autoAuthenticate = false
        unlockBiometric()
    }

    private func displayUnlock(_ enabled: Bool) {
        password.isHidden = !enabled
        submit.isHidden = !enabled
        bio.isHidden = !enabled || snapshot?.biometric != true
        table.isHidden = rows.isEmpty
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        unlockPassword()
        return false
    }

    @objc private func unlockPassword() {
        guard !busy, !ended, let file = snapshot else { return }
        autoAuthenticate = false
        guard let entered = password.text, !entered.isEmpty,
              entered.utf8.allSatisfy({ (32...126).contains($0) }) else {
            message.text = "请输入由英文、数字、半角符号或空格组成的主密码。"
            return
        }
        password.text = nil
        password.resignFirstResponder()
        let ticket = request, domains = hosts, target = requested
        setBusy(true)
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try file.unlock(password: entered, hosts: domains, identity: target)
                }.value
                accept(result, snapshot: file, ticket: ticket)
            } catch {
                failed(error, ticket: ticket)
            }
        }
    }

    @objc private func unlockBiometric() {
        guard interfaceVisible, cover.isHidden, !busy, !ended, let file = snapshot, file.biometric else { return }
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        context.localizedFallbackTitle = ""
        var availabilityError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &availabilityError) else {
            message.text = VaultBiometricFailure.describe(availabilityError).message
            context.invalidate()
            return
        }
        authentication = context
        let ticket = request, domains = hosts, target = requested
        setBusy(true)
        Task {
            defer {
                context.invalidate()
                if authentication === context { authentication = nil }
            }
            do {
                guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                       localizedReason: "解锁秘箱并自动填充此网站的账户") else {
                    throw LAError(.authenticationFailed)
                }
                guard ticket == request, !ended else { return }
                let result = try await Task.detached(priority: .userInitiated) {
                    try file.unlock(context: context, hosts: domains, identity: target)
                }.value
                accept(result, snapshot: file, ticket: ticket)
            } catch {
                failed(error, ticket: ticket)
            }
        }
    }

    private func setBusy(_ value: Bool) {
        busy = value
        password.isEnabled = !value
        submit.isEnabled = !value
        bio.isEnabled = !value
        if value { message.text = "正在解锁…" }
    }

    private func accept(_ matches: [FillAccount], snapshot: CredentialSnapshot, ticket: UUID) {
        guard ticket == request, !ended else { return }
        setBusy(false)
        guard snapshot == (try? CredentialSnapshot.read()) else { changed(); return }
        rows = matches
        displayUnlock(false)
        if requested != nil {
            guard matches.count == 1, let account = matches.first else { cancel(.credentialIdentityNotFound); return }
            fill(account)
        } else {
            table.reloadData()
            message.text = rows.isEmpty ? "没有匹配账户。请在秘箱账户中填写此域名的网址、用户名和密码。" : "选择要填充的账户"
        }
    }

    private func failed(_ error: Error, ticket: UUID) {
        guard request == ticket, !ended else { return }
        setBusy(false)
        let systemError = error as NSError
        switch error {
        case FillError.incorrectPassword: message.text = "主密码不正确，请重试。"
        case FillError.unavailableBiometrics: message.text = "请用主密码解锁，再到秘箱设置中重新启用生物识别。"
        case _ where systemError.domain == LAError.errorDomain || systemError.domain == NSOSStatusErrorDomain:
            message.text = VaultBiometricFailure.describe(systemError).message
        default: message.text = "无法读取账户。请打开并解锁秘箱，更新后再试。"
        }
    }

    private func changed() {
        clearSensitiveState()
        message.text = "账户刚刚更新，请取消后重新选择自动填充。"
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "account") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "account")
        let row = rows[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = row.username
        let domain = CredentialDomain.host(row.host) ?? ""
        content.secondaryText = row.label.isEmpty ? domain : "\(row.label) · \(domain)"
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard !ended, rows.indices.contains(indexPath.row), let file = snapshot else { return }
        guard file == (try? CredentialSnapshot.read()) else { changed(); return }
        fill(rows[indexPath.row])
    }

    private func fill(_ account: FillAccount) {
        guard !ended else { return }
        let credential = ASPasswordCredential(user: account.username, password: account.password)
        ended = true
        clearSensitiveState()
        extensionContext.completeRequest(withSelectedCredential: credential, completionHandler: nil)
    }

    @objc private func conceal() { cover.isHidden = false }
    @objc private func reveal() {
        cover.isHidden = true
        tryAutomaticUnlock()
    }
    @objc private func cancelRequest() { cancel(.userCanceled) }

    private func cancel(_ code: ASExtensionError.Code) {
        guard !ended else { return }
        ended = true
        clearSensitiveState()
        extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: code.rawValue))
    }

    private func clearSensitiveState() {
        request = UUID()
        authentication?.invalidate()
        authentication = nil
        autoAuthenticate = false
        snapshot = nil
        requested = nil
        hosts.removeAll()
        rows.removeAll()
        password.text = nil
        destination.text = nil
        message.text = nil
        table.reloadData()
        setBusy(false)
        displayUnlock(false)
    }
}
