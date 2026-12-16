import asyncio
import json
import os
import queue
import sys
import threading
import tkinter as tk
import uuid
from tkinter import messagebox, simpledialog, ttk
from types import SimpleNamespace

from telethon import TelegramClient

import cleanup  # функции очистки из cleanup.py

HERE = os.path.dirname(os.path.abspath(__file__))
# Файлы, упакованные внутрь .exe, лежат во временной папке PyInstaller
BUNDLE = getattr(sys, "_MEIPASS", HERE)
CONFIG_PATH = os.path.join(HERE, "config.json")
SESSIONS_DIR = os.path.join(HERE, "sessions")

# ---- палитра ----
BG = "#0f1116"
CARD = "#181b23"
CARD_2 = "#222632"
CARD_HOVER = "#2e3340"
ACCENT = "#6d8cff"
ACCENT_HOVER = "#8aa3ff"
DANGER = "#ff5d7a"
DANGER_HOVER = "#ff7d94"
TEXT = "#e9ecf3"
MUTED = "#7d8498"
LOG_BG = "#0a0c10"
LOG_FG = "#a8c4ff"

FONT = ("Segoe UI", 10)
FONT_BOLD = ("Segoe UI Semibold", 10)
FONT_TITLE = ("Segoe UI Semibold", 18)
FONT_SMALL = ("Segoe UI", 9)
FONT_LOG = ("Consolas", 9)

OPTIONS = [
    ("private", "Личные чаты и боты", "удалить только у тебя, у собеседника останется"),
    ("groups", "Группы", "выйти из обычных групп и супергрупп"),
    ("channels", "Каналы", "выйти из каналов"),
    ("owned", "Мои группы и каналы", "трогать и те, что создал сам (обычно пропускаются)"),
    ("contacts", "Контакты", "удалить все контакты из телефонной книги"),
    ("blocked", "Заблокированные", "разблокировать всех"),
    ("bots", "Подозрительные боты (фарси/арабский)", "блокирует и удаляет чат с непроверенными ботами на арабском/фарси"),
]


# ================== конфиг и аккаунты ==================

def load_data():
    """Возвращает {"accounts": [...], "active": id}. Переносит старый формат с одним аккаунтом."""
    empty = {"accounts": [], "active": None}
    if not os.path.exists(CONFIG_PATH):
        return empty
    try:
        with open(CONFIG_PATH, "r", encoding="utf-8") as f:
            data = json.load(f)
    except Exception:
        return empty

    if "accounts" not in data:
        # старый формат: один аккаунт в корне файла
        if data.get("api_id") and data.get("api_hash") and data.get("phone"):
            acc = {
                "id": "main",
                "name": "Основной",
                "api_id": int(data["api_id"]),
                "api_hash": data["api_hash"],
                "phone": data["phone"],
                "session": "tg_cleanup_session",  # старый файл входа остаётся на месте
            }
            return {"accounts": [acc], "active": "main"}
        return empty

    data.setdefault("accounts", [])
    data.setdefault("active", None)
    return data


def save_data(data):
    with open(CONFIG_PATH, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)


def session_base(acc):
    return os.path.join(HERE, acc["session"])


def delete_session_files(acc):
    base = session_base(acc)
    for path in (base + ".session", base + ".session-journal"):
        if os.path.exists(path):
            os.remove(path)


# ================== виджеты ==================

class QueueWriter:
    """Перенаправляет print() в окно лога."""
    def __init__(self, q):
        self.q = q

    def write(self, s):
        if s:
            self.q.put(("log", s))

    def flush(self):
        pass


def flat_button(parent, text, command, color=ACCENT, hover=ACCENT_HOVER, fg="white", font=FONT_BOLD):
    btn = tk.Button(
        parent, text=text, command=command,
        bg=color, fg=fg, activebackground=hover, activeforeground=fg,
        font=font, relief="flat", bd=0, padx=16, pady=8, cursor="hand2",
    )
    btn.bind("<Enter>", lambda e: btn.config(bg=hover) if btn["state"] != "disabled" else None)
    btn.bind("<Leave>", lambda e: btn.config(bg=color) if btn["state"] != "disabled" else None)
    return btn


