#!/bin/zsh
set -eu
umask 077
name=codex-dictation-shortcut
src="${0:A:h}/$name"
parent=${CODEX_IME_SKILLS_DIR:-"$HOME/.agents/skills"}
dest="$parent/$name"
mkdir -p "$parent"
lock="$parent/.install-$name.lock"
mkdir "$lock" || { print -u2 '另一個安裝程序使用緊呢個位置。'; exit 1; }
trap 'rmdir "$lock"' EXIT
if [[ -e "$dest" || -L "$dest" ]]; then
  [[ -d "$dest" && ! -L "$dest" ]] && diff -qr "$src" "$dest" >/dev/null || { print -u2 "已保留現有自訂 skill：$dest"; exit 1; }
else
  /usr/bin/ditto "$src" "$lock/$name" || { /bin/rm -rf "$lock/$name"; exit 1; }
  /bin/mv "$lock/$name" "$dest"
fi
/bin/zsh "$dest/scripts/setup.zsh" apply
print '請退出再開 Codex。喺聊天框保持速成，撳右 Option 開始講，再撳一次出原文。'
