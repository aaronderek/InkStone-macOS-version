#if os(macOS)
import AppKit
#else
import Foundation
#endif
import CommonCrypto
import LocalAuthentication
import Security

struct VaultConfig: Codable {
    var saltBase64: String
    var hashBase64: String
    var iterations: Int
    var touchIDEnabled: Bool
}

enum BiometricOutcome: Equatable {
    case succeeded
    case cancelled
    case fallback(String?)
}

final class VaultManager {
    private static let defaultIterations = 100_000
    private static let saltByteCount = 16
    private static let keyByteCount = 32

    let fileURL: URL
    private var config: VaultConfig?
    var biometricEvaluator: ((String, @escaping (BiometricOutcome) -> Void) -> Void)?

    init(directory: URL) {
        self.fileURL = directory.appendingPathComponent("vault.json")
        if let data = try? Data(contentsOf: fileURL),
            let decoded = try? JSONDecoder().decode(VaultConfig.self, from: data),
            !decoded.saltBase64.isEmpty,
            !decoded.hashBase64.isEmpty,
            decoded.iterations > 0
        {
            self.config = decoded
        }
    }

    var hasPassword: Bool {
        config != nil
    }

    var touchIDEnabled: Bool {
        config?.touchIDEnabled ?? false
    }

    var isBiometricsAvailable: Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    var biometryDisplayName: String {
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch context.biometryType {
        case .touchID: return "触控 ID"
        case .faceID: return "面容 ID"
        default: return "生物识别"
        }
    }

    func setPassword(_ password: String, enableTouchID: Bool) throws {
        guard !password.isEmpty else {
            throw InkError("密码不能为空。")
        }
        var salt = [UInt8](repeating: 0, count: Self.saltByteCount)
        let rngStatus = SecRandomCopyBytes(kSecRandomDefault, Self.saltByteCount, &salt)
        guard rngStatus == errSecSuccess else {
            throw InkError("无法生成安全随机盐值。")
        }
        let saltData = Data(salt)
        let derived = try deriveKey(password: password, salt: saltData, iterations: Self.defaultIterations)
        let next = VaultConfig(
            saltBase64: saltData.base64EncodedString(),
            hashBase64: derived.base64EncodedString(),
            iterations: Self.defaultIterations,
            touchIDEnabled: enableTouchID && isBiometricsAvailable
        )
        try persist(next)
        config = next
    }

    func verifyPassword(_ password: String) -> Bool {
        guard let config,
            !password.isEmpty,
            config.iterations > 0,
            let salt = Data(base64Encoded: config.saltBase64),
            let expected = Data(base64Encoded: config.hashBase64),
            !salt.isEmpty,
            expected.count == Self.keyByteCount,
            let derived = try? deriveKey(password: password, salt: salt, iterations: config.iterations),
            derived.count == expected.count
        else {
            return false
        }

        var diff: UInt8 = 0
        for i in 0..<expected.count {
            diff |= derived[i] ^ expected[i]
        }
        return diff == 0
    }

    func removePassword() throws {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        config = nil
    }

    func setTouchIDEnabled(_ enabled: Bool) throws {
        guard var current = config else {
            throw InkError("尚未设置保险箱密码。")
        }
        current.touchIDEnabled = enabled
        try persist(current)
        config = current
    }

    func evaluateBiometrics(reason: String, completion: @escaping (BiometricOutcome) -> Void) {
        if let biometricEvaluator {
            biometricEvaluator(reason, completion)
            return
        }
        let context = LAContext()
        context.localizedFallbackTitle = "输入密码"
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError) else {
            let message = authError?.localizedDescription
            DispatchQueue.main.async {
                completion(.fallback(message))
            }
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { success, error in
            let outcome: BiometricOutcome
            if success {
                outcome = .succeeded
            } else if let laError = error as? LAError {
                switch laError.code {
                case .userCancel, .appCancel, .systemCancel:
                    outcome = .cancelled
                case .userFallback:
                    outcome = .fallback(nil)
                default:
                    outcome = .fallback(error?.localizedDescription)
                }
            } else {
                outcome = .fallback(error?.localizedDescription)
            }
            DispatchQueue.main.async {
                completion(outcome)
            }
        }
    }

