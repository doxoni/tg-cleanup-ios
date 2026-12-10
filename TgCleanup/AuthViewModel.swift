import Foundation
import SwiftUI

/// Аккаунт в приложении. Идентификатор = номер телефона в международном формате.
struct Account: Codable, Identifiable, Equatable {
    var id: String
    var apiId: Int
    var apiHash: String
    var phone: String
}

@MainActor
final class AuthViewModel: ObservableObject {
    enum Step {
        case settings, connecting, code, password, ready
    }

    @Published var step: Step = .settings
    @Published var accounts: [Account] = []
    @Published var activeId: String?
    @Published var apiId = ""
    @Published var apiHash = ""
    @Published var phone = ""
    @Published var code = ""
    @Published var password = ""
    @Published var log = ""
    @Published var myName = ""

    private(set) var myId = 0
    private var pendingCodeHint: String?
    private var tg: TDLibClient?

    var client: TDLibClient? { tg }

    private let accountsKey = "accountsList"
    private let activeKey = "activeAccountId"

    init() {
        loadAccounts()
        if let acc = accounts.first(where: { $0.id == activeId }) ?? accounts.first {
            activeId = acc.id
            fillFields(acc)
        }
    }

    // MARK: - Аккаунты

    /// Подключает введённый аккаунт: добавляет его или обновляет.
    func connect() {
        guard let id = Int(apiId.trimmingCharacters(in: .whitespaces)),
              !apiHash.trimmingCharacters(in: .whitespaces).isEmpty,
              let normalized = normalizedPhone(phone) else {
            append("Проверь API ID (число), API Hash и телефон. Телефон должен начинаться с + и содержать код страны.")
            return
        }
        let account = Account(id: normalized,
                              apiId: id,
                              apiHash: apiHash.trimmingCharacters(in: .whitespaces),
                              phone: normalized)
        if let index = accounts.firstIndex(where: { $0.id == normalized }) {
            accounts[index] = account
        } else {
            accounts.append(account)
        }
        activeId = account.id
        saveAccounts()
        phone = normalized
        startClient(account)
    }

    /// Переключает на сохранённый аккаунт.
    func select(_ id: String) {
        guard let account = accounts.first(where: { $0.id == id }) else { return }
        activeId = id
        saveAccounts()
        fillFields(account)
        startClient(account)
    }

    /// Очищает поля, чтобы добавить новый аккаунт.
    func startNewAccount() {
        closeCurrent()
        activeId = nil
        saveAccounts()
        apiId = ""
        apiHash = ""
        phone = ""
        code = ""
        password = ""
        myName = ""
        myId = 0
        step = .settings
    }

    /// Запрашивает код ещё раз (Telegram ограничивает частоту, не чаще раза в минуту).
    func resendCode() {
        tg?.send(["@type": "resendAuthenticationCode", "reason": ["@type": "resendCodeReasonUserRequest"]])
        append("Запросили код повторно.")
    }

    /// Говорит, куда ушёл код: в приложение Telegram на другом устройстве или SMS.
    private func codeHint(_ state: [String: Any]) -> String {
        let info = state["code_info"] as? [String: Any]
        let kind = ((info?["type"] as? [String: Any])?["@type"] as? String) ?? ""
        switch kind {
        case "authenticationCodeTypeTelegramMessage":
            return "Код отправлен в приложение Telegram на твоём другом устройстве."
        case "authenticationCodeTypeSms":
            return "Код отправлен SMS на номер."
        case "authenticationCodeTypeCall", "authenticationCodeTypeFlashCall":
            return "Код придёт звонком."
        default:
            return "Код отправлен."
        }
    }

    func submitCode() {
        tg?.send(["@type": "checkAuthenticationCode", "code": code])
    }

    func submitPassword() {
        tg?.send(["@type": "checkAuthenticationPassword", "password": password])
    }

    // MARK: - Клиент TDLib

    private func startClient(_ account: Account) {
        closeCurrent()
        myId = 0
        myName = ""
        code = ""
        password = ""

        let client = TDLibClient()
        client.onUpdate = { [weak self, weak client] update in
            Task { @MainActor in
                guard let self, let client, self.tg === client else { return }
                self.handle(update, account: account)
            }
        }
        tg = client
        step = .connecting
        client.startReceiving()
        client.send(["@type": "setLogVerbosityLevel", "new_verbosity_level": 1])
    }

