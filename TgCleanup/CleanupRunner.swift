import Foundation
import SwiftUI

/// Очистка аккаунта через TDLib. Логика повторяет cleanup.py из версии для ПК.
/// Работает потоком: каждый чат / каждого заблокированного обрабатывает сразу,
/// без ожидания полного списка. Всё, что уже сделано, остаётся даже при остановке.
@MainActor
final class CleanupRunner: ObservableObject {
    /// Скорость: пауза между запросами к Telegram
    enum Speed: String, CaseIterable, Identifiable {
        case fast, normal, slow

        var id: String { rawValue }

        var title: String {
            switch self {
            case .fast: return "Быстро"
            case .normal: return "Обычно"
            case .slow: return "Медленно"
            }
        }

        var hint: String {
            switch self {
            case .fast: return "Быстрее всего, но выше риск ограничения от Telegram (FloodWait)."
            case .normal: return "Рекомендуется: хороший баланс скорости и безопасности."
            case .slow: return "Самый безопасный вариант, но дольше всего."
            }
        }

        var pauseNs: UInt64 {
            switch self {
            case .fast: return 50_000_000
            case .normal: return 150_000_000
            case .slow: return 400_000_000
            }
        }
    }

    struct Options {
        var speed: Speed = .normal
        /// Чистить и чаты из архива
        var includeArchive = true
        /// Чистить только чаты, где последнее сообщение старше N месяцев (0 = без фильтра)
        var olderThanMonths = 6
        var privateChats = false
        var groups = false
        var channels = false
        var owned = false
        var contacts = false
        var blocked = false
        var blockBots = false        // Отдельная категория: блокировать ботов, которые пишут в личку
        var keepBotsBlocked = false  // При разблокировке не трогать ботов (чтобы не писали снова)
        var deleteEvenIfRecent = false  // Явно: удалять чаты с подозрительными ботами, даже если переписка недавняя
        var run = false
        var skip: [String] = []

        var anySelected: Bool {
            privateChats || groups || channels || contacts || blocked || blockBots
        }
    }

    @Published var log = ""
    @Published var isRunning = false
    /// Сколько чатов подходит под фильтры (после подсчёта)
    @Published var matchCount: Int?
    /// Строки итогов года (после подсчёта)
    @Published var yearReport: [String]?
    var worker: Task<Void, Never>?
    var pauseNs: UInt64 = Speed.normal.pauseNs

    /// Запускает очистку в фоне.
    func start(client: TDLibClient, myId: Int, options: Options) {
        guard !isRunning else { return }
        worker = Task { await run(client: client, myId: myId, options: options) }
    }

    /// Считает, сколько чатов подходит под выбранные фильтры. Ничего не меняет.
    func countChats(client: TDLibClient, myId: Int, options: Options) {
        guard !isRunning else { return }
        var preview = options
        preview.run = false
        matchCount = nil
        worker = Task { await run(client: client, myId: myId, options: preview) }
    }

    /// Очищает локальный кэш медиа (фото, видео, файлы). Переписка и аккаунт не трогаются.
    func clearMediaCache(client: TDLibClient) {
        guard !isRunning else { return }
        worker = Task {
            isRunning = true
            log = ""
            append("== Кэш медиа ==")
            do {
                // size/ttl/count = 0: удалить все файлы из локального кэша, которые можно удалить
                let res = try await call(client, [
                    "@type": "optimizeStorage",
                    "size": 0, "ttl": 0, "count": 0, "immunity_delay": 0,
                ])
                let files = (res["count"] as? NSNumber)?.intValue ?? 0
                let mb = Double((res["size"] as? NSNumber)?.int64Value ?? 0) / 1_048_576
                append("Осталось в кэше: \(files) файлов, \(String(format: "%.1f", mb)) МБ")
                append("Готово.")
            } catch is CancellationError {
                append("Остановлено.")
            } catch let e as TDError {
                append("Ошибка \(e.code): \(e.message)")
            } catch {
                append("Ошибка: \(error.localizedDescription)")
            }
            isRunning = false
        }
    }

    /// Останавливает очистку. Уже выполненные действия не откатываются.
    func stop() {
        worker?.cancel()
    }

