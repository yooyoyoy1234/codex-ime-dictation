"""Per-user offline installer. The runtime, wheels and pinned models come from the release ZIP."""

import ctypes
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
BASE = Path(os.environ.get("LOCALAPPDATA", "")) / "Agent Screen Translate"


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def atomic(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as stream:
        stream.write(data)
        tmp = Path(stream.name)
    try:
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


def main():
    if sys.platform != "win32" or sys.maxsize <= 2**32:
        raise RuntimeError("Requires 64-bit Windows.")
    if sys.getwindowsversion().build < 19041:
        raise RuntimeError("需要 Windows 10 2004 或更新版本。")
    if not os.environ.get("LOCALAPPDATA"):
        raise RuntimeError("LocalAppData missing.")
    BASE.mkdir(parents=True, exist_ok=True)
    import msvcrt

    lock = (BASE / "install.lock").open("a+b")
    lock.seek(0)
    if lock.read(1) == b"":
        lock.write(b".")
        lock.flush()
    lock.seek(0)
    msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
    kern = ctypes.windll.kernel32
    kern.OpenMutexW.restype = ctypes.c_void_p
    handle = kern.OpenMutexW(
        0x00100000, False, "Local\\AgentScreenTranslate.6.instance"
    )
    if handle:
        kern.CloseHandle(ctypes.c_void_p(handle))
        raise RuntimeError("請先關閉聽寫翻譯視窗，再重新執行 Install.cmd。")
    release = HERE / "app"
    runtime = BASE / "runtime-3.12.16"
    if not runtime.exists():
        with tempfile.TemporaryDirectory(dir=BASE) as tmp:
            copy = Path(tmp) / "runtime"
            shutil.copytree(HERE / "runtime", copy)
            os.replace(copy, runtime)
    venv = BASE / "venv"
    py = venv / "Scripts/python.exe"
    if not py.is_file():
        subprocess.run(
            [str(runtime / "python.exe"), "-m", "venv", str(venv)], check=True
        )
    print("Installing local speech, OCR and translation components…", flush=True)
    subprocess.run(
        [
            str(py),
            "-m",
            "pip",
            "--disable-pip-version-check",
            "install",
            "--no-index",
            "--only-binary=:all:",
            "--find-links",
            str(HERE / "wheels"),
            "-r",
            str(release / "windows-lock.txt"),
        ],
        check=True,
    )
    entries = json.loads((release / "models.json").read_text(encoding="utf-8"))
    for item in entries:
        src = HERE / "models" / item["file"]
        dst = BASE / "models" / item["file"]
        dst.parent.mkdir(parents=True, exist_ok=True)
        if (
            dst.is_file()
            and dst.stat().st_size == item["bytes"]
            and digest(dst) == item["sha256"]
        ):
            continue
        print("Checking " + item["file"], flush=True)
        with tempfile.NamedTemporaryFile(dir=dst.parent, delete=False) as out:
            tmp = Path(out.name)
            try:
                with src.open("rb") as inp:
                    shutil.copyfileobj(inp, out, 1024 * 1024)
            except BaseException:
                out.close()
                tmp.unlink(missing_ok=True)
                raise
        try:
            if tmp.stat().st_size != item["bytes"] or digest(tmp) != item["sha256"]:
                raise RuntimeError("Damaged model: " + item["file"])
            os.replace(tmp, dst)
        finally:
            tmp.unlink(missing_ok=True)
    # Commit a complete release in one directory rename, then switch the tiny stable entrypoint.
    version = hashlib.sha256()
    for path in sorted(release.iterdir()):
        if path.is_file():
            version.update(path.name.encode())
            version.update(path.read_bytes())
    relative = Path("releases") / version.hexdigest()[:16]
    candidate = BASE / relative
    candidate.parent.mkdir(exist_ok=True)
    if not candidate.exists():
        with tempfile.TemporaryDirectory(dir=candidate.parent) as tmp:
            stage = Path(tmp) / "app"
            shutil.copytree(release, stage)
            os.replace(stage, candidate)
    subprocess.run(
        [
            str(py),
            "-c",
            "import tkinter, mss, tesserocr, sounddevice, ctranslate2; from pywinauto.uia_defines import IUIA; IUIA()",
        ],
        check=True,
    )
    stable = BASE / "app"
    stable.mkdir(exist_ok=True)
    for script in ("app.py", "agent_bridge.py"):
        wrapper = (
            "import runpy,sys\nfrom pathlib import Path\n"
            "base=Path(__file__).resolve().parent.parent\n"
            'path=base/(base/"active.txt").read_text("ascii")\n'
            "sys.path.insert(0,str(path))\n"
            "runpy.run_path(str(path/" + repr(script) + '),run_name="__main__")\n'
        )
        atomic(stable / script, wrapper.encode("utf-8"))
    atomic(BASE / "active.txt", str(relative).encode("ascii"))
    config = {
        "mcpServers": {
            "screen-translate": {
                "command": str(py),
                "args": [str(stable / "agent_bridge.py"), "mcp"],
            }
        }
    }
    atomic(BASE / "mcp.json", (json.dumps(config, indent=2) + "\n").encode("utf-8"))
    # Paths are environment data, not interpolated PowerShell.
    env = dict(os.environ, SCREEN_TRANS_BASE=str(BASE))
    shortcuts = """$d=$env:SCREEN_TRANS_BASE
$p=[Environment]::GetFolderPath('Programs')
$s=New-Object -ComObject WScript.Shell
$a=$s.CreateShortcut((Join-Path $p 'Screen Translate.lnk'))
$a.TargetPath=Join-Path $d 'venv/Scripts/pythonw.exe'
$a.Arguments='"'+(Join-Path $d 'app/app.py')+'" settings'
$a.WorkingDirectory=$d
$a.Save()
$b=$s.CreateShortcut((Join-Path $p 'Screen Translate MCP.lnk'))
$b.TargetPath=Join-Path $env:SystemRoot 'System32/notepad.exe'
$b.Arguments='"'+(Join-Path $d 'mcp.json')+'"'
$b.Save()"""
    subprocess.run(
        ["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", shortcuts],
        env=env,
        check=True,
    )
    subprocess.Popen(
        [str(py.with_name("pythonw.exe")), str(stable / "app.py"), "settings"],
        cwd=BASE,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    lock.close()
    print("Screen Translate installed.", flush=True)


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(str(exc), file=sys.stderr)
        sys.exit(1)
