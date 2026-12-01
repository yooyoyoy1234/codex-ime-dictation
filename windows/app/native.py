"""Windows desktop integration. The keyboard listener dispatches gestures without recording characters."""

import ctypes as c
from ctypes import wintypes as w
import threading
import time
from gestures import Gestures, MODS

u = c.WinDLL("user32", use_last_error=True)
k = c.WinDLL("kernel32", use_last_error=True)
LRESULT = c.c_ssize_t
ULONG_PTR = c.c_size_t


def api(dll, name, args, result):
    fn = getattr(dll, name)
    fn.argtypes = args
    fn.restype = result
    return fn


foreground = api(u, "GetForegroundWindow", [], w.HWND)
root_window = api(u, "GetAncestor", [w.HWND, w.UINT], w.HWND)
set_affinity = api(u, "SetWindowDisplayAffinity", [w.HWND, w.DWORD], w.BOOL)
get_style = api(u, "GetWindowLongPtrW", [w.HWND, c.c_int], LRESULT)
set_style = api(u, "SetWindowLongPtrW", [w.HWND, c.c_int, LRESULT], LRESULT)
position = api(
    u,
    "SetWindowPos",
    [w.HWND, w.HWND, c.c_int, c.c_int, c.c_int, c.c_int, w.UINT],
    w.BOOL,
)
create_event = api(k, "CreateEventW", [c.c_void_p, w.BOOL, w.BOOL, w.LPCWSTR], w.HANDLE)
open_event = api(k, "OpenEventW", [w.DWORD, w.BOOL, w.LPCWSTR], w.HANDLE)
set_event = api(k, "SetEvent", [w.HANDLE], w.BOOL)
wait_object = api(k, "WaitForSingleObject", [w.HANDLE, w.DWORD], w.DWORD)
close_handle = api(k, "CloseHandle", [w.HANDLE], w.BOOL)
create_mutex = api(k, "CreateMutexW", [c.c_void_p, w.BOOL, w.LPCWSTR], w.HANDLE)
EVENT_BASE = "Local\\AgentScreenTranslate.6."
ACTIONS = ("select", "stop", "settings")


def signal(action):
    if action not in ACTIONS:
        raise ValueError(action)
    h = open_event(2, False, EVENT_BASE + action)
    if not h:
        return False
    try:
        return bool(set_event(h))
    finally:
        close_handle(h)


class SingleInstance:
    def __init__(self):
        self.mutex = create_mutex(None, False, EVENT_BASE + "instance")
        if not self.mutex:
            raise c.WinError(c.get_last_error())
        self.other = c.get_last_error() == 183
        self.events = (
            {}
            if self.other
            else {a: create_event(None, False, False, EVENT_BASE + a) for a in ACTIONS}
        )
        if not all(self.events.values()):
            raise c.WinError(c.get_last_error())

    def pending(self):
        return [a for a, h in self.events.items() if wait_object(h, 0) == 0]

    def close(self):
        for h in self.events.values():
            close_handle(h)
        close_handle(self.mutex)


def dpi_aware():
    u.SetProcessDpiAwarenessContext(c.c_void_p(-4))


def virtual_area():
    return tuple(u.GetSystemMetrics(i) for i in (76, 77, 78, 79))


def place(window, x, y, width, height, caption=False):
    window.update_idletasks()
    hwnd = root_window(window.winfo_id(), 2)
    if caption:
        set_style(
            hwnd, -20, get_style(hwnd, -20) | 0x08000000 | 0x20 | 0x80 | 0x00080000
        )
        u.SetLayeredWindowAttributes(w.HWND(hwnd), 0, 255, 2)
    if not position(hwnd, w.HWND(-1), x, y, width, height, 0x0010 | 0x0040):
        raise c.WinError(c.get_last_error())
    return not caption or bool(set_affinity(hwnd, 0x11))


def visible(window, show):
    hwnd = root_window(window.winfo_id(), 2)
    u.ShowWindow(w.HWND(hwnd), 8 if show else 0)


def flush_display():
    c.windll.dwmapi.DwmFlush()


class KeyData(c.Structure):
    _fields_ = [
        ("vk", w.DWORD),
        ("scan", w.DWORD),
        ("flags", w.DWORD),
        ("time", w.DWORD),
        ("extra", ULONG_PTR),
    ]


HOOK = c.WINFUNCTYPE(LRESULT, c.c_int, w.WPARAM, w.LPARAM)
install_hook = api(
    u, "SetWindowsHookExW", [c.c_int, HOOK, w.HINSTANCE, w.DWORD], w.HANDLE
)
next_hook = api(u, "CallNextHookEx", [w.HANDLE, c.c_int, w.WPARAM, w.LPARAM], LRESULT)
remove_hook = api(u, "UnhookWindowsHookEx", [w.HANDLE], w.BOOL)
get_module = api(k, "GetModuleHandleW", [w.LPCWSTR], w.HMODULE)
post = api(u, "PostThreadMessageW", [w.DWORD, w.UINT, w.WPARAM, w.LPARAM], w.BOOL)