    func run(client: TDLibClient, myId: Int, options: Options) async {
        guard !isRunning else { return }
        isRunning = true
        log = ""
        pauseNs = options.speed.pauseNs
        append(options.run ? "РЕЖИМ: РЕАЛЬНОЕ выполнение" : "РЕЖИМ: тест (ничего не меняется)")
        do {
            if options.privateChats || options.groups || options.channels || options.blockBots {
                try await cleanChats(client: client, myId: myId, options: options)
            }
            if options.contacts {
                try await cleanContacts(client: client, options: options)
            }
            if options.blocked {
                try await cleanBlocked(client: client, options: options)
            }
            append("Готово.")
        } catch is CancellationError {
            append("Остановлено. Всё, что уже выполнено, сохранено.")
        } catch let e as TDError {
            append("Ошибка \(e.code): \(e.message)")
        } catch {
            append("Ошибка: \(error.localizedDescription)")
        }
        isRunning = false
    }

    func append(_ text: String) {
        log += text + "\n"
        // Храним только последние строки, чтобы длинный журнал не тормозил экран
        let lines = log.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > 300 {
            log = lines.suffix(300).joined(separator: "\n")
        }
    }

    // MARK: - Запросы к TDLib

    /// Запрос с повтором при FloodWait (ошибка 429 «retry after N»).
    func call(_ client: TDLibClient, _ request: [String: Any]) async throws -> [String: Any] {
        var attempts = 0
        while true {
            try Task.checkCancellation()
            do {
                let result = try await withCheckedThrowingContinuation { cont in
                    client.send(request) { result in
                        cont.resume(with: result)
                    }
                }
                // Короткая пауза между запросами, чтобы не грузить телефон
                try await Task.sleep(nanoseconds: pauseNs)
                return result
            } catch let e as TDError where e.code == 429 && attempts < 5 {
                attempts += 1
                let seconds = Int(e.message.filter { $0.isNumber }) ?? 30
                append("  FloodWait: жду \(seconds) сек")
                try await Task.sleep(nanoseconds: UInt64(seconds + 1) * 1_000_000_000)
            }
        }
    }

    // MARK: - Чаты

    private struct ChatInfo {
        let lastDate: Int     // unix-время последнего сообщения, 0 если сообщений нет
        let lastText: String  // текст последнего сообщения, если есть (для проверки на фарси/арабский)
        let title: String
        let kind: String      // private, group, channel, other
        let owner: Bool
        let userId: Int?
    }

