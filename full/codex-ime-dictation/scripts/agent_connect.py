"""Optional Mac client setup for the installed desktop MCP server. Python 3.9+."""
import argparse
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile

try:
    import tomllib
except ImportError:
    tomllib = None

NAME = "screen-translate"
BRIDGE = ".agents/skills/codex-ime-dictation/scripts/agent_bridge.py"
BINARY = "Applications/Codex Dictation Relay.app/Contents/MacOS/DictationRelay"
PROFILES = {
    "grok": ("Grok CLI", ".grok/config.toml", "mcp_servers"),
    "gemini": ("Gemini CLI", ".gemini/settings.json", "mcpServers"),
    "cursor": ("Cursor", ".cursor/mcp.json", "mcpServers"),
    "claude": ("Claude Desktop", "Library/Application Support/Claude/claude_desktop_config.json", "mcpServers"),
    "vscode": ("VS Code", "Library/Application Support/Code/User/mcp.json", "servers"),
    "codex": ("Codex CLI", ".codex/config.toml", "mcp_servers"),
}
TOOLS = {"translate_text", "select_translation_region", "stop_screen_translation",
         "open_translation_settings"}
START = "\n# Agent Connect - screen-translate\n"
END = "# End Agent Connect - screen-translate\n"


class SetupError(Exception):
    pass


def interpreter():
    # Keep Homebrew's stable symlink across Python updates when possible.
    for path in ("/opt/homebrew/bin/python3", "/usr/local/bin/python3"):
        if os.path.isfile(path) and os.path.samefile(path, sys.executable):
            return path
    return sys.executable


def entry(home, client):
    value = {"command": interpreter(), "args": [str(home / BRIDGE), "mcp"]}
    if client == "vscode":
        value["type"] = "stdio"
    return value


def snippet(home, client):
    value = entry(home, client)
    group = PROFILES[client][2]
    if group == "mcp_servers":
        lines = [f"[{group}.{NAME}]"]
        for key, item in value.items():
            lines.append(f"{key} = {json.dumps(item, ensure_ascii=False)}")
        return "\n".join(lines) + "\n"
    return json.dumps({group: {NAME: value}}, ensure_ascii=False, indent=2) + "\n"


def unique(pairs):
    obj = dict(pairs)
    if len(pairs) != len(obj):
        raise ValueError("duplicate key")
    return obj


def parse(raw, group):
    try:
        if group == "mcp_servers":
            if not tomllib:
                raise SetupError("修改 TOML 需要 Python 3.11 或以上。可以改用複製設定。")
            doc = tomllib.loads(raw)
        else:
            doc = json.loads(raw, object_pairs_hook=unique)
        if not isinstance(doc, dict) or not isinstance(doc.get(group, {}), dict):
            raise ValueError("unexpected format")
        return doc
    except (ValueError, RecursionError):
        raise SetupError("設定格式不支援或有重複項目。保留原檔，請用複製設定。") from None


def plan(home, client, raw, action):
    """Return a new document only on a real change. Never replace a foreign entry."""
    group = PROFILES[client][2]
    toml = group == "mcp_servers"
    original = "" if toml else "{}"
    text = original if raw is None else raw.decode("utf-8")
    doc = parse(text, group)
    servers = doc.setdefault(group, {})
    value = entry(home, client)
    exists = NAME in servers
    if exists and servers[NAME] != value:
        raise SetupError("已有同名但內容不同嘅設定，已保留原檔。")
    if action == "status" or (action == "connect") == exists:
        return ("已有設定" if exists else "未設定"), None

    if action == "connect":
        servers[NAME] = value
        status = "已加入設定"
    elif action == "remove":
        del servers[NAME]
        status = "已移除設定"
    else:
        raise ValueError("unknown action")
    if toml:
        block = START + snippet(home, client) + END
        if exists:
            if text.count(block) != 1:
                raise SetupError("搵唔到完整嘅原有設定段落，請手動移除。")
            updated = text.replace(block, "", 1)
        else:
            updated = text + block
        # Dotted keys, inline tables or later edits can make an append unsafe.
        check = parse(updated, group)
        check.setdefault(group, {})
        if check != doc:
            raise SetupError("無法保留其他設定，已停止。")
    else:
        updated = json.dumps(doc, ensure_ascii=False, indent=2, allow_nan=False) + "\n"
    return status, updated.encode("utf-8")


def read_file(path):
    if path.is_symlink() or (path.exists() and not path.is_file()):
        raise SetupError("設定路徑唔係普通檔案，已停止。")
    if not path.exists():
        return None
    info = path.stat()
    if info.st_uid != os.getuid() or info.st_nlink != 1 or info.st_size > 8_000_000:
        raise SetupError("設定檔擁有者、連結或大小不適合自動修改。")
    return path.read_bytes()