def card(parent, title=None):
    outer = tk.Frame(parent, bg=BG)
    outer.pack(fill="x", padx=24, pady=(10, 0))
    inner = tk.Frame(outer, bg=CARD, padx=16, pady=12)
    inner.pack(fill="x")
    if title:
        tk.Label(inner, text=title.upper(), bg=CARD, fg=MUTED, font=FONT_SMALL).pack(anchor="w", pady=(0, 6))
    return inner


def styled_check(parent, text, var, hint=None, fg=TEXT):
    row = tk.Frame(parent, bg=CARD)
    row.pack(fill="x", pady=2)
    tk.Checkbutton(
        row, text=text, variable=var,
        bg=CARD, fg=fg, activebackground=CARD, activeforeground=fg,
        selectcolor=CARD_2, font=FONT, anchor="w", highlightthickness=0, bd=0,
    ).pack(side="left")
    if hint:
        tk.Label(row, text=hint, bg=CARD, fg=MUTED, font=FONT_SMALL).pack(side="left", padx=(8, 0))


def styled_entry(parent):
    return tk.Entry(
        parent, bg=CARD_2, fg=TEXT, insertbackground=TEXT, relief="flat",
        font=FONT, highlightthickness=1, highlightbackground=CARD_2,
        highlightcolor=ACCENT, bd=0,
    )


def setup_combobox_style(root):
    style = ttk.Style(root)
    style.theme_use("clam")
    style.configure(
        "Dark.TCombobox",
        fieldbackground=CARD_2, background=CARD_2, foreground=TEXT,
        arrowcolor=TEXT, bordercolor=CARD_2, lightcolor=CARD_2, darkcolor=CARD_2,
        padding=6,
    )
    style.map(
        "Dark.TCombobox",
        fieldbackground=[("readonly", CARD_2), ("disabled", CARD)],
        foreground=[("readonly", TEXT), ("disabled", MUTED)],
        selectbackground=[("readonly", CARD_2)],
        selectforeground=[("readonly", TEXT)],
    )
    root.option_add("*TCombobox*Listbox.background", CARD_2)
    root.option_add("*TCombobox*Listbox.foreground", TEXT)
    root.option_add("*TCombobox*Listbox.selectBackground", ACCENT)
    root.option_add("*TCombobox*Listbox.selectForeground", "white")
    root.option_add("*TCombobox*Listbox.font", FONT)


# ================== приложение ==================

def enable_sharp_text():
    """На Windows без этого текст и окно размываются при масштабе 125%/150%."""
    if sys.platform != "win32":
        return
    try:
        import ctypes
        ctypes.windll.shcore.SetProcessDpiAwareness(1)
    except Exception:
        try:
            ctypes.windll.user32.SetProcessDPIAware()
        except Exception:
            pass