    /// Персидский (фарси) и арабский шрифт: диапазоны Юникода для этих письменностей.
    private func looksArabicScript(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF:
                return true
            default:
                continue
            }
        }
        return false
    }

    private func describeChat(client: TDLibClient, id: Int) async throws -> ChatInfo {
        let chat = try await call(client, ["@type": "getChat", "chat_id": id])
        let title = (chat["title"] as? String) ?? "без названия"
        let lastDate = ((chat["last_message"] as? [String: Any])?["date"] as? NSNumber)?.intValue ?? 0
        let lastContent = (chat["last_message"] as? [String: Any])?["content"] as? [String: Any]
        let lastText = (((lastContent?["text"] as? [String: Any])?["text"] as? String)
                        ?? (lastContent?["caption"] as? [String: Any])?["text"] as? String) ?? ""
        guard let type = chat["type"] as? [String: Any], let typeName = type["@type"] as? String else {
            return ChatInfo(lastDate: lastDate, lastText: lastText, title: title, kind: "other", owner: false, userId: nil)
        }
        switch typeName {
        case "chatTypePrivate", "chatTypeSecret":
            let userId = (type["user_id"] as? NSNumber)?.intValue
            return ChatInfo(lastDate: lastDate, lastText: lastText, title: title, kind: "private", owner: false, userId: userId)
        case "chatTypeBasicGroup":
            let gid = (type["basic_group_id"] as? NSNumber)?.intValue ?? 0
            let g = try await call(client, ["@type": "getBasicGroup", "basic_group_id": gid])
            let status = (g["status"] as? [String: Any])?["@type"] as? String
            return ChatInfo(lastDate: lastDate, lastText: lastText, title: title, kind: "group", owner: status == "chatMemberStatusCreator", userId: nil)
        case "chatTypeSupergroup":
            let sid = (type["supergroup_id"] as? NSNumber)?.intValue ?? 0
            let isChannel = (type["is_channel"] as? Bool) ?? false
            let s = try await call(client, ["@type": "getSupergroup", "supergroup_id": sid])
            let status = (s["status"] as? [String: Any])?["@type"] as? String
            return ChatInfo(lastDate: lastDate, lastText: lastText, title: title,
                            kind: isChannel ? "channel" : "group",
                            owner: status == "chatMemberStatusCreator",
                            userId: nil)
        default:
            return ChatInfo(lastDate: lastDate, lastText: lastText, title: title, kind: "other", owner: false, userId: nil)
        }
    }

    private func cleanChats(client: TDLibClient, myId: Int, options: Options) async throws {
        append("== Чаты ==")
        var seen = Set<Int>()
        var handled = 0

        // Основной список и, если включено, архив: это разные списки в Telegram
        var lists = ["chatListMain"]
        if options.includeArchive { lists.append("chatListArchive") }

        for list in lists {
            if list == "chatListArchive" { append("-- Архив --") }
            var allLoaded = false

            // Грузим чаты порциями и сразу обрабатываем новые
            while true {
                do {
                    _ = try await call(client, ["@type": "loadChats", "chat_list": ["@type": list], "limit": 100])
                } catch let e as TDError where e.code == 404 {
                    allLoaded = true   // TDLib: чатов больше нет
                }
                let res = try await call(client, ["@type": "getChats", "chat_list": ["@type": list], "limit": 10000])
                let ids = (res["chat_ids"] as? [NSNumber])?.map { $0.intValue } ?? []
                for id in ids where !seen.contains(id) {
                    seen.insert(id)
                    if try await processChat(client: client, myId: myId, options: options, id: id) {
                        handled += 1
                    }
                }
                if allLoaded { break }
            }
        }
        append("Чатов к обработке: \(handled)")
        matchCount = handled
    }

    /// Возвращает true, если чат попал под очистку.
    /// Подозрительный бот (непроверенный, с арабским/фарси): блокируем и удаляем чат.
    /// Возвращает true, если бот обработан и дальше чат трогать не нужно.
    private func handleSuspiciousBot(client: TDLibClient, myId: Int, options: Options, id: Int, info: ChatInfo) async throws -> Bool {
        guard options.blockBots, info.kind == "private", info.userId != myId, let uid = info.userId else { return false }
        let user = try await call(client, ["@type": "getUser", "user_id": uid])
        let isBot = ((user["type"] as? [String: Any])?["@type"] as? String) == "userTypeBot"
        guard isBot else { return false }
        let name = (user["first_name"] as? String) ?? info.title
        let verified = (user["is_verified"] as? Bool) ?? false
        let suspicious = !verified && (looksArabicScript(name) || looksArabicScript(info.lastText))
        guard suspicious else { return false }

        append("  подозрительный бот (фарси/арабский): блокирую и удаляю чат — \(name)")
        if options.run {
            _ = try await call(client, [
                "@type": "setMessageSenderBlockList",
                "sender_id": ["@type": "messageSenderUser", "user_id": uid],
                "block_list": ["@type": "blockListMain"],
            ])
            _ = try await call(client, [
                "@type": "deleteChatHistory",
                "chat_id": id,
                "remove_from_chat_list": true,
                "revoke": false,
            ])
        }
        return true
    }

    private func processChat(client: TDLibClient, myId: Int, options: Options, id: Int) async throws -> Bool {
        let info = try await describeChat(client: client, id: id)

        if options.skip.contains(where: { info.title.localizedCaseInsensitiveContains($0) }) {
            return false
        }

        // Подозрительный бот: с галочкой «даже если переписка недавняя» обрабатываем до фильтра давности
        if options.deleteEvenIfRecent,
           try await handleSuspiciousBot(client: client, myId: myId, options: options, id: id, info: info) {
            return true
        }

        if options.olderThanMonths > 0 {
            let cutoff = Int(Date().timeIntervalSince1970) - options.olderThanMonths * 30 * 86_400
            if info.lastDate > cutoff {
                return false   // есть недавняя активность, не трогаем
            }
        }

        let label: String
        switch info.kind {
        case "private":
            if info.userId == myId { return false }      // «Избранное» не трогаем

            if !options.deleteEvenIfRecent,
               try await handleSuspiciousBot(client: client, myId: myId, options: options, id: id, info: info) {
                return true
            }

            guard options.privateChats else { return false }
            label = "чат"
        case "group":
            guard options.groups else { return false }
            label = "группа"
        case "channel":
            guard options.channels else { return false }
            label = "канал"
        default:
            return false
        }

        if info.owner && !options.owned {
            append("  пропуск (твоя): \(info.title)")
            return false
        }

        append("  \(label): \(info.title)")
        guard options.run else { return true }

        if info.kind == "private" {
            // remove_from_chat_list + без revoke: удаляется только у меня
            _ = try await call(client, [
                "@type": "deleteChatHistory",
                "chat_id": id,
                "remove_from_chat_list": true,
                "revoke": false,
            ])
        } else {
            _ = try await call(client, ["@type": "leaveChat", "chat_id": id])
        }
        return true
    }

    // MARK: - Контакты

    private func cleanContacts(client: TDLibClient, options: Options) async throws {
        append("== Контакты ==")
        let res = try await call(client, ["@type": "getContacts"])
        let ids = (res["user_ids"] as? [NSNumber])?.map { $0.intValue } ?? []
        append("Контактов к удалению: \(ids.count)")
        guard options.run, !ids.isEmpty else { return }

        for start in stride(from: 0, to: ids.count, by: 100) {
            let part = Array(ids[start..<min(start + 100, ids.count)])
            _ = try await call(client, ["@type": "removeContacts", "user_ids": part])
        }
    }

    // MARK: - Заблокированные

    private func cleanBlocked(client: TDLibClient, options: Options) async throws {
        append("== Заблокированные ==")
        var total = 0
        // Сколько записей пропустили со смещением.
        // В боевом режиме разблокированные пропадают из списка, поэтому двигаем смещение
        // только на не-пользователей (чаты) и, в тесте, на каждого пользователя.
        var offset = 0
        var done = Set<Int>()   // кого уже обработали: повторно не трогаем, чтобы не ходить по кругу

        while true {
            let res = try await call(client, [
                "@type": "getBlockedMessageSenders",
                "block_list": ["@type": "blockListMain"],
                "offset": offset,
                "limit": 100,
            ])
            let senders = (res["senders"] as? [[String: Any]]) ?? []
            if senders.isEmpty { break }

            for s in senders {
                guard (s["@type"] as? String) == "messageSenderUser",
                      let uid = (s["user_id"] as? NSNumber)?.intValue else {
                    offset += 1
                    continue
                }

                if done.contains(uid) {
                    // Остался в списке после разблокировки: пропускаем, двигаем смещение
                    offset += 1
                    continue
                }
                done.insert(uid)

                let user = try await call(client, ["@type": "getUser", "user_id": uid])
                let name = (user["first_name"] as? String) ?? ""

                if options.keepBotsBlocked,
                   ((user["type"] as? [String: Any])?["@type"] as? String) == "userTypeBot" {
                    append("  пропуск (бот, остаётся в ЧС): \(name) (\(uid))")
                    offset += 1
                    continue
                }

                append("  разблокировать: \(name) (\(uid))")
                total += 1

                if options.run {
                    // block_list = null снимает блокировку (в TDLib 1.8 вместо toggleMessageSenderIsBlocked)
                    _ = try await call(client, [
                        "@type": "setMessageSenderBlockList",
                        "sender_id": ["@type": "messageSenderUser", "user_id": uid],
                        "block_list": NSNull(),
                    ])
                } else {
                    offset += 1   // тест: список не меняется, идём дальше
                }
            }
        }

        if options.run {
            let left = try await call(client, [
                "@type": "getBlockedMessageSenders",
                "block_list": ["@type": "blockListMain"],
                "offset": 0,
                "limit": 1,
            ])
            let remaining = (left["total_count"] as? NSNumber)?.intValue ?? 0
            append("Разблокировано: \(total). Осталось заблокированных: \(remaining)")
        } else {
            append("Заблокированных к разблокировке: \(total)")
        }
    }
}
