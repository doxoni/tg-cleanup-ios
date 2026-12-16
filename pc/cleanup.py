import argparse
import asyncio
import re
from datetime import datetime, timedelta, timezone

from telethon import TelegramClient, functions
from telethon.errors import FloodWaitError
from telethon.tl.types import Channel

API_ID = 123456              # твой api_id с https://my.telegram.org
API_HASH = "your_api_hash"   # твой api_hash
SESSION = "cleanup"          # имя файла сессии

# Скорость: пауза между запросами к Telegram, в секундах
SPEEDS = {"fast": 0.05, "normal": 0.15, "slow": 0.4}
PAUSE = SPEEDS["normal"]

# Ставится в True из окна программы, чтобы остановить чистку
STOP = False

# Персидский (фарси) и арабский шрифт: диапазоны Юникода для этих письменностей
ARABIC_SCRIPT_RE = re.compile(r"[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF\uFB50-\uFDFF\uFE70-\uFEFF]")


def looks_arabic_script(text):
    return bool(text) and bool(ARABIC_SCRIPT_RE.search(text))


class StopRequested(Exception):
    """Пользователь нажал «Стоп». Уже выполненное не откатывается."""


def check_stop():
    if STOP:
        raise StopRequested()


def parse_args():
    p = argparse.ArgumentParser(
        description="Очистка Telegram-аккаунта. Без --run ничего не удаляется (тестовый режим).",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="Полный список флагов с примерами: flags.txt",
    )
    p.add_argument("--run", action="store_true",
                   help="реально выполнить действия (без этого флага только показ)")
    p.add_argument("--private", action="store_true",
                   help="удалить личные чаты и боты (только у тебя)")
    p.add_argument("--groups", action="store_true",
                   help="выйти из групп")
    p.add_argument("--channels", action="store_true",
                   help="выйти из каналов")
    p.add_argument("--owned", action="store_true",
                   help="трогать и созданные тобой группы/каналы (по умолчанию пропускаются)")
    p.add_argument("--contacts", action="store_true",
                   help="удалить контакты")
    p.add_argument("--blocked", action="store_true",
                   help="разблокировать всех заблокированных")
    p.add_argument("--bots", action="store_true",
                   help="заблокировать подозрительных ботов на арабском/фарси (не трогает обычных)")
    p.add_argument("--bots-even-recent", action="store_true",
                   help="удалять чаты с подозрительными ботами, даже если переписка недавняя (отменяет фильтр давности для них)")
    p.add_argument("--keep-bots-blocked", action="store_true",
                   help="при --blocked не трогать ботов: пусть остаются в чёрном списке")
    p.add_argument("--all", action="store_true",
                   help="включить все категории сразу")
    p.add_argument("--skip", action="append", default=[], metavar="ТЕКСТ",
                   help="не трогать диалоги, в названии которых есть ТЕКСТ (можно несколько раз)")
    p.add_argument("--older-than", type=int, default=0, metavar="МЕС",
                   help="трогать только чаты, где нет сообщений дольше N месяцев (0 = без фильтра)")
    p.add_argument("--speed", choices=list(SPEEDS), default="normal",
                   help="скорость: fast / normal / slow (медленнее = безопаснее от FloodWait)")
    args = p.parse_args()

    if args.all:
        args.private = args.groups = args.channels = args.contacts = args.blocked = True
    if not any([args.private, args.groups, args.channels, args.contacts, args.blocked, args.bots]):
        p.error("укажи хотя бы один флаг категории, например --private или --all")
    return args


async def safe(fn, *a, **k):
    """Повтор при FloodWait и пауза между запросами."""
    while True:
        check_stop()
        try:
            result = await fn(*a, **k)
            await asyncio.sleep(PAUSE)
            return result
        except FloodWaitError as e:
            print(f"  FloodWait: жду {e.seconds} сек")
            await asyncio.sleep(e.seconds + 1)


def skipped_by_name(name, args):
    return any(s.lower() in (name or "").lower() for s in args.skip)


