"""Standalone Windows desktop translator. Tk runs on the UI thread; OCR and speech run separately."""

import argparse
import json
import os
import queue
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from assets import DATA
from engine import Engine, NAMES, caption_ink, language_codes, names, speech_languages


def display_language():
    import ctypes
    from locale import windows_locale
    return windows_locale.get(ctypes.windll.kernel32.GetUserDefaultUILanguage(), "en").replace("_", "-")


def language_defaults(tag, supported):
    from babel import Locale, UnknownLocaleError
    tables = json.loads(Path(__file__).with_name("languages.json").read_text("utf-8"))
    try:
        loc = Locale.parse(tag, sep="-")
    except (ValueError, UnknownLocaleError):
        loc = Locale("en")
    code = loc.language
    if code == "zh":
        code = "zh-Hant" if loc.script == "Hant" or loc.territory in ("TW", "HK", "MO") else "zh-Hans"
    strings = next((tables[k] for k in (tag, code, loc.language) if k in tables), tables["en"])
    return code if code in supported or code in ("zh-Hans", "zh-Hant") else "en", str(loc), strings


def preferences():
    try:
        return json.loads((DATA / "settings.json").read_text("utf-8"))
    except (OSError, ValueError):
        return {}


def write_settings(values):
    DATA.mkdir(parents=True, exist_ok=True)
    temp = DATA / "settings.new"
    temp.write_text(json.dumps(values, ensure_ascii=False), "utf-8")
    os.replace(temp, DATA / "settings.json")


class Recorder:
    def __init__(self):
        self.stream = None
        self.blocks = []

    def start(self):
        import sounddevice as sd

        device = sd.query_devices(kind="input")
        self.rate = round(device["default_samplerate"])
        self.blocks = []
        self.stream = sd.InputStream(
            channels=min(2, int(device["max_input_channels"])),
            samplerate=self.rate,
            dtype="float32",
            callback=self.add,
        )
        self.stream.start()

    def add(self, data, frames, timestamp, status):
        self.blocks.append(data.copy())

    def finish(self):
        import numpy as np

        if self.stream:
            try:
                self.stream.stop()
            finally:
                self.stream.close()
                self.stream = None
        parts, self.blocks = self.blocks, []
        return np.concatenate(parts) if parts else np.empty(
            0, dtype="float32"
        ), getattr(self, "rate", 16000)


class LanguagePicker:
    def __init__(self, parent, title, entries, value, changed):
        import tkinter as tk
        from tkinter import ttk

        self.entries, self.value, self.changed = entries, value, changed
        self.caption = tk.StringVar()
        self.title = title
        self.frame = ttk.Frame(parent)
        ttk.Label(
            self.frame, textvariable=self.caption, font=("Segoe UI", 10, "bold")
        ).pack(anchor="w")
        self.query = tk.StringVar()
        entry = ttk.Entry(self.frame, textvariable=self.query)
        entry.pack(fill="x", pady=(5, 3))
        box = ttk.Frame(self.frame)
        box.pack(fill="both", expand=True)
        self.list = tk.Listbox(
            box, height=5, width=18, exportselection=False, activestyle="dotbox"
        )
        bar = ttk.Scrollbar(box, orient="vertical", command=self.list.yview)
        self.list.config(yscrollcommand=bar.set)
        bar.pack(side="right", fill="y")
        self.list.pack(side="left", fill="both", expand=True)
        self.query.trace_add("write", lambda *_: self.filter())
        self.list.bind("<<ListboxSelect>>", self.choose)
        entry.bind("<Return>", self.first)
        self.filter()

    def filter(self):
        q = self.query.get().strip().casefold()
        self.filtered = sorted(
            (
                code
                for code, label in self.entries.items()
                if q in (label + " " + NAMES.get(code, "")).casefold()
            ),
            key=lambda code: (
                code != self.value,
                code not in NAMES,
                self.entries[code],
            ),
        )
        self.list.delete(0, "end")
        for code in self.filtered:
            self.list.insert("end", self.entries[code])
        self.caption.set(
            self.title + "　" + self.entries.get(self.value, self.value).split(" · ")[0]
        )
        if self.value in self.filtered:
            self.list.selection_set(self.filtered.index(self.value))

    def first(self, event):
        if self.filtered:
            self.list.selection_clear(0, "end")
            self.list.selection_set(0)
            self.choose(event)
        return "break"

    def choose(self, event):
        selected = self.list.curselection()
        if selected and self.filtered[selected[0]] != self.value:
            self.value = self.filtered[selected[0]]
            self.caption.set(
                self.title + "　" + self.entries[self.value].split(" · ")[0]
            )
            self.changed(self.value)