class App:
    def __init__(self, root):
        self.root = root
        self.root.title("Очистка Telegram")
        icon = os.path.join(BUNDLE, "icon.ico")
        if os.path.exists(icon):
            try:
                self.root.iconbitmap(icon)
            except Exception:
                pass
        self.root.geometry("680x860")
        self.root.minsize(600, 740)
        self.root.configure(bg=BG)
        setup_combobox_style(self.root)

        self.ui = queue.Queue()
        self.running = False
        self.data = load_data()
        self.setup_mode = "add"

        self.build_main()
        self.build_setup()
        self.refresh_accounts()

        if self.data["accounts"]:
            self.show_main()
        else:
            self.show_setup("add")

        self.root.after(80, self.poll)

    # ---------- аккаунты ----------

    def active_account(self):
        for acc in self.data["accounts"]:
            if acc["id"] == self.data.get("active"):
                return acc
        return None

    def refresh_accounts(self):
        names = [f'{a["name"]}  ({a["phone"]})' for a in self.data["accounts"]]
        self.combo["values"] = names
        acc = self.active_account()
        if acc:
            self.combo.current(self.data["accounts"].index(acc))
            self.account_info.config(text=f'Вход: {acc["name"]}, телефон {acc["phone"]}')
        else:
            self.combo.set("")
            self.account_info.config(text="Аккаунтов пока нет. Нажми «Добавить».")

    def on_account_selected(self, _event=None):
        idx = self.combo.current()
        if idx >= 0:
            self.data["active"] = self.data["accounts"][idx]["id"]
            save_data(self.data)
            self.refresh_accounts()

    # ---------- экраны ----------

    def build_main(self):
        self.main = tk.Frame(self.root, bg=BG)

        header = tk.Frame(self.main, bg=BG)
        header.pack(fill="x", padx=24, pady=(22, 0))
        tk.Label(header, text="Очистка Telegram", bg=BG, fg=TEXT, font=FONT_TITLE).pack(side="left")

        tk.Label(self.main, text="Выбери аккаунт и отметь, что почистить", bg=BG, fg=MUTED, font=FONT).pack(anchor="w", padx=24, pady=(2, 0))

        acc_card = card(self.main, "Аккаунт")
        row = tk.Frame(acc_card, bg=CARD)
        row.pack(fill="x")
        self.combo = ttk.Combobox(row, state="readonly", style="Dark.TCombobox", font=FONT)
        self.combo.pack(side="left", fill="x", expand=True)
        self.combo.bind("<<ComboboxSelected>>", self.on_account_selected)
        flat_button(row, "Добавить", lambda: self.show_setup("add"), CARD_2, CARD_HOVER, TEXT, FONT).pack(side="left", padx=(8, 0))
        flat_button(row, "Изменить", lambda: self.show_setup("edit"), CARD_2, CARD_HOVER, TEXT, FONT).pack(side="left", padx=(6, 0))
        self.account_info = tk.Label(acc_card, text="", bg=CARD, fg=MUTED, font=FONT_SMALL)
        self.account_info.pack(anchor="w", pady=(8, 0))

        options_card = card(self.main, "Что чистить")
        self.vars = {}
        for key, label, hint in OPTIONS:
            var = tk.BooleanVar(value=False)
            self.vars[key] = var
            styled_check(options_card, label, var, hint)

        mode_card = card(self.main, "Режим")
        self.run_var = tk.BooleanVar(value=False)
        styled_check(mode_card, "Реально выполнить", self.run_var, "без галочки только показ, ничего не меняется", fg=DANGER)

        filt_card = card(self.main, "Скорость и фильтры")
        speed_row = tk.Frame(filt_card, bg=CARD)
        speed_row.pack(fill="x")
        tk.Label(speed_row, text="Скорость:", bg=CARD, fg=TEXT, font=FONT).pack(side="left")
        self.speed_var = tk.StringVar(value="normal")
        for val, text in (("fast", "Быстро"), ("normal", "Обычно"), ("slow", "Медленно")):
            tk.Radiobutton(
                speed_row, text=text, value=val, variable=self.speed_var,
                bg=CARD, fg=TEXT, selectcolor=CARD_2, activebackground=CARD,
                activeforeground=TEXT, font=FONT, highlightthickness=0, bd=0,
            ).pack(side="left", padx=(8, 0))
        bots_row = tk.Frame(filt_card, bg=CARD)
        bots_row.pack(fill="x", pady=(8, 0))
        self.keep_bots_var = tk.BooleanVar(value=False)
        tk.Checkbutton(
            bots_row, text="При разблокировке не трогать ботов (останутся в ЧС)", variable=self.keep_bots_var,
            bg=CARD, fg=TEXT, selectcolor=CARD_2, activebackground=CARD,
            activeforeground=TEXT, font=FONT, highlightthickness=0, bd=0,
        ).pack(side="left")

        recent_row = tk.Frame(filt_card, bg=CARD)
        recent_row.pack(fill="x", pady=(8, 0))
        self.bots_recent_var = tk.BooleanVar(value=False)
        tk.Checkbutton(
            recent_row, text="Подозрительные боты: удалять, даже если переписка недавняя", variable=self.bots_recent_var,
            bg=CARD, fg=TEXT, selectcolor=CARD_2, activebackground=CARD,
            activeforeground=TEXT, font=FONT, highlightthickness=0, bd=0,
        ).pack(side="left")

        old_row = tk.Frame(filt_card, bg=CARD)
        old_row.pack(fill="x", pady=(8, 0))
        self.old_var = tk.BooleanVar(value=False)
        tk.Checkbutton(
            old_row, text="Только чаты без сообщений дольше", variable=self.old_var,
            bg=CARD, fg=TEXT, selectcolor=CARD_2, activebackground=CARD,
            activeforeground=TEXT, font=FONT, highlightthickness=0, bd=0,
        ).pack(side="left")
        self.months_var = tk.StringVar(value="6")
        tk.Spinbox(
            old_row, from_=1, to=60, width=4, textvariable=self.months_var,
            bg=CARD_2, fg=TEXT, buttonbackground=CARD_2, relief="flat", font=FONT,
        ).pack(side="left", padx=6)
        tk.Label(old_row, text="мес.", bg=CARD, fg=MUTED, font=FONT).pack(side="left")

        skip_card = card(self.main, "Не трогать диалоги, в названии которых есть (через запятую)")
        self.skip_entry = styled_entry(skip_card)
        self.skip_entry.pack(fill="x", ipady=6)

        btns = tk.Frame(self.main, bg=BG)
        btns.pack(fill="x", padx=24, pady=(14, 0))
        flat_button(btns, "Выбрать всё", self.select_all, CARD_2, CARD_HOVER, TEXT, FONT).pack(side="left")
        flat_button(btns, "Снять всё", self.clear_all, CARD_2, CARD_HOVER, TEXT, FONT).pack(side="left", padx=6)
        flat_button(btns, "Войти в аккаунт", self.login_clicked, CARD_2, CARD_HOVER, TEXT, FONT).pack(side="left")
        self.start_btn = flat_button(btns, "Старт", self.start_clicked, ACCENT, ACCENT_HOVER)
        self.start_btn.pack(side="right")
        self.stop_btn = flat_button(btns, "Стоп", self.stop_clicked, CARD_2, CARD_HOVER, DANGER, FONT)
        self.stop_btn.pack(side="right", padx=(0, 8))
        self.stop_btn.config(state="disabled")

        log_card = card(self.main, "Журнал")
        log_card.master.pack(fill="both", expand=True, pady=(12, 18))
        log_card.pack_configure(fill="both", expand=True)
        log_frame = tk.Frame(log_card, bg=CARD)
        log_frame.pack(fill="both", expand=True)
        self.log = tk.Text(
            log_frame, bg=LOG_BG, fg=LOG_FG, font=FONT_LOG, relief="flat", bd=0,
            wrap="word", state="disabled", padx=10, pady=8, insertbackground=LOG_FG,
        )
        self.log.pack(side="left", fill="both", expand=True)
        scroll = tk.Scrollbar(log_frame, command=self.log.yview, bg=CARD, troughcolor=CARD)
        scroll.pack(side="right", fill="y")
        self.log.config(yscrollcommand=scroll.set)

    def build_setup(self):
        self.setup = tk.Frame(self.root, bg=BG)

        self.setup_title = tk.Label(self.setup, text="", bg=BG, fg=TEXT, font=FONT_TITLE)
        self.setup_title.pack(anchor="w", padx=24, pady=(22, 0))
        tk.Label(
            self.setup,
            text="Ключи API бери на my.telegram.org → API development tools",
            bg=BG, fg=MUTED, font=FONT,
        ).pack(anchor="w", padx=24, pady=(2, 0))

        form = card(self.setup, "Аккаунт")
        self.e_name = self._field(form, "Название (любое, например «Личный» или «Работа»)")
        self.e_id = self._field(form, "API ID (число)")
        self.e_hash = self._field(form, "API Hash")
        self.e_phone = self._field(form, "Телефон с кодом страны, например +380...")

        tk.Label(
            self.setup,
            text="Код из Telegram и пароль двухэтапной проверки программа спросит сама при входе.",
            bg=BG, fg=MUTED, font=FONT_SMALL, wraplength=600, justify="left",
        ).pack(anchor="w", padx=24, pady=(10, 0))

        btns = tk.Frame(self.setup, bg=BG)
        btns.pack(fill="x", padx=24, pady=(18, 0))
        flat_button(btns, "Сохранить", self.save_setup, ACCENT, ACCENT_HOVER).pack(side="left")
        flat_button(btns, "Назад", self.show_main, CARD_2, CARD_HOVER, TEXT, FONT).pack(side="left", padx=8)
        self.btn_logout = flat_button(btns, "Удалить сессию входа", self.logout, CARD_2, CARD_HOVER, DANGER, FONT)
        self.btn_logout.pack(side="right", padx=(6, 0))
        self.btn_delete = flat_button(btns, "Удалить аккаунт", self.delete_account, DANGER, DANGER_HOVER)
        self.btn_delete.pack(side="right")

    def _field(self, parent, label):
        tk.Label(parent, text=label, bg=CARD, fg=MUTED, font=FONT_SMALL).pack(anchor="w", pady=(6, 2))
        e = styled_entry(parent)
        e.pack(fill="x", ipady=6)
        return e

    def show_main(self):
        self.setup.pack_forget()
        self.refresh_accounts()
        self.main.pack(fill="both", expand=True)

    def show_setup(self, mode):
        self.setup_mode = mode
        acc = self.active_account() if mode == "edit" else None
        if mode == "edit" and not acc:
            mode = self.setup_mode = "add"

        self.setup_title.config(text="Изменить аккаунт" if mode == "edit" else "Новый аккаунт")
        for e in (self.e_name, self.e_id, self.e_hash, self.e_phone):
            e.delete(0, "end")
        if acc:
            self.e_name.insert(0, acc["name"])
            self.e_id.insert(0, str(acc["api_id"]))
            self.e_hash.insert(0, acc["api_hash"])
            self.e_phone.insert(0, acc["phone"])

        state = "normal" if acc else "disabled"
        self.btn_logout.config(state=state)
        self.btn_delete.config(state=state)
        self.main.pack_forget()
        self.setup.pack(fill="both", expand=True)

    # ---------- действия ----------

    def save_setup(self):
        name = self.e_name.get().strip()
        api_id = self.e_id.get().strip()
        api_hash = self.e_hash.get().strip()
        phone = self.e_phone.get().strip()
        if not api_id.isdigit() or not api_hash or not phone.startswith("+"):
            messagebox.showwarning("Проверь данные", "API ID — число, API Hash не пустой, телефон начинается с +")
            return
        if not name:
            name = phone

        if self.setup_mode == "edit":
            acc = self.active_account()
            acc.update(name=name, api_id=int(api_id), api_hash=api_hash, phone=phone)
        else:
            os.makedirs(SESSIONS_DIR, exist_ok=True)
            acc_id = uuid.uuid4().hex[:10]
            acc = {
                "id": acc_id,
                "name": name,
                "api_id": int(api_id),
                "api_hash": api_hash,
                "phone": phone,
                "session": os.path.join("sessions", acc_id),
            }
            self.data["accounts"].append(acc)
            self.data["active"] = acc_id

        save_data(self.data)
        self.show_main()

    def delete_account(self):
        acc = self.active_account()
        if not acc:
            return
        if not messagebox.askyesno(
            "Удалить аккаунт",
            f'Удалить «{acc["name"]}» из программы? Вход в этот аккаунт тоже будет стёрт.\n'
            "Сам аккаунт в Telegram не удаляется.",
        ):
            return
        delete_session_files(acc)
        self.data["accounts"] = [a for a in self.data["accounts"] if a["id"] != acc["id"]]
        self.data["active"] = self.data["accounts"][0]["id"] if self.data["accounts"] else None
        save_data(self.data)
        if self.data["accounts"]:
            self.show_main()
        else:
            self.show_setup("add")

    def logout(self):
        acc = self.active_account()
        if not acc:
            return
        if not messagebox.askyesno("Удалить сессию", "Сессия входа будет удалена. Придётся входить заново. Продолжить?"):
            return
        delete_session_files(acc)
        messagebox.showinfo("Готово", "Сессия удалена.")

    def select_all(self):
        for v in self.vars.values():
            v.set(True)

    def clear_all(self):
        for v in self.vars.values():
            v.set(False)

    def collect_args(self):
        try:
            months = int(self.months_var.get())
        except ValueError:
            months = 6
        args = SimpleNamespace(
            run=self.run_var.get(),
            skip=[s.strip() for s in self.skip_entry.get().split(",") if s.strip()],
            speed=self.speed_var.get(),
            older_months=max(1, min(months, 60)) if self.old_var.get() else 0,
            keep_bots_blocked=self.keep_bots_var.get(),
            bots_even_recent=self.bots_recent_var.get(),
        )
        for key, var in self.vars.items():
            setattr(args, key, var.get())
        return args

    def require_account(self):
        if not self.active_account():
            messagebox.showwarning("Нет аккаунта", "Сначала добавь аккаунт.")
            self.show_setup("add")
            return None
        return self.active_account()

    def login_clicked(self):
        if self.running:
            return
        acc = self.require_account()
        if acc:
            self.start_job("login", None, dict(acc))

    def start_clicked(self):
        if self.running:
            return
        acc = self.require_account()
        if not acc:
            return
        args = self.collect_args()
        if not any([args.private, args.groups, args.channels, args.contacts, args.blocked, args.bots]):
            messagebox.showwarning("Нет выбора", "Отметь хотя бы одну категорию.")
            return
        if args.run and not self.confirm_word(acc["name"]):
            return
        self.start_job("clean", args, dict(acc))

    def confirm_word(self, name):
        """Окно, где надо напечатать УДАЛИТЬ, чтобы выполнить реальную чистку."""
        top = tk.Toplevel(self.root)
        top.title("Подтверждение")
        top.configure(bg=CARD)
        top.transient(self.root)
        top.resizable(False, False)
        result = {"ok": False}

        tk.Label(
            top,
            text=(f'Очистка аккаунта «{name}» выполнится НАСТОЯЩИМ образом.\n'
                  "Часть действий необратима: выход из чатов, удаление переписки у тебя, разблокировка людей.\n"
                  "Если ещё не делал экспорт данных Telegram, сделай его сначала."),
            bg=CARD, fg=TEXT, font=FONT, justify="left", wraplength=460,
        ).pack(padx=20, pady=(18, 10), anchor="w")
        tk.Label(top, text="Чтобы продолжить, напиши УДАЛИТЬ", bg=CARD, fg=MUTED, font=FONT_SMALL).pack(padx=20, anchor="w")
        entry = styled_entry(top)
        entry.pack(fill="x", padx=20, ipady=6, pady=(4, 12))

        btns = tk.Frame(top, bg=CARD)
        btns.pack(fill="x", padx=20, pady=(0, 18))

        def confirm():
            result["ok"] = True
            top.destroy()

        ok_btn = flat_button(btns, "Выполнить", confirm, DANGER, DANGER_HOVER)
        ok_btn.config(state="disabled")
        ok_btn.pack(side="right")
        flat_button(btns, "Отмена", top.destroy, CARD_2, CARD_HOVER, TEXT, FONT).pack(side="right", padx=8)

        def check(_event=None):
            ok = entry.get().strip().upper() == "УДАЛИТЬ"
            ok_btn.config(state="normal" if ok else "disabled")

        entry.bind("<KeyRelease>", check)
        top.grab_set()
        entry.focus_set()
        self.root.wait_window(top)
        return result["ok"]

    def stop_clicked(self):
        cleanup.STOP = True
        self.log_write("Останавливаю... уже сделанное сохранится.\n")
        self.stop_btn.config(state="disabled")

    def start_job(self, job, args, acc):
        cleanup.STOP = False
        self.set_running(True)
        self.log_clear()
        threading.Thread(target=self.run_job, args=(job, args, acc), daemon=True).start()

    def set_running(self, on):
        self.running = on
        if on:
            self.start_btn.config(state="disabled", text="Работает...", bg=CARD_2, fg=MUTED)
            self.stop_btn.config(state="normal")
            self.combo.config(state="disabled")
        else:
            self.start_btn.config(state="normal", text="Старт", bg=ACCENT, fg="white")
            self.stop_btn.config(state="disabled")
            self.combo.config(state="readonly")

    # ---------- фон: телеграм ----------

    def run_job(self, job, args, acc):
        old_stdout = sys.stdout
        sys.stdout = QueueWriter(self.ui)
        try:
            asyncio.run(self.job_async(job, args, acc))
        except Exception as e:
            print(f"Ошибка: {e}")
        finally:
            sys.stdout = old_stdout
            self.ui.put(("done",))

    def ask(self, title, prompt, secret=False):
        """Вызывается из фонового потока: спрашивает у пользователя в главном окне."""
        ev = threading.Event()
        box = {}
        self.ui.put(("ask", title, prompt, secret, ev, box))
        ev.wait()
        return box.get("value", "")

    async def job_async(self, job, args, acc):
        print(f'Аккаунт: {acc["name"]}')
        client = TelegramClient(session_base(acc), acc["api_id"], acc["api_hash"])
        await client.start(
            phone=acc["phone"],
            code_callback=lambda: self.ask("Код входа", "Введи код из Telegram:"),
            password=lambda: self.ask("Пароль 2FA", "Введи пароль двухэтапной проверки:", secret=True),
        )
        try:
            me = await client.get_me()
            print(f"Вошли как: {me.first_name}")
            if job == "login":
                print("Вход выполнен. Теперь можно запускать очистку.")
                return
            print("РЕЖИМ: " + ("РЕАЛЬНОЕ выполнение" if args.run else "тест (ничего не меняется)"))
            cleanup.PAUSE = cleanup.SPEEDS.get(args.speed, cleanup.PAUSE)
            try:
                await cleanup.clean_dialogs(client, args)
                await cleanup.clean_contacts(client, args)
                await cleanup.clean_blocked(client, args)
                print("Готово.")
            except cleanup.StopRequested:
                print("Остановлено. Уже сделанное сохранено.")
        finally:
            await client.disconnect()

    # ---------- обработка очереди ----------

    def poll(self):
        try:
            while True:
                item = self.ui.get_nowait()
                kind = item[0]
                if kind == "log":
                    self.log_write(item[1])
                elif kind == "done":
                    self.set_running(False)
                elif kind == "ask":
                    _, title, prompt, secret, ev, box = item
                    value = simpledialog.askstring(
                        title, prompt, parent=self.root, show="*" if secret else None
                    )
                    box["value"] = value or ""
                    ev.set()
        except queue.Empty:
            pass
        self.root.after(80, self.poll)

    def log_write(self, text):
        self.log.config(state="normal")
        self.log.insert("end", text)
        self.log.see("end")
        self.log.config(state="disabled")

    def log_clear(self):
        self.log.config(state="normal")
        self.log.delete("1.0", "end")
        self.log.config(state="disabled")


if __name__ == "__main__":
    enable_sharp_text()
    root = tk.Tk()
    try:
        # Масштаб шрифтов под настройки экрана Windows
        root.tk.call("tk", "scaling", root.winfo_fpixels("1i") / 72)
    except Exception:
        pass
    App(root)
    root.mainloop()
