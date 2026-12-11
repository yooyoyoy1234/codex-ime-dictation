#!/bin/zsh
# Usage: zsh tests/NoInputSwitch.zsh /path/to/extracted-package [old-extracted-package]
# Runs only against temporary destinations, without launching an application.
set -eu
pkg=${1:A}
old=${2:-}
[[ -n $pkg && -f "$pkg/Install.command" && -x "$pkg/安裝.command" ]]
bin="$pkg/Codex Dictation Relay.app/Contents/MacOS/DictationRelay"
reject() { print -u2 -- "$*"; exit 1; }
d=$(mktemp -d)
trap '/bin/rm -rf "$d"' EXIT
export CODEX_IME_NO_LAUNCH=1 CODEX_IME_SKILLS_DIR="$d/skills" CODEX_IME_APPS_DIR="$d/apps" CODEX_HOME="$d/codex"
mkdir -p "$CODEX_HOME"
skill="$CODEX_IME_SKILLS_DIR/codex-ime-dictation"
retired=(translator/GlobalDictationCompatibility.swift scripts/setup.zsh scripts/keymap.js)
for rel in "${retired[@]}"; do [[ ! -e "$pkg/codex-ime-dictation/$rel" ]] || reject "retired source $rel"; done
for arch in arm64 x86_64; do
  nm -arch "$arch" -u "$bin" >"$d/undefined-$arch"
  if grep -Eq 'TIS(Select|Deselect|Enable|Disable)InputSource|TISCopyCurrentKeyboardInputSource' "$d/undefined-$arch"; then
    reject "unexpected input source dependency in $arch"
  fi
done
if grep -qE 'keybindings\.json|setup\.zsh" (apply|check|undo)|\.codex/' "$pkg/安裝.command"; then
  reject "installer still configures the host"
fi
install_beta() {
  "$pkg/Install.command" > "$d/install.log"
  codesign --verify --strict --all-architectures "$CODEX_IME_APPS_DIR/Codex Dictation Relay.app"
  cmp "$bin" "$CODEX_IME_APPS_DIR/Codex Dictation Relay.app/Contents/MacOS/DictationRelay"
  test -f "$skill/translator/SystemHotKeys.swift"
}
install_beta
[[ -z "$(ls -A "$CODEX_HOME")" ]] || reject "fresh install created a host setting"
print -r -- '[{"command":"globalDictationHold","key":"LeftCommand"},{"command":"custom","key":"RightOption"}]' > "$d/keys"
cp "$d/keys" "$CODEX_HOME/keybindings.json"
install_beta
cmp "$d/keys" "$CODEX_HOME/keybindings.json"
print 'PASS both architectures, fresh install and reinstall with custom native bindings'
if [[ -n "$old" ]]; then
  for mode in pristine edited; do
    export CODEX_IME_SKILLS_DIR="$d/$mode/skills" CODEX_IME_APPS_DIR="$d/$mode/apps"
    skill="$CODEX_IME_SKILLS_DIR/codex-ime-dictation"
    "$old/Install.command" --standalone > "$d/old.log"
    for rel in "${retired[@]}"; do [[ -f "$skill/$rel" ]] || reject "bad fixture $rel"; done
    if [[ $mode == edited ]]; then print '# custom note' >> "$skill/scripts/setup.zsh"; cp "$skill/scripts/setup.zsh" "$d/preserved"; fi
    print 'user file' > "$skill/notes.txt"
    install_beta
    cmp "$d/keys" "$CODEX_HOME/keybindings.json"
    [[ $(cat "$skill/notes.txt") == 'user file' ]]
    for rel in "${retired[@]}"; do
      if [[ $mode == edited && $rel == scripts/setup.zsh ]]; then
        cmp "$d/preserved" "$skill/$rel"
      else
        [[ ! -e "$skill/$rel" ]] || reject "stale helper $rel"
      fi
    done
    print "PASS $mode upgrade, user files and native bindings preserved"
  done
fi