def publish(path, before, after):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".agent-connect-", delete=False) as tmp:
        stage = Path(tmp.name)
    try:
        stage.write_bytes(after)
        if before is not None:
            if not path.stat().st_mode & stat.S_IWUSR:
                raise SetupError("設定檔唯讀，已保留原檔。")
            # Keep backups local to the private client directory, mode 0600.
            with tempfile.NamedTemporaryFile(dir=path.parent, prefix="." + path.name + ".",
                                             suffix=".agent-connect.bak", delete=False) as bak:
                bak.write(before)
        if read_file(path) != before:
            raise SetupError("另一個程式啱啱修改過設定，請重試。")
        if before is None:
            os.link(stage, path)  # Exclusive create, even if another writer raced us.
        else:
            os.replace(stage, path)
    finally:
        stage.unlink(missing_ok=True)


def setup(home, client, action):
    path = home / PROFILES[client][1]
    # A client started with a private profile may not read the default file.
    overrides = {"codex": ("CODEX_HOME", home / ".codex"),
                 "grok": ("GROK_HOME", home / ".grok"),
                 "gemini": ("GEMINI_CLI_HOME", home)}
    if client in overrides:
        env, default = overrides[client]
        if os.environ.get(env) and Path(os.environ[env]).resolve() != default.resolve():
            raise SetupError("偵測到自訂設定位置，請用複製設定。")
    if path.parent.resolve() != home.resolve() / Path(PROFILES[client][1]).parent:
        raise SetupError("設定資料夾使用連結，請用複製設定。")
    before = read_file(path)
    status, after = plan(home, client, before, action)
    if after is not None:
        publish(path, before, after)
    return status


def run_bridge(home, arguments=None):
    """Exercise the installed stdio transport, not just its Python functions."""
    if not (home / BRIDGE).is_file() or not os.access(home / BINARY, os.X_OK):
        raise SetupError("請先安裝 Mac 完整版 Beta 15 或以上，再試一次。")
    init = {"protocolVersion": "2025-06-18", "capabilities": {},
            "clientInfo": {"name": "agent-connect", "version": "1"}}
    messages = [
        {"id": 1, "method": "initialize", "params": init},
        {"method": "notifications/initialized"},
        {"id": 2, "method": "tools/list"},
    ]
    if arguments is not None:
        messages.append({"id": 3, "method": "tools/call",
                         "params": {"name": "translate_text", "arguments": arguments}})
    request = "".join(json.dumps(dict(jsonrpc="2.0", **m)) + "\n" for m in messages)
    result = subprocess.run([interpreter(), str(home / BRIDGE), "mcp"], input=request,
                            capture_output=True, encoding="utf-8", timeout=130 if arguments else 10)
    try:
        replies = {r["id"]: r["result"] for r in map(json.loads, result.stdout.splitlines())}
        if result.returncode or "tools" not in replies[1]["capabilities"] or not TOOLS.issubset(
                t["name"] for t in replies[2]["tools"]):
            raise ValueError
        if arguments is None:
            return "本機四個工具已就緒"
        if replies[3].get("isError"):
            raise SetupError("工具已連通，但本機未能翻譯。請檢查工具權限、文字長度同已下載嘅語言組合。")
        output = replies[3]["content"][0]["text"]
        if not isinstance(output, str) or not output.strip():
            raise ValueError
        return output
    except (IndexError, KeyError, TypeError, ValueError):
        raise SetupError("本機翻譯工具未能正常回應，請檢查完整版安裝。") from None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    for action in ("status", "connect", "remove", "config"):
        commands.add_parser(action).add_argument("client", choices=PROFILES)
    commands.add_parser("check")
    commands.add_parser("test")
    cmd = commands.add_parser("translate", help="Read text from stdin and print only its local translation.")
    cmd.add_argument("--target")
    cmd.add_argument("--source")
    args = parser.parse_args()
    home = Path.home()
    if args.action == "translate":
        text = sys.stdin.read(32001)
        if not text.strip() or len(text) > 32000:
            raise SetupError("請提供 1 至 32000 字。")
        payload = {"text": text}
        for key in ("target", "source"):
            if getattr(args, key):
                payload[key] = getattr(args, key)
        print(run_bridge(home, payload))
    elif args.action == "test":
        print(run_bridge(home, {"text": "Where is the station?", "source": "en", "target": "ja"}))
    elif args.action == "check":
        print(run_bridge(home))
    else:
        if args.action in {"connect", "config"}:
            run_bridge(home)
        if args.action == "config":
            print(snippet(home, args.client), end="")
        else:
            print(setup(home, args.client, args.action))


if __name__ == "__main__":
    os.umask(0o077)
    try:
        main()
    except SetupError as error:
        sys.exit(str(error))
    except subprocess.TimeoutExpired:
        sys.exit("本機工具未有回應，請稍後重試。")
    except (OSError, UnicodeError, ValueError):
        sys.exit("無法安全讀寫設定或啟動翻譯工具。請檢查檔案及權限。")