    func authenticateBiometrics(reason: String, completion: @escaping (Bool, String?) -> Void) {
        evaluateBiometrics(reason: reason) { outcome in
            switch outcome {
            case .succeeded:
                completion(true, nil)
            case .cancelled:
                completion(false, nil)
            case .fallback(let message):
                completion(false, message)
            }
        }
    }

    // MARK: - Native macOS Prompt Helpers

    #if os(macOS)
    func promptSetupPassword(over window: NSWindow?, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = hasPassword ? "更改保险箱密码" : "设置保险箱密码"
        alert.informativeText = "为受保护的画稿设置访问密码。密码将在本地通过 PBKDF2-HMAC-SHA256 加密校验。"
        alert.icon = symbol("lock.shield", 40, weight: .regular) ?? NSApp.applicationIconImage

        let container = FlippedContainer(frame: CGRect(x: 0, y: 0, width: 300, height: 108))
        let passwordField = NSSecureTextField(frame: CGRect(x: 0, y: 4, width: 300, height: 24))
        passwordField.placeholderString = "输入密码"
        let confirmField = NSSecureTextField(frame: CGRect(x: 0, y: 36, width: 300, height: 24))
        confirmField.placeholderString = "再次输入密码"
        passwordField.nextKeyView = confirmField

        let biometricsOK = isBiometricsAvailable
        var touchIDCheckbox: NSButton?
        var nextY: CGFloat = 68
        if biometricsOK {
            let box = NSButton(
                checkboxWithTitle: "允许使用\(biometryDisplayName)解锁",
                target: nil,
                action: nil
            )
            box.state = (hasPassword ? touchIDEnabled : true) ? .on : .off
            box.frame = CGRect(x: 0, y: nextY, width: 300, height: 20)
            container.addSubview(box)
            touchIDCheckbox = box
            confirmField.nextKeyView = box
            nextY += 24
        }

        let errorLabel = NSTextField(labelWithString: "")
        errorLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        errorLabel.textColor = .systemRed
        errorLabel.lineBreakMode = .byTruncatingTail
        errorLabel.frame = CGRect(x: 0, y: nextY, width: 300, height: 16)
        container.setFrameSize(NSSize(width: 300, height: nextY + 18))

        container.addSubview(passwordField)
        container.addSubview(confirmField)
        container.addSubview(errorLabel)
        alert.accessoryView = container

        let saveTitle = hasPassword ? "更新密码" : "设置密码"
        let saveButton = alert.addButton(withTitle: saveTitle)
        _ = alert.addButton(withTitle: "取消")
        alert.layout()
        alert.window.initialFirstResponder = passwordField

        let coordinator = AlertActionCoordinator(alert: alert, hostWindow: window)
        coordinator.onPrimary = { [weak self] in
            guard let self else { return false }
            let pwd = passwordField.stringValue
            let confirm = confirmField.stringValue
            guard !pwd.isEmpty else {
                errorLabel.stringValue = "请输入密码。"
                alert.window.makeFirstResponder(passwordField)
                return false
            }
            guard pwd == confirm else {
                errorLabel.stringValue = "两次输入的密码不一致。"
                confirmField.selectText(nil)
                alert.window.makeFirstResponder(confirmField)
                return false
            }
            do {
                try self.setPassword(pwd, enableTouchID: touchIDCheckbox?.state == .on)
                return true
            } catch {
                errorLabel.stringValue = error.localizedDescription
                return false
            }
        }
        saveButton.target = coordinator
        saveButton.action = #selector(AlertActionCoordinator.handlePrimary(_:))

        presentAlert(alert, over: window) { response in
            _ = coordinator
            completion(response == .alertFirstButtonReturn)
        }
    }

