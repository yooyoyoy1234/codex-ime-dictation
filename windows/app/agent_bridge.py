"""Local stdio MCP adapter and CLI for the desktop translator (Python 3.9+)."""

import argparse
import json
import os
from pathlib import Path
import platform
import subprocess
import sys

VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")
ACTIONS = {
    "select_translation_region": "select",
    "stop_screen_translation": "stop",
    "open_translation_settings": "settings",
}
NOTES = {
    "select_translation_region": "Show the desktop selector. The user drags the area to translate in place. An active region is kept.",
    "stop_screen_translation": "Stop local live OCR and remove its captions.",
    "open_translation_settings": "Open the desktop language and dictation controls.",
    "translate_text": "Translate supplied text locally. Omit target to use the saved screen language. Uses installed language models.",
}
EMPTY_SCHEMA = {"type": "object", "properties": {}, "additionalProperties": False}
TEXT_SCHEMA = {
    "type": "object",
    "properties": {
        "text": {"type": "string", "minLength": 1, "maxLength": 32000},
        "target": {
            "type": "string",
            "maxLength": 128,
            "description": "Target language code, e.g. ja",
        },
        "source": {
            "type": "string",
            "maxLength": 64,
            "description": "Optional source language code",
        },
    },
    "required": ["text"],
    "additionalProperties": False,
}


def call(name, args):
    if name not in NOTES:
        raise ValueError("Unknown tool")
    if not isinstance(args, dict):
        raise ValueError("Arguments must be an object")
    text_mode = name == "translate_text"
    allowed = {"text", "target", "source"} if text_mode else set()
    if set(args) - allowed:
        raise ValueError("Unknown arguments")
    if text_mode:
        for field, limit in (("text", 32000), ("target", 128), ("source", 64)):
            if field in args and (
                not isinstance(args[field], str)
                or not 0 < len(args[field].strip()) <= limit
            ):
                raise ValueError("Invalid " + field)
        if "text" not in args:
            raise ValueError("Missing text")
    system = platform.system()
    if system == "Darwin":
        app = Path.home() / "Applications" / "Codex Dictation Relay.app"
        exe = app / "Contents/MacOS/DictationRelay"
        if not exe.is_file():
            raise RuntimeError("Install the macOS desktop translator first.")
        cmd = (
            [str(exe), "--translate-stdio"]
            if text_mode
            else [
                "/usr/bin/open",
                "-g",
                "-a",
                str(app),
                "agent-screen-translate://" + ACTIONS[name],
            ]
        )
    elif system == "Windows":
        base = Path(os.environ["LOCALAPPDATA"]) / "Agent Screen Translate"
        exe = base / "venv" / "Scripts" / ("python.exe" if text_mode else "pythonw.exe")
        app = base / "app" / "app.py"
        if not exe.is_file() or not app.is_file():
            raise RuntimeError("Run Install.cmd from the Windows release first.")
        cmd = [str(exe), str(app), "--translate-stdio" if text_mode else ACTIONS[name]]
        if not text_mode:
            process = subprocess.Popen(
                cmd,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                creationflags=0x08000000,
            )
            try:
                if process.wait(timeout=0.45) != 0:
                    raise RuntimeError("Desktop translator could not be opened.")
            except subprocess.TimeoutExpired:
                pass
            return "Desktop action requested: " + ACTIONS[name]
    else:
        raise RuntimeError("The desktop companion supports macOS and Windows.")
    result = subprocess.run(
        cmd,
        input=json.dumps(args, ensure_ascii=False).encode("utf-8")
        if text_mode
        else b"",
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=120,
    )
    if result.returncode:
        raise RuntimeError(
            result.stderr.decode("utf-8", "replace").strip()[-900:]
            or "Desktop command failed."
        )
    return (
        json.loads(result.stdout)["translation"]
        if text_mode
        else "Desktop action requested: " + ACTIONS[name]
    )


def response(msg):
    if (
        not isinstance(msg, dict)
        or msg.get("jsonrpc") != "2.0"
        or not isinstance(msg.get("method"), str)
    ):
        return {
            "jsonrpc": "2.0",
            "id": None,
            "error": {"code": -32600, "message": "Invalid request"},
        }
    if "id" not in msg:
        return None
    key = msg["id"]
    method = msg["method"]
    data = msg.get("params", {})
    resp = {"jsonrpc": "2.0", "id": key}
    if not isinstance(data, dict):
        resp["error"] = {"code": -32602, "message": "Invalid params"}
        return resp
    if method == "initialize":
        want = data.get("protocolVersion")
        resp["result"] = {
            "protocolVersion": want if want in VERSIONS else VERSIONS[0],
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "agent-screen-translate", "version": "6.0"},
        }
    elif method == "ping":
        resp["result"] = {}
    elif method == "tools/list":
        resp["result"] = {
            "tools": [
                {
                    "name": n,
                    "description": d,
                    "inputSchema": TEXT_SCHEMA
                    if n == "translate_text"
                    else EMPTY_SCHEMA,
                }
                for n, d in NOTES.items()
            ]
        }
    elif method == "tools/call":
        try:
            resp["result"] = {
                "content": [
                    {
                        "type": "text",
                        "text": call(data.get("name"), data.get("arguments", {})),
                    }
                ]
            }
        except (
            TypeError,
            ValueError,
            OSError,
            RuntimeError,
            subprocess.TimeoutExpired,
        ) as exc:
            resp["result"] = {
                "isError": True,
                "content": [{"type": "text", "text": str(exc)}],
            }
    else:
        resp["error"] = {"code": -32601, "message": "Method not found"}
    return resp


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "action",
        nargs="?",
        choices=["mcp", "config", "select", "stop", "settings"],
        default="mcp",
    )
    cmd = parser.parse_args().action
    if cmd == "config":
        print(
            json.dumps(
                {
                    "mcpServers": {
                        "screen-translate": {
                            "command": sys.executable,
                            "args": [str(Path(__file__).resolve()), "mcp"],
                        }
                    }
                },
                indent=2,
            )
        )
        return
    if cmd != "mcp":
        print(call(next(n for n, v in ACTIONS.items() if v == cmd), {}))
        return
    for raw in sys.stdin.buffer:
        try:
            out = response(json.loads(raw))
        except (ValueError, UnicodeError):
            out = {
                "jsonrpc": "2.0",
                "id": None,
                "error": {"code": -32700, "message": "Parse error"},
            }
        if out is not None:
            print(json.dumps(out, ensure_ascii=True), flush=True)


if __name__ == "__main__":
    main()
