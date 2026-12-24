import Foundation

/// Итоги года по личным чатам: объём переписки, активное время и самые долгие паузы.
/// Только чтение: ничего в аккаунте не меняется.
extension CleanupRunner {

    private struct Msg {
        let date: Int
        let outgoing: Bool
    }

    private struct Pause {
        let seconds: Int
        let chat: String
        let date: Int
    }

    private struct PrivateChat {
        let id: Int
        let title: String
    }

    func startYearReport(client: TDLibClient, myId: Int, speed: Speed) {
        guard !isRunning else { return }
        worker = Task { await runYearReport(client: client, myId: myId, speed: speed) }
    }

    private func runYearReport(client: TDLibClient, myId: Int, speed: Speed) async {
        isRunning = true
        pauseNs = speed.pauseNs
        log = ""
        yearReport = nil
        append("== Итоги года (личные чаты) ==")
        do {
            let calendar = Calendar.current
            let year = calendar.component(.year, from: Date())
            let yearStartDate = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? Date()
            let yearStart = Int(yearStartDate.timeIntervalSince1970)
            let now = Int(Date().timeIntervalSince1970)

            let chats = try await privateChats(client: client, myId: myId)
            append("Личных чатов: \(chats.count)")

            var mine = 0
            var theirs = 0
            var activeSeconds = 0
            var longestMyReply: Pause?
            var longestWait: Pause?
            var topChat: (count: Int, title: String)?
            var unanswered = 0
            var longestUnanswered: Pause?

            for chat in chats {
                let msgs = try await yearMessages(client: client, chatId: chat.id, yearStart: yearStart)
                guard let first = msgs.first else { continue }
                append("  \(chat.title): \(msgs.count) сообщ.")

                let chatMine = msgs.filter { $0.outgoing }.count
                mine += chatMine
                theirs += msgs.count - chatMine
                if topChat == nil || chatMine > topChat!.count {
                    topChat = (chatMine, chat.title)
                }

                // Активное время: промежутки до 15 минут считаем перепиской
                var prevDate = first.date
                for m in msgs.dropFirst() {
                    let gap = m.date - prevDate
                    if gap <= 900 { activeSeconds += gap }
                    prevDate = m.date
                }

                // Паузы: серия сообщений одного автора, потом смена автора
                var runStart = first.date
                var runOutgoing = first.outgoing
                for m in msgs.dropFirst() where m.outgoing != runOutgoing {
                    let pause = Pause(seconds: m.date - runStart, chat: chat.title, date: m.date)
                    if runOutgoing {
                        longestWait = longer(longestWait, pause)        // я писал и ждал ответа
                    } else {
                        longestMyReply = longer(longestMyReply, pause)  // мне писали, я отвечал
                    }
                    runStart = m.date
                    runOutgoing = m.outgoing
                }

                // Последнее слово за мной и без ответа больше недели
                if runOutgoing && now - runStart > 7 * 86_400 {
                    unanswered += 1
                    longestUnanswered = longer(longestUnanswered,
                                               Pause(seconds: now - runStart, chat: chat.title, date: runStart))
                }
            }

            var lines: [String] = []
            lines.append("Сообщений от тебя: \(mine), от собеседников: \(theirs)")
            lines.append("Активного времени в переписке: \(duration(activeSeconds))")
            if let top = topChat, top.count > 0 {
                lines.append("Больше всего пишешь: \(top.title) (\(top.count) сообщ.)")
            }
            if let r = longestMyReply {
                lines.append("Самый долгий твой ответ: \(duration(r.seconds)) — \(r.chat), \(formatDate(r.date))")
            }
            if let w = longestWait {
                lines.append("Дольше всех ждал ответа: \(duration(w.seconds)) — \(w.chat), \(formatDate(w.date))")
            }
            lines.append("Без ответа больше недели: \(unanswered) чатов")
            if let u = longestUnanswered {
                lines.append("Дольше всех без ответа: \(duration(u.seconds)) — \(u.chat)")
            }

            for line in lines { append(line) }
            yearReport = lines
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

    // MARK: - Помощники

    private func longer(_ current: Pause?, _ candidate: Pause) -> Pause {
        guard let current else { return candidate }
        return candidate.seconds > current.seconds ? candidate : current
    }

    private func duration(_ seconds: Int) -> String {
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3600
        let minutes = (seconds % 3600) / 60
        if days > 0 { return "\(days) д \(hours) ч" }
        if hours > 0 { return "\(hours) ч \(minutes) мин" }
        return "\(minutes) мин"
    }

    private func formatDate(_ unix: Int) -> String {
        let f = DateFormatter()
        f.dateFormat = "dd.MM.yyyy"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(unix)))
    }

    /// Личные чаты (кроме «Избранного» и себя)
    private func privateChats(client: TDLibClient, myId: Int) async throws -> [PrivateChat] {
        var ids: [Int] = []
        for list in ["chatListMain", "chatListArchive"] {
            while true {
                do {
                    _ = try await call(client, ["@type": "loadChats", "chat_list": ["@type": list], "limit": 100])
                } catch let e as TDError where e.code == 404 {
                    break
                }
            }
            let res = try await call(client, ["@type": "getChats", "chat_list": ["@type": list], "limit": 10000])
            ids += (res["chat_ids"] as? [NSNumber])?.map { $0.intValue } ?? []
        }

        var result: [PrivateChat] = []
        for id in ids {
            let chat = try await call(client, ["@type": "getChat", "chat_id": id])
            guard let type = chat["type"] as? [String: Any],
                  (type["@type"] as? String) == "chatTypePrivate",
                  let userId = (type["user_id"] as? NSNumber)?.intValue,
                  userId != myId else { continue }
            result.append(PrivateChat(id: id, title: (chat["title"] as? String) ?? "без названия"))
        }
        return result
    }

    /// Сообщения чата за год, по возрастанию даты. Листаем историю назад до начала года.
    private func yearMessages(client: TDLibClient, chatId: Int, yearStart: Int) async throws -> [Msg] {
        var result: [Msg] = []
        var fromId = 0
        for _ in 0..<60 {   // не больше 6000 сообщений на чат
            let res = try await call(client, [
                "@type": "getChatHistory",
                "chat_id": chatId,
                "from_message_id": fromId,
                "offset": 0,
                "limit": 100,
                "only_local": false,
            ])
            let batch = (res["messages"] as? [[String: Any]]) ?? []
            if batch.isEmpty { break }

            var reachedStart = false
            for m in batch {
                let date = (m["date"] as? NSNumber)?.intValue ?? 0
                if date < yearStart {
                    reachedStart = true
                    continue
                }
                result.append(Msg(date: date, outgoing: (m["is_outgoing"] as? Bool) ?? false))
            }
            if reachedStart { break }
            fromId = (batch.last?["id"] as? NSNumber)?.intValue ?? 0
            if fromId == 0 { break }
        }
        return result.sorted { $0.date < $1.date }
    }
}