    func promptUnlock(title: String, over window: NSWindow?, completion: @escaping (Bool) -> Void) {
        guard hasPassword else {
            completion(true)
            return
        }

        if touchIDEnabled && (biometricEvaluator != nil || isBiometricsAvailable) {
            evaluateBiometrics(reason: title) { [weak self] outcome in
                guard let self else {
                    completion(false)
                    return
                }
                switch outcome {
                case .succeeded:
                    completion(true)
                case .cancelled:
                    completion(false)
                case .fallback(let message):
                    let initialNotice = message.flatMap {
                        $0.isEmpty ? nil : "未能通过\(self.biometryDisplayName)验证，请输入密码。"
                    }
                    self.presentPasswordUnlockAlert(
                        title: title,
                        over: window,
                        initialNotice: initialNotice,
                        completion: completion
                    )
                }
            }
            return
        }

        presentPasswordUnlockAlert(
            title: title,
            over: window,
            initialNotice: nil,
            completion: completion
        )
    }

    private func presentPasswordUnlockAlert(
        title: String,
        over window: NSWindow?,
        initialNotice: String?,
        completion: @escaping (Bool) -> Void
    ) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = "此项目已锁定，请输入密码或验证身份以解锁。"
        alert.icon = symbol("lock.fill", 40, weight: .regular) ?? NSApp.applicationIconImage

        let container = FlippedContainer(frame: CGRect(x: 0, y: 0, width: 300, height: 54))
        let passwordField = NSSecureTextField(frame: CGRect(x: 0, y: 4, width: 300, height: 24))
        passwordField.placeholderString = "输入保险箱密码"

        let errorLabel = NSTextField(labelWithString: initialNotice ?? "")
        errorLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        errorLabel.textColor = .systemRed
        errorLabel.lineBreakMode = .byTruncatingTail
        errorLabel.frame = CGRect(x: 0, y: 34, width: 300, height: 16)

        container.addSubview(passwordField)
        container.addSubview(errorLabel)
        alert.accessoryView = container

        let unlockButton = alert.addButton(withTitle: "解锁")
        _ = alert.addButton(withTitle: "取消")
        let canUseBiometrics = touchIDEnabled && (biometricEvaluator != nil || isBiometricsAvailable)
        let bioButton = canUseBiometrics ? alert.addButton(withTitle: "使用\(biometryDisplayName)") : nil

        alert.layout()
        alert.window.initialFirstResponder = passwordField

        let coordinator = AlertActionCoordinator(alert: alert, hostWindow: window)
        coordinator.onPrimary = { [weak self] in
            guard let self else { return false }
            let pwd = passwordField.stringValue
            guard self.verifyPassword(pwd) else {
                errorLabel.stringValue = pwd.isEmpty ? "请输入密码。" : "密码不正确，请重试。"
                passwordField.selectText(nil)
                alert.window.makeFirstResponder(passwordField)
                return false
            }
            return true
        }
        unlockButton.target = coordinator
        unlockButton.action = #selector(AlertActionCoordinator.handlePrimary(_:))

        if let bioButton {
            coordinator.onBiometrics = { [weak self, weak coordinator] in
                guard let self, let coordinator, !coordinator.isDismissed else { return }
                errorLabel.stringValue = ""
                self.evaluateBiometrics(reason: title) { outcome in
                    guard !coordinator.isDismissed else { return }
                    switch outcome {
                    case .succeeded:
                        coordinator.dismiss(with: .alertFirstButtonReturn)
                    case .fallback(let message):
                        if let message, !message.isEmpty {
                            errorLabel.stringValue = "请改用密码解锁（\(message)）。"
                        } else {
                            errorLabel.stringValue = "未能通过\(self.biometryDisplayName)验证，请输入密码。"
                        }
                        alert.window.makeFirstResponder(passwordField)
                    case .cancelled:
                        alert.window.makeFirstResponder(passwordField)
                    }
                }
            }
            bioButton.target = coordinator
            bioButton.action = #selector(AlertActionCoordinator.handleBiometrics(_:))
        }