class Keyboard(threading.Thread):
    def __init__(self, queue):
        super().__init__(daemon=True)
        self.queue = queue
        self.serial = 0
        self.thread_id = None
        self.stop_event = threading.Event()
        self.function_keys = False

    def run(self):
        state = Gestures()
        held_function = set()
        self.thread_id = k.GetCurrentThreadId()

        @HOOK
        def callback(n, msg, ptr):
            if n >= 0:
                event = c.cast(ptr, c.POINTER(KeyData)).contents
                if not event.flags & 0x10:
                    pressed = msg in (0x100, 0x104)
                    if event.vk in (0x77, 0x78) and (
                        event.vk in held_function
                        or self.function_keys
                        and not state.down
                    ):
                        if pressed and event.vk not in held_function:
                            if held_function:
                                return 1
                            held_function.add(event.vk)
                            self.queue.put(
                                (
                                    "original-start"
                                    if event.vk == 0x77
                                    else "translated-start",
                                    None,
                                )
                            )
                        elif not pressed and event.vk in held_function:
                            held_function.discard(event.vk)
                            self.queue.put(("voice-end", None))
                        return 1
                    if pressed and event.vk not in MODS:
                        self.serial += 1
                    for action in state.key(
                        event.vk, pressed, time.monotonic(), event.time
                    ):
                        self.queue.put((action, None))
            return next_hook(None, n, msg, ptr)

        handle = install_hook(13, callback, get_module(None), 0)
        if not handle:
            self.queue.put(("error", "快捷鍵未能啟用。"))
            return
        timer = u.SetTimer(None, 0, 35, None)
        msg = w.MSG()
        try:
            while (
                not self.stop_event.is_set()
                and u.GetMessageW(c.byref(msg), None, 0, 0) > 0
            ):
                if msg.message == 0x113:
                    for action in state.tick(time.monotonic()):
                        self.queue.put((action, None))
                u.TranslateMessage(c.byref(msg))
                u.DispatchMessageW(c.byref(msg))
        finally:
            u.KillTimer(None, timer)
            remove_hook(handle)

    def close(self):
        self.stop_event.set()
        if self.thread_id:
            post(self.thread_id, 0x12, 0, 0)


class MOUSEINPUT(c.Structure):
    _fields_ = [
        ("dx", w.LONG),
        ("dy", w.LONG),
        ("data", w.DWORD),
        ("flags", w.DWORD),
        ("time", w.DWORD),
        ("extra", ULONG_PTR),
    ]


class KEYINPUT(c.Structure):
    _fields_ = [
        ("vk", w.WORD),
        ("scan", w.WORD),
        ("flags", w.DWORD),
        ("time", w.DWORD),
        ("extra", ULONG_PTR),
    ]


class UNION(c.Union):
    _fields_ = [("mouse", MOUSEINPUT), ("key", KEYINPUT)]


class INPUT(c.Structure):
    _fields_ = [("kind", w.DWORD), ("data", UNION)]


send = api(u, "SendInput", [w.UINT, c.POINTER(INPUT), c.c_int], w.UINT)


def focus():
    from pywinauto.uia_defines import IUIA

    automation = IUIA().iuia
    hwnd = foreground()
    el = automation.GetFocusedElement()
    if not hwnd or not el or not el.CurrentIsEnabled or not el.CurrentHasKeyboardFocus:
        return None
    if el.CurrentControlType not in (50003, 50004, 50025, 50030, 50033):
        return None
    current = el
    for _ in range(6):
        if not current:
            break
        if current.CurrentIsPassword:
            return None
        current = automation.ControlViewWalker.GetParentElement(current)
    identity = tuple(el.GetRuntimeId())
    if not identity:
        return None
    return (hwnd, el.CurrentProcessId, identity)


def insert(text, destination, serial, current_serial):
    if not destination or current_serial != serial or focus() != destination:
        return False
    # Text packets never press the hardware Enter key. Line breaks become spaces in a chat draft.
    encoded = " ".join(text.splitlines()).replace("\t", " ").encode("utf-16-le")
    units = [
        int.from_bytes(encoded[i : i + 2], "little") for i in range(0, len(encoded), 2)
    ]
    if not units or len(units) > 32000:
        return False
    batch = (INPUT * (2 * len(units)))()
    for i, unit in enumerate(units):
        for up in (0, 1):
            item = batch[2 * i + up]
            item.kind = 1
            item.data.key = KEYINPUT(0, unit, 4 | 2 * up, 0, 0)
    return send(len(batch), batch, c.sizeof(INPUT)) == len(batch)