    private func closeCurrent() {
        if let old = tg {
            old.send(["@type": "close"])
            old.stop()
        }
        tg = nil
    }

    private func handle(_ update: [String: Any], account: Account) {
        switch update["@type"] as? String {
        case "updateAuthorizationState":
            guard let state = update["authorization_state"] as? [String: Any],
                  let type = state["@type"] as? String else { return }
            if type == "authorizationStateWaitCode" {
                pendingCodeHint = codeHint(state)
            }
            authorizationChanged(type, account: account)
        case "user":
            myName = (update["first_name"] as? String) ?? ""
            myId = (update["id"] as? NSNumber)?.intValue ?? 0
            append("Вошли как \(myName).")
        case "error":
            append("Ошибка: \(update["message"] as? String ?? "неизвестная")")
        default:
            break
        }
    }

    private func authorizationChanged(_ type: String, account: Account) {
        switch type {
        case "authorizationStateWaitTdlibParameters":
            tg?.send(tdlibParameters(for: account))
        case "authorizationStateWaitPhoneNumber":
            tg?.send(["@type": "setAuthenticationPhoneNumber", "phone_number": account.phone])
        case "authorizationStateWaitCode":
            step = .code
            append(pendingCodeHint ?? "Код отправлен.")
        case "authorizationStateWaitPassword":
            step = .password
            append("Нужен пароль двухэтапной проверки.")
        case "authorizationStateReady":
            step = .ready
            tg?.send(["@type": "getMe"])
        case "authorizationStateClosed":
            step = .settings
        default:
            break
        }
    }

    private func tdlibParameters(for account: Account) -> [String: Any] {
        // У каждого аккаунта своя папка с данными TDLib
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tdlib", isDirectory: true)
            .appendingPathComponent(account.id, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return [
            "@type": "setTdlibParameters",
            "use_test_dc": false,
            "database_directory": dir.path,
            "files_directory": dir.path,
            "use_file_database": false,
            "use_chat_info_database": true,
            "use_message_database": false,
            "use_secret_chats": false,
            "api_id": account.apiId,
            "api_hash": account.apiHash,
            "system_language_code": "ru",
            "device_model": "iPhone",
            "system_version": "iOS",
            "application_version": "1.0",
            "enable_storage_optimizer": true,
        ]
    }

    // MARK: - Хранение

    private func saveAccounts() {
        if let data = try? JSONEncoder().encode(accounts) {
            UserDefaults.standard.set(data, forKey: accountsKey)
        }
        UserDefaults.standard.set(activeId, forKey: activeKey)
    }

    private func loadAccounts() {
        if let data = UserDefaults.standard.data(forKey: accountsKey),
           let list = try? JSONDecoder().decode([Account].self, from: data) {
            accounts = list
        } else if let rawPhone = UserDefaults.standard.string(forKey: "phone"),
                  let normalized = normalizedPhone(rawPhone),
                  let hash = UserDefaults.standard.string(forKey: "apiHash"),
                  let idText = UserDefaults.standard.string(forKey: "apiId"),
                  let id = Int(idText) {
            // Миграция со старой версии, где был один аккаунт
            accounts = [Account(id: normalized, apiId: id, apiHash: hash, phone: normalized)]
            saveAccounts()
        }
        activeId = UserDefaults.standard.string(forKey: activeKey) ?? activeId
    }

    private func fillFields(_ acc: Account) {
        apiId = String(acc.apiId)
        apiHash = acc.apiHash
        phone = acc.phone
    }

    /// Принимает номер с пробелами, скобками, дефисами и точками.
    /// Возвращает вид "+380671234567" или nil, если номер не похож на настоящий.
    private func normalizedPhone(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("+") else { return nil }
        let digits = trimmed.dropFirst().filter { $0.isASCII && $0.isNumber }
        guard (7...15).contains(digits.count) else { return nil }
        return "+" + String(digits)
    }

    private func append(_ text: String) {
        log += text + "\n"
    }
}