        presentAlert(alert, over: window) { response in
            coordinator.isDismissed = true
            completion(response == .alertFirstButtonReturn)
        }
    }

    func promptManageSettings(over window: NSWindow?) {
        guard hasPassword else {
            promptSetupPassword(over: window) { _ in }
            return
        }
        promptUnlock(title: "验证以管理密码设置", over: window) { [weak self] unlocked in
            guard let self, unlocked else { return }
            DispatchQueue.main.async {
                self.showManageSettingsAlert(over: window)
            }
        }
    }

    private func showManageSettingsAlert(over window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "保险箱与隐私设置"
        let bioStatus: String
        if isBiometricsAvailable {
            bioStatus = touchIDEnabled ? "已开启\(biometryDisplayName)解锁" : "未开启\(biometryDisplayName)解锁"
        } else {
            bioStatus = "\(biometryDisplayName)不可用"
        }
        alert.informativeText = "当前已启用密码保护（\(bioStatus)）。"
        alert.icon = symbol("lock.shield", 40, weight: .regular) ?? NSApp.applicationIconImage

        _ = alert.addButton(withTitle: "更改密码")
        let canToggleBio = isBiometricsAvailable
        if canToggleBio {
            _ = alert.addButton(withTitle: touchIDEnabled ? "关闭\(biometryDisplayName)" : "开启\(biometryDisplayName)")
        }
        let disableButton = alert.addButton(withTitle: "关闭密码保护")
        if #available(macOS 11.0, *) {
            disableButton.hasDestructiveAction = true
        }
        _ = alert.addButton(withTitle: "完成")

        presentAlert(alert, over: window) { [weak self] response in
            guard let self else { return }
            if response == .alertFirstButtonReturn {
                DispatchQueue.main.async {
                    self.promptSetupPassword(over: window) { _ in }
                }
            } else if canToggleBio && response == .alertSecondButtonReturn {
                try? self.setTouchIDEnabled(!self.touchIDEnabled)
            } else if (canToggleBio && response == .alertThirdButtonReturn)
                || (!canToggleBio && response == .alertSecondButtonReturn)
            {
                try? self.removePassword()
            }
        }
    }

    // MARK: - Private Helpers
    #endif

    private func deriveKey(password: String, salt: Data, iterations: Int) throws -> Data {
        let passwordBytes = Array(password.utf8)
        var derived = [UInt8](repeating: 0, count: Self.keyByteCount)
        let status: Int32 = passwordBytes.withUnsafeBytes { pwdRaw in
            salt.withUnsafeBytes { saltRaw in
                let pwdPtr = pwdRaw.bindMemory(to: Int8.self).baseAddress
                let saltPtr = saltRaw.bindMemory(to: UInt8.self).baseAddress
                return CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pwdPtr,
                    passwordBytes.count,
                    saltPtr,
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(iterations),
                    &derived,
                    derived.count
                )
            }
        }
        guard status == kCCSuccess else {
            throw InkError("密钥派生失败。")
        }
        return Data(derived)
    }

    private func persist(_ config: VaultConfig) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try data.write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o600)],
            ofItemAtPath: fileURL.path
        )
    }

    #if os(macOS)
    private func presentAlert(_ alert: NSAlert, over window: NSWindow?, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window {
            alert.beginSheetModal(for: window, completionHandler: completion)
        } else {
            let response = alert.runModal()
            completion(response)
        }
    }
    #endif
}

#if os(macOS)
private final class FlippedContainer: NSView {
    override var isFlipped: Bool { true }
}

private final class AlertActionCoordinator: NSObject {
    weak var alert: NSAlert?
    weak var hostWindow: NSWindow?
    var onPrimary: (() -> Bool)?
    var onBiometrics: (() -> Void)?
    var isDismissed = false

    init(alert: NSAlert, hostWindow: NSWindow?) {
        self.alert = alert
        self.hostWindow = hostWindow
    }

    @objc func handlePrimary(_ sender: Any?) {
        guard !isDismissed else { return }
        if onPrimary?() == true {
            dismiss(with: .alertFirstButtonReturn)
        }
    }

    @objc func handleBiometrics(_ sender: Any?) {
        guard !isDismissed else { return }
        onBiometrics?()
    }

    func dismiss(with response: NSApplication.ModalResponse) {
        guard !isDismissed else { return }
        isDismissed = true
        guard let alertWindow = alert?.window else { return }
        if let hostWindow {
            hostWindow.endSheet(alertWindow, returnCode: response)
        } else {
            NSApp.stopModal(withCode: response)
            alertWindow.orderOut(nil)
        }
    }
}
#endif
