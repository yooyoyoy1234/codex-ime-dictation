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
trap '/bin/rm -rf "$lock"' EXIT
if [[ -e "$dest" || -L "$dest" ]]; then
  [[ -d "$dest" && ! -L "$dest" && ! -L "$dest/scripts" ]] || exit 1
  if ! diff -qr "$src" "$dest" >/dev/null; then
    # Only migrate the three unmodified files shipped in the first release.
    for rel in SKILL.md scripts/keymap.js scripts/setup.zsh; do
      [[ -f "$dest/$rel" && ! -L "$dest/$rel" ]] || exit 1
    done
    (cd "$dest" && /usr/bin/shasum -a 256 -c - <<'SUMS'
96bc9e8c47e970bec6bfe98f5836ba2ad45e729cd4ff1f9f3ad7cc224b103a5b  SKILL.md
bc1d03ac994afe5fa45d8bb528a33c54ccd5a72596746386a3083feb693cae30  scripts/keymap.js
63c5d0ec9f2d3d8d60f51d7eb7e39d85d5b16e00e711feb18aeefb91a1d87f9f  scripts/setup.zsh
SUMS
    ) || { print -u2 "已保留現有自訂 skill：$dest"; exit 1; }
    /usr/bin/ditto "$dest" "$lock/new"
    /usr/bin/ditto "$src" "$lock/new"
    /usr/bin/osascript -l JavaScript - "$lock/new" "$dest" <<'JS'
ObjC.bindFunction('renamex_np', ['int', ['char *', 'char *', 'unsigned int']]);
function run(args) {
    if ($.renamex_np(args[0], args[1], 2) !== 0) throw Error('Could not update the skill.');
}
JS
  fi
else
  /usr/bin/ditto "$src" "$lock/new"
  /bin/mv "$lock/new" "$dest"
fi
/bin/zsh "$dest/scripts/setup.zsh" apply
print '請儲存工作，完全退出再開 ChatGPT 或 Codex。確認已啟用全域聽寫。點入聊天框，長按右 Option 講嘢，放手出字。'
