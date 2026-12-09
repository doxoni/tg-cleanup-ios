import Foundation

struct TDError: Error {
    let code: Int
    let message: String
}

/// Обёртка над TDLib JSON-интерфейсом.
/// Обновления и ответы на запросы приходят в главном потоке.
final class TDLibClient {
    private let client: UnsafeMutableRawPointer
    private var running = true
    private var counter = 0
    private var pending: [String: (Result<[String: Any], Error>) -> Void] = [:]

    /// Обновления, которые пришли без запроса (например, состояние входа).
    var onUpdate: (([String: Any]) -> Void)?

    init() {
        client = td_json_client_create()
    }

    /// Отправляет запрос. Если передан completion, он вызовется с ответом или ошибкой.
    func send(_ request: [String: Any], completion: ((Result<[String: Any], Error>) -> Void)? = nil) {
        var body = request
        if let completion = completion {
            counter += 1
            let extra = "req\(counter)"
            body["@extra"] = extra
            pending[extra] = completion
        }
        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let text = String(data: data, encoding: .utf8) else { return }
        td_json_client_send(client, text)
    }

    /// Фоновый цикл чтения ответов от TDLib.
    func startReceiving() {
        let c = client
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while true {
                guard let self = self, self.running else { break }
                guard let raw = td_json_client_receive(c, 1.0) else { continue }
                let text = String(cString: raw)
                guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                    continue
                }
                DispatchQueue.main.async { [weak self] in
                    self?.dispatch(object)
                }
            }
        }
    }

    /// Останавливает фоновый цикл чтения (клиент больше не используется).
    func stop() {
        running = false
    }

    private func dispatch(_ object: [String: Any]) {
        if let extra = object["@extra"] as? String, let completion = pending.removeValue(forKey: extra) {
            if (object["@type"] as? String) == "error" {
                completion(.failure(TDError(code: object["code"] as? Int ?? 0,
                                            message: object["message"] as? String ?? "")))
            } else {
                completion(.success(object))
            }
            return
        }
        onUpdate?(object)
    }
}