async def clean_dialogs(client, args):
    # Собираем список заранее, чтобы не менять диалоги во время итерации
    dialogs = [d async for d in client.iter_dialogs()]
    done = 0
    cutoff = None
    if args.older_than > 0:
        cutoff = datetime.now(timezone.utc) - timedelta(days=30 * args.older_than)

    for d in dialogs:
        check_stop()
        ent = d.entity
        name = d.name or str(d.id)

        if skipped_by_name(name, args):
            continue

        # Есть сообщения новее cutoff: чат недавно живой, не трогаем.
        # Ботов с подозрительным текстом фильтр давности не пропускает: их проверим ниже.
        is_bot_chat = d.is_user and getattr(ent, "bot", False) and args.bots and args.bots_even_recent
        if cutoff and d.date and d.date > cutoff and not is_bot_chat:
            continue

        if d.is_user:
            if ent.is_self:
                continue
            is_bot = getattr(ent, "bot", False)
            if is_bot and args.bots:
                # Трогаем не всех ботов, а только подозрительных: текст на арабском/фарси
                # (имя или последнее сообщение), без отметки verified от Telegram
                last_text = getattr(getattr(d, "message", None), "message", "") or ""
                verified = getattr(ent, "verified", False)
                suspicious = not verified and (looks_arabic_script(name) or looks_arabic_script(last_text))
                if suspicious:
                    print(f"  подозрительный бот (фарси/арабский): блокирую и удаляю чат — {name}")
                    done += 1
                    if args.run:
                        try:
                            inp = await client.get_input_entity(ent)
                            await safe(client, functions.contacts.BlockRequest(id=inp))
                            await safe(client.delete_dialog, ent)
                        except StopRequested:
                            raise
                        except Exception as e:
                            print(f"    ошибка: {e}")
                    # Бот обработан полностью (заблокирован и чат удалён), независимо
                    # от флага --private — дальше его не обрабатываем второй раз.
                    continue
            if not args.private:
                continue
            kind = "чат"
        else:
            is_channel = isinstance(ent, Channel) and ent.broadcast
            if is_channel and not args.channels:
                continue
            if not is_channel and not args.groups:
                continue
            if getattr(ent, "creator", False) and not args.owned:
                print(f"  пропуск (твоя): {name}")
                continue
            kind = "канал" if is_channel else "группа"

        print(f"  {kind}: {name}")
        done += 1
        if args.run:
            try:
                await safe(client.delete_dialog, ent)
            except Exception as e:
                print(f"    ошибка: {e}")

    print(f"Диалогов к обработке: {done}")


async def clean_contacts(client, args):
    if not args.contacts:
        return
    res = await client(functions.contacts.GetContactsRequest(hash=0))
    users = [u for u in res.users if not u.is_self]
    for u in users:
        print(f"  контакт: {u.first_name or ''} {u.last_name or ''} ({u.id})")
    print(f"Контактов к удалению: {len(users)}")
    if users and args.run:
        inputs = [await client.get_input_entity(u) for u in users]
        for i in range(0, len(inputs), 100):
            await safe(client, functions.contacts.DeleteContactsRequest(id=inputs[i:i + 100]))


async def clean_blocked(client, args):
    """Проходит весь список страницами. Разблокированные пропадают из списка,
    поэтому смещение двигаем только на тех, кого не разблокировали (тест или ошибка)."""
    if not args.blocked:
        return
    total = 0
    offset = 0
    seen = set()

    while True:
        check_stop()
        res = await client(functions.contacts.GetBlockedRequest(offset=offset, limit=100))
        if not res.blocked:
            break
        users = {u.id: u for u in res.users}

        for pb in res.blocked:
            check_stop()
            uid = getattr(pb.peer_id, "user_id", None)
            u = users.get(uid) if uid else None
            if u is None or uid in seen:
                offset += 1      # не человек (чат) или уже обработан: пропускаем
                continue
            seen.add(uid)

            if getattr(args, "keep_bots_blocked", False) and getattr(u, "bot", False):
                print(f"  пропуск (бот, остаётся в ЧС): {u.first_name or ''} ({uid})")
                offset += 1
                continue

            print(f"  разблокировать: {u.first_name or ''} ({uid})")
            total += 1

            if args.run:
                try:
                    inp = await client.get_input_entity(u)
                    await safe(client, functions.contacts.UnblockRequest(id=inp))
                except StopRequested:
                    raise
                except Exception as e:
                    print(f"  ошибка с {uid}: {e}")
                    offset += 1
            else:
                offset += 1      # тест: список не меняется, идём дальше

    if args.run:
        left = await client(functions.contacts.GetBlockedRequest(offset=0, limit=1))
        left_count = getattr(left, "count", len(left.blocked))
        print(f"Разблокировано: {total}. Осталось заблокированных: {left_count}")
    else:
        print(f"Заблокированных к разблокировке: {total}")


async def main():
    global PAUSE
    args = parse_args()
    PAUSE = SPEEDS[args.speed]
    async with TelegramClient(SESSION, API_ID, API_HASH) as client:
        me = await client.get_me()
        print(f"Вошли как: {me.first_name} ({me.id})")
        print("РЕЖИМ: " + ("РЕАЛЬНОЕ выполнение" if args.run else "тест (ничего не меняется, добавь --run)"))
        try:
            await clean_dialogs(client, args)
            await clean_contacts(client, args)
            await clean_blocked(client, args)
            print("Готово.")
        except StopRequested:
            print("Остановлено. Уже сделанное сохранено.")


if __name__ == "__main__":
    asyncio.run(main())