class Desktop:
    def __init__(self, root, instance):
        import tkinter as tk
        from tkinter import ttk
        import native

        self.root = root
        self.instance = instance
        self.tk = tk
        self.ttk = ttk
        self.q = queue.Queue()
        self.keys = native.Keyboard(self.q)
        self.data = preferences()
        self.models = DATA / "models"
        default, self.display, self.labels = language_defaults(display_language(), language_codes(self.models))
        self.screen_target = self.data.get("target") or default
        self.voice_target = self.data.get("voiceTarget", self.screen_target)
        self.source = self.data.get("source", "auto")
        self.spoken = self.data.get("spoken", "auto")
        self.screen_engine = Engine(self.models)
        self.voice_engine = Engine(self.models)
        self.ocr_worker = ThreadPoolExecutor(1)
        self.mt_worker = ThreadPoolExecutor(1)
        self.voice_worker = ThreadPoolExecutor(1)
        self.region = None
        self.selector = None
        self.generation = 0
        self.rows = []
        self.captions = []
        self.cache = {}
        self.failed = {}
        self.pending = None
        self.ocr_busy = False
        self.mt_busy = False
        self.signature = None
        self.last_grab = 0
        self.unprotected = []
        self.recorder = Recorder()
        self.voice = None
        self.voice_busy = False
        self.last_result = ""
        self.reader = None
        self.keyboard_target = None
        self.serial = 0
        self.deadline = 0
        self.row_snapshot = None
        self.status = tk.StringVar(value="就緒")
        self.use_functions = tk.BooleanVar(
            value=bool(self.data.get("functionKeys", False))
        )
        self.keys.function_keys = self.use_functions.get()
        root.title("聽寫翻譯")
        root.minsize(610, 475)
        outer = ttk.Frame(root, padding=18)
        outer.pack(fill="both", expand=True)
        entries = {
            c: names(c, self.display) for c in language_codes(self.models) + ["zh-Hant", "zh-Hans"]
        }
        targets = ttk.Frame(outer)
        targets.pack(fill="both", expand=True, pady=(0, 10))
        targets.columnconfigure((0, 1), weight=1, uniform="target")
        targets.rowconfigure(0, weight=1)
        self.screen_picker = LanguagePicker(
            targets, self.labels["Read in"], entries, self.screen_target, self.set_screen_target
        )
        self.voice_picker = LanguagePicker(
            targets, self.labels["Reply in"], entries, self.voice_target, self.set_voice_target
        )
        self.screen_picker.frame.grid(row=0, column=0, sticky="nsew", padx=(0, 7))
        self.voice_picker.frame.grid(row=0, column=1, sticky="nsew", padx=(7, 0))
        ttk.Separator(outer).pack(fill="x")
        controls = ttk.Frame(outer)
        controls.pack(fill="x", pady=8)
        self.option(
            controls,
            0,
            "畫面原文",
            ["auto", "en", "zh-Hant", "zh-Hans", "ja", "fr", "de", "es", "da"],
            self.source,
            self.set_source,
        )
        self.option(
            controls,
            1,
            "我講",
            ["auto"] + speech_languages(self.models),
            self.spoken,
            self.set_spoken,
        )
        ttk.Label(outer, text="右 Ctrl＋右 Alt　圈選／停止畫面翻譯").pack(anchor="w")
        ttk.Label(outer, text="按住右 Alt 講原文　·　按住右 Win＋右 Alt 講譯文").pack(
            anchor="w"
        )
        ttk.Checkbutton(
            outer,
            text="另外用 F8 講原文、F9 講譯文",
            variable=self.use_functions,
            command=self.set_keys,
        ).pack(anchor="w")
        actions = ttk.Frame(outer)
        actions.pack(fill="x", pady=(12, 3))
        self.region_btn = ttk.Button(actions, text="圈選範圍…", command=self.toggle)
        self.region_btn.pack(side="left")
        ttk.Button(actions, text="完整譯文", command=self.show_reader).pack(
            side="left", padx=5
        )
        ttk.Button(actions, text="重試未譯", command=self.retry).pack(side="left")
        ttk.Button(actions, text="上次聽寫", command=self.recover).pack(
            side="left", padx=5
        )
        ttk.Label(outer, textvariable=self.status, wraplength=500).pack(
            anchor="w", pady=(8, 2)
        )
        root.protocol("WM_DELETE_WINDOW", self.close)
        self.keys.start()
        root.after(40, self.poll)
        if "target" not in self.data and "voiceTarget" not in self.data:
            self.first_run(entries)

    def first_run(self, entries):
        dialog = self.tk.Toplevel(self.root)
        dialog.title(self.labels["Translation languages"])
        dialog.transient(self.root)
        choices = [self.screen_target, self.voice_target]
        for column, key in enumerate(("Read in", "Reply in")):
            picker = LanguagePicker(dialog, self.labels[key], entries, choices[column],
                                    lambda code, i=column: choices.__setitem__(i, code))
            picker.frame.grid(row=0, column=column, padx=10, pady=10, sticky="nsew")
        def save():
            self.screen_target, self.voice_target = choices
            for picker, value in zip((self.screen_picker, self.voice_picker), choices):
                picker.value = value
                picker.filter()
            self.saved(False)
            dialog.destroy()
        self.ttk.Button(dialog, text=self.labels["Save"], command=save).grid(row=1, column=1, sticky="e", padx=10, pady=8)
        dialog.grab_set()

    def option(self, parent, row, title, codes, current, save):
        t = self.ttk
        t.Label(parent, text=title).grid(row=row, column=0, sticky="w", pady=2)
        labels = ["自動辨認" if c == "auto" else names(c) for c in codes]
        combo = t.Combobox(parent, values=labels, state="readonly", width=35)
        combo.grid(row=row, column=1, padx=8, pady=2, sticky="w")
        combo.current(codes.index(current) if current in codes else 0)
        combo.bind("<<ComboboxSelected>>", lambda e: save(codes[combo.current()]))

    def set_screen_target(self, code):
        self.screen_target = code
        self.saved(True)

    def set_voice_target(self, code):
        self.voice_target = code
        self.saved(False)

    def set_source(self, code):
        self.source = code
        self.saved(True)

    def set_spoken(self, code):
        self.spoken = code
        self.saved(False)

    def set_keys(self):
        self.keys.function_keys = self.use_functions.get()
        self.saved(False)

    def saved(self, refresh):
        write_settings(
            dict(
                target=self.screen_target,
                voiceTarget=self.voice_target,
                source=self.source,
                spoken=self.spoken,
                functionKeys=self.use_functions.get(),
            )
        )
        if refresh and self.region:
            self.generation += 1
            self.cache.clear()
            self.failed.clear()
            self.signature = None
            self.rows = []
            self.paint()
        self.status.set("已儲存")

    def select(self):
        if self.selector or self.region or self.voice:
            return
        import native

        self.mt_worker.submit(self.screen_engine.prepare_translation)
        x, y, w, h = native.virtual_area()
        self.root.iconify()
        s = self.tk.Toplevel(self.root)
        self.selector = s
        s.withdraw()
        s.overrideredirect(True)
        s.configure(bg="black")
        s.attributes("-alpha", 0.35)
        canvas = self.tk.Canvas(s, bg="black", highlightthickness=0, cursor="crosshair")
        canvas.pack(fill="both", expand=True)
        canvas.create_text(
            25,
            25,
            text="拖曳圈選要翻譯嘅文字　·　Esc 取消",
            anchor="nw",
            fill="white",
            font=("Segoe UI", 17),
        )
        start = []
        box = []

        def down(e):
            start[:] = [e.x_root, e.y_root]
            if box:
                canvas.delete(box.pop())
            box.append(
                canvas.create_rectangle(e.x, e.y, e.x, e.y, outline="white", width=3)
            )

        def drag(e):
            if start and box:
                canvas.coords(
                    box[0], start[0] - x, start[1] - y, e.x_root - x, e.y_root - y
                )

        def up(e):
            if not start:
                return
            l, r = sorted((start[0], e.x_root))
            t, b = sorted((start[1], e.y_root))
            self.stop()
            if r - l >= 12 and b - t >= 10:
                self.region = (l, t, r, b)
                self.status.set("範圍翻譯中")
                self.region_btn.config(text="停止範圍翻譯")

        canvas.bind("<ButtonPress-1>", down)
        canvas.bind("<B1-Motion>", drag)
        canvas.bind("<ButtonRelease-1>", up)
        s.bind("<Escape>", lambda e: self.stop())
        s.deiconify()
        native.place(s, x, y, w, h)
        s.focus_force()

    def toggle(self):
        if self.selector or self.region:
            self.stop()
        else:
            self.select()

    def stop(self):
        if self.selector:
            self.selector.destroy()
            self.selector = None
        self.generation += 1
        self.region = None
        self.rows = []
        self.cache.clear()
        self.failed.clear()
        self.signature = None
        self.paint()
        self.region_btn.config(text="圈選範圍…")
        self.status.set("就緒")

    def retry(self):
        self.failed.clear()
        self.signature = None
        self.status.set("重新辨認")
        self.translate_next()

    def submit(self, pool, tag, generation, fn, *args):
        def work():
            try:
                value = fn(*args)
                self.q.put((tag, (generation, value, None)))
            except Exception as exc:
                self.q.put((tag, (generation, None, str(exc) or type(exc).__name__)))

        pool.submit(work)

    def capture(self, box, source, previous, generation):
        import hashlib, mss
        from PIL import Image

        l, t, r, b = box
        with mss.mss() as display:
            shot = display.grab(dict(left=l, top=t, width=r - l, height=b - t))
        self.q.put(("grabbed", generation))
        sig = hashlib.blake2b(shot.raw, digest_size=12).digest()
        if previous == sig:
            return sig, None
        img = Image.frombytes("RGB", shot.size, shot.rgb)
        return sig, self.screen_engine.recognize(img, source)

    def translate_next(self):
        if self.mt_busy or not self.region:
            return
        for row in self.rows:
            if row.text not in self.cache and row.text not in self.failed:
                self.mt_busy = True
                self.pending = row.text
                self.submit(
                    self.mt_worker,
                    "mt",
                    self.generation,
                    self.screen_engine.translate,
                    row.text,
                    self.screen_target,
                    self.source,
                )
                return

    def paint(self):
        import native

        signature = (tuple((r, self.cache.get(r.text)) for r in self.rows), self.region)
        if self.row_snapshot == signature:
            return
        self.row_snapshot = signature
        for window in self.captions:
            window.destroy()
        self.captions = []
        self.unprotected = []
        if not self.region:
            return
        l, t, r, b = self.region
        import tkinter.font as fonts
        from PIL import Image, ImageTk

        for line in self.rows:
            value = self.cache.get(line.text)
            if not value or value == line.text:
                continue
            x, y, right, bottom = line.box
            size = max(12, min(34, round(line.line_height * 0.83)))
            font = fonts.Font(root=self.root, family="Segoe UI", size=-size)
            neighbor = min(
                (
                    p.box[0]
                    for p in self.rows
                    if p.box[0] > right and p.box[1] < bottom and p.box[3] > y
                ),
                default=r - l,
            )
            width = max(
                1,
                min(
                    neighbor - x,
                    max(
                        right - x + 4,
                        min(font.measure(value) + 8, (right - x) * 1.22 + 25),
                    ),
                ),
            )
            width = int(width)
            height = min(b - t - y, max(size + 4, bottom - y + 4))
            win = self.tk.Toplevel(self.root)
            win.withdraw()
            win.overrideredirect(True)
            palette = line.surface or ((242, 242, 242),) * 4
            base = "#%02x%02x%02x" % palette[0]
            win.configure(bg=base)
            canvas = self.tk.Canvas(
                win, bg=base, bd=0, highlightthickness=0, takefocus=False
            )
            canvas.pack(fill="both", expand=True)
            if len(set(palette)) > 1:
                patch = Image.new("RGB", (2, 2))
                patch.putdata(palette)
                canvas.background_image = ImageTk.PhotoImage(
                    patch.resize((width, height), Image.Resampling.BILINEAR)
                )
                canvas.create_image(0, 0, anchor="nw", image=canvas.background_image)
            if line.count == 1 and font.measure(value) + 4 > width:
                lo, hi = 0, len(value)
                while lo < hi:
                    mid = (lo + hi + 1) // 2
                    if font.measure(value[:mid] + "…") + 4 <= width:
                        lo = mid
                    else:
                        hi = mid - 1
                value = value[:lo] + "…"
            canvas.create_text(
                2,
                1,
                anchor="nw",
                text=value,
                fill=caption_ink(palette),
                font=font,
                width=max(1, width - 4),
            )
            canvas.text_font = font
            self.captions.append(win)
            try:
                # Prepare non-activating styles and exclusion before the first visible paint.
                protected = native.place(
                    win, l + x - 1, t + y - 1, width, height, caption=True
                )
                win.deiconify()
                if not protected:
                    self.unprotected.append(win)
            except Exception as e:
                self.stop()
                self.status.set(str(e))
                return
        if self.reader and self.reader.winfo_exists():
            self.reader_content()

    def reader_content(self):
        body = "\n".join(self.cache.get(row.text, row.text) for row in self.rows)
        self.reader_text.configure(state="normal")
        self.reader_text.delete("1.0", "end")
        self.reader_text.insert("end", body)
        self.reader_text.configure(state="disabled")

    def show_reader(self):
        if not self.reader or not self.reader.winfo_exists():
            self.reader = self.tk.Toplevel(self.root)
            self.reader.title("完整範圍譯文")
            self.reader.geometry("500x260")
            self.reader_text = self.tk.Text(
                self.reader, wrap="word", font=("Segoe UI", 13), padx=12, pady=10
            )
            self.reader_text.pack(fill="both", expand=True)
        self.reader_content()
        self.reader.lift()

    def recover(self):
        if not self.last_result:
            self.status.set("未有聽寫結果")
            return
        win = self.tk.Toplevel(self.root)
        win.title("上次聽寫")
        field = self.tk.Text(win, wrap="word", width=52, height=8)
        field.pack(fill="both", expand=True)
        field.insert("1.0", self.last_result)

        def copy():
            self.root.clipboard_clear()
            self.root.clipboard_append(field.get("1.0", "end-1c"))

        self.ttk.Button(win, text="複製", command=copy).pack(anchor="e")

    def record(self, mode):
        import native

        if self.voice_busy or self.voice or self.selector:
            return
        try:
            self.keyboard_target = native.focus()
        except Exception:
            self.keyboard_target = None
        self.serial = self.keys.serial
        try:
            self.recorder.start()
        except Exception as e:
            self.recorder.finish()
            self.status.set("開咪失敗　" + str(e))
            return
        self.voice = (mode, self.voice_target, self.spoken)
        self.deadline = time.monotonic() + 120
        self.status.set("錄音中")

    def end_voice(self, cancel=False):
        if not self.voice:
            return
        audio, rate = self.recorder.finish()
        mode, target, spoken = self.voice
        self.voice = None
        if cancel:
            self.status.set("已取消錄音")
            return
        self.voice_busy = True
        self.status.set("處理聽寫…")

        def work():
            text, src = self.voice_engine.transcribe(audio, rate, spoken)
            return (
                text
                if mode == "original"
                else self.voice_engine.translate(text, target, src)
            )

        self.submit(self.voice_worker, "voice", 0, work)

    def poll(self):
        import native

        try:
            for action in self.instance.pending():
                if action == "settings":
                    self.root.deiconify()
                    self.root.lift()
                elif action == "stop":
                    self.stop()
                else:
                    self.select()
            while not self.q.empty():
                event, payload = self.q.get_nowait()
                if event == "screen":
                    self.toggle()
                elif event in ("original-start", "translated-start"):
                    self.record(event.split("-")[0])
                elif event == "voice-end":
                    self.end_voice()
                elif event == "cancel":
                    self.end_voice(True)
                elif event == "error":
                    self.status.set(payload)
                elif event == "grabbed":
                    if payload == self.generation:
                        for win in self.unprotected:
                            native.visible(win, True)
                else:
                    gen, value, error = payload
                    if event == "ocr":
                        self.ocr_busy = False
                        if gen != self.generation:
                            continue
                        if error:
                            self.stop()
                            self.status.set("認字失敗　" + error)
                            continue
                        self.signature, rows = value
                        if rows is not None:
                            self.rows = rows
                            if len(self.cache) > 256:
                                self.cache = {
                                    r.text: self.cache[r.text]
                                    for r in rows
                                    if r.text in self.cache
                                }
                            self.failed = {
                                r.text: self.failed[r.text]
                                for r in rows
                                if r.text in self.failed
                            }
                            self.paint()
                    elif event == "mt":
                        self.mt_busy = False
                        if gen != self.generation:
                            continue
                        if error:
                            self.failed[self.pending] = error
                            self.status.set(error)
                        else:
                            self.cache[self.pending] = value
                        self.paint()
                    elif event == "voice":
                        self.voice_busy = False
                        if error:
                            self.status.set("聽寫未完成　" + error)
                            continue
                        self.last_result = value
                        try:
                            inserted = native.insert(
                                value,
                                self.keyboard_target,
                                self.serial,
                                self.keys.serial,
                            )
                        except Exception:
                            inserted = False
                        self.status.set(
                            "已輸入草稿"
                            if inserted
                            else "輸入位置有變或唔支援直接輸入，譯文喺「上次聽寫」。"
                        )
            now = time.monotonic()
            if self.voice and now >= self.deadline:
                self.end_voice()
            if self.region and not self.ocr_busy and now - self.last_grab >= 0.26:
                self.ocr_busy = True
                self.last_grab = now
                if self.unprotected:
                    for win in self.unprotected:
                        native.visible(win, False)
                    native.flush_display()
                self.submit(
                    self.ocr_worker,
                    "ocr",
                    self.generation,
                    self.capture,
                    self.region,
                    self.source,
                    self.signature,
                    self.generation,
                )
            self.translate_next()
        finally:
            self.root.after(45, self.poll)

    def close(self):
        self.end_voice(True)
        self.stop()
        self.keys.close()
        self.instance.close()
        for pool in (self.ocr_worker, self.mt_worker, self.voice_worker):
            pool.shutdown(wait=False, cancel_futures=True)
        self.root.destroy()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "action", nargs="?", choices=["settings", "select", "stop"], default="settings"
    )
    parser.add_argument("--translate-stdio", action="store_true")
    args = parser.parse_args()
    if args.translate_stdio:
        if hasattr(sys.stdin, "reconfigure"):
            sys.stdin.reconfigure(encoding="utf-8")
            sys.stdout.reconfigure(encoding="utf-8")
        request = json.loads(sys.stdin.read(150000))
        value = Engine(DATA / "models").translate(
            request["text"],
            request.get("target") or preferences().get("target") or language_defaults(display_language(), language_codes(DATA / "models"))[0],
            request.get("source"),
        )
        print(json.dumps({"translation": value}, ensure_ascii=False))
        return
    import native, tkinter as tk

    native.dpi_aware()
    instance = native.SingleInstance()
    if instance.other:
        for _ in range(45):
            if native.signal(args.action):
                break
            time.sleep(0.1)
        else:
            raise RuntimeError("助手未就緒。")
        instance.close()
        return
    if args.action == "stop":
        instance.close()
        return
    root = tk.Tk()
    app = Desktop(root, instance)
    if args.action == "select":
        root.after(200, app.select)
    root.mainloop()


if __name__ == "__main__":
    main()
