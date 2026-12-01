"""Download public model files, verify them and publish each completed file atomically."""

import hashlib
import json
import os
from pathlib import Path
import tempfile
import time
from urllib.request import Request, urlopen

HERE = Path(__file__).resolve().parent
DATA = Path(os.environ.get("LOCALAPPDATA", str(Path.home()))) / "Agent Screen Translate"


def prepare(root, progress=print):
    entries = json.loads((HERE / "models.json").read_text("utf-8"))
    total = sum(e["bytes"] for e in entries)
    done = 0
    for item in entries:
        path = root / item["file"]
        path.parent.mkdir(parents=True, exist_ok=True)
        if path.is_file() and path.stat().st_size == item["bytes"]:
            with path.open("rb") as f:
                if hashlib.file_digest(f, "sha256").hexdigest() == item["sha256"]:
                    done += item["bytes"]
                    continue
        for attempt in range(3):
            temp = None
            try:
                with tempfile.NamedTemporaryFile(
                    dir=path.parent, delete=False
                ) as output:
                    temp = Path(output.name)
                    digest = hashlib.sha256()
                    count = 0
                    request = Request(
                        item["url"], headers={"User-Agent": "Agent-Screen-Translate/6"}
                    )
                    with urlopen(request, timeout=60) as response:
                        while chunk := response.read(1024 * 1024):
                            output.write(chunk)
                            digest.update(chunk)
                            count += len(chunk)
                            if count > item["bytes"]:
                                raise ValueError("Unexpected file size")
                            if count % (16 * 1024 * 1024) == 0:
                                progress(
                                    f"{item['file']}  {(done + count) / total:.0%}"
                                )
                if count != item["bytes"] or digest.hexdigest() != item["sha256"]:
                    raise ValueError("Model verification failed: " + item["file"])
                os.replace(temp, path)
                done += count
                progress(f"{item['file']}  {done / total:.0%}")
                break
            except (OSError, ValueError) as error:
                if attempt == 2:
                    raise RuntimeError(
                        "未能下載 " + item["file"] + "，可重新執行安裝繼續。"
                    ) from error
                time.sleep(1 + attempt)
            finally:
                if temp:
                    temp.unlink(missing_ok=True)
    return root


if __name__ == "__main__":
    import argparse

    parser = argparse.ArgumentParser()
    parser.add_argument("--directory", type=Path, default=DATA / "models")
    prepare(parser.parse_args().directory)
