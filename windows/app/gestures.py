"""A shortcut becomes a screen toggle only after a bare, physical right-side chord."""

RALT, RCTRL, RWIN = 0xA5, 0xA3, 0x5C
LCTRL, LALT, LWIN, LSHIFT, RSHIFT = 0xA2, 0xA4, 0x5B, 0xA0, 0xA1
MODS = {RALT, RCTRL, RWIN, LCTRL, LALT, LWIN, LSHIFT, RSHIFT}


class Gestures:
    def __init__(self):
        self.down = set()
        self.mode = None
        self.blocked = False
        self.armed_at = 0
        self.fake_ctrl = False
        self.ctrl_time = None
        self.raw_disabled = False

    def tick(self, now):
        if (
            self.mode == "pending"
            and now - self.armed_at >= 0.32
            and not self.raw_disabled
        ):
            self.mode = "original"
            return ["original-start"]
        return []

    def key(self, key, pressed, now, stamp):
        actions = []
        if key == LCTRL and pressed:
            if LCTRL not in self.down:
                self.down.add(LCTRL)
                self.ctrl_time = stamp
            return actions
        if self.ctrl_time is not None:
            if pressed and key == RALT and self.ctrl_time == stamp:
                self.fake_ctrl = True
            elif self.down.intersection({RALT, RCTRL, RWIN}):
                if self.mode in ("original", "translated"):
                    actions.append("cancel")
                self.mode = None
                self.blocked = True
            self.ctrl_time = None
        if key not in MODS:
            if pressed and self.down.intersection({RALT, RCTRL, RWIN}):
                if self.mode in ("original", "translated"):
                    actions.append("cancel")
                self.mode = None
                self.blocked = True
            return actions
        if pressed and key in self.down:
            return actions
        if pressed:
            # Windows puts a synthetic left Ctrl down immediately before AltGr at the same timestamp.
            self.down.add(key)
        else:
            self.down.discard(key)
            if key == LCTRL:
                self.fake_ctrl = False
                self.ctrl_time = None
        active = self.down - {LCTRL} if self.fake_ctrl else self.down
        if not pressed:
            if self.mode == "screen" and key in (RALT, RCTRL):
                actions.append("screen")
                self.blocked = True
                self.mode = None
            if self.mode in ("original", "translated") and (
                key == RALT or key == RWIN and self.mode == "translated"
            ):
                actions.append("voice-end")
                self.blocked = True
                self.mode = None
            if self.mode == "pending" and key == RALT:
                self.mode = None
            if not self.down.intersection({RALT, RCTRL, RWIN}):
                self.blocked = False
                self.mode = None
            return actions
        if self.blocked:
            return actions
        if active == {RCTRL, RALT} or active == {RWIN, RALT}:
            if self.mode == "original":
                actions.append("cancel")
            self.mode = "screen" if RCTRL in active else "translated"
            if self.mode == "translated":
                actions.append("translated-start")
        elif active == {RALT}:
            self.mode = "pending"
            self.armed_at = now
            # Reserve AltGr by itself for international keyboard layouts.
            self.raw_disabled = self.fake_ctrl
        elif active not in ({RCTRL}, {RWIN}, {LCTRL}):
            if self.mode in ("original", "translated"):
                actions.append("cancel")
            self.mode = None
            if active.intersection({RALT, RCTRL, RWIN}):
                self.blocked = True
        return actions
