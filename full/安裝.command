#!/bin/zsh
set -eu
umask 077

fail() { print -u2 -r -- "$*"; exit 1; }
[[ "$(/usr/bin/uname -s)" == Darwin ]] || fail '呢個安裝包適用於 macOS。'
pkg=${0:A:h}
skill=codex-ime-dictation
src="$pkg/$skill"
skills=${CODEX_IME_SKILLS_DIR:-"$HOME/.agents/skills"}
apps=${CODEX_IME_APPS_DIR:-"$HOME/Applications"}
dest="${skills:a}/$skill"
bundle='Codex Dictation Relay.app'
app="${apps:a}/$bundle"
receipt=.codex-ime-installed.sha256
files=(SKILL.md agents/openai.yaml scripts/agent_bridge.py scripts/keymap.js scripts/setup.zsh scripts/build-relay.zsh scripts/install-voice-languages.zsh
       translator/RelayApp.swift translator/RegionOverlay.swift translator/LiveScreenTranslation.swift translator/ScreenTranslation.swift translator/SpeechRevision.swift translator/TargetLanguagePicker.swift translator/TranslationEngine.swift
       translator/CodexTranslation.swift translator/DraftDestination.swift translator/GlobalDictationCompatibility.swift
       translator/HoldSpeech.swift translator/RightHandShortcut.swift translator/ScreenReader.swift translator/WelcomeWindow.swift
       translator/VoiceMessageAudio.swift translator/MultilingualVoice.swift translator/WhatsAppVoice.swift translator/VoiceMessageDownload.swift translator/VoiceMessageArchive.swift translator/IncomingVoice.swift translator/VoiceMessageBubble.swift translator/VoiceMessageWindow.swift)
[[ -d "$src/translator/Localizations" && ! -L "$src/translator/Localizations" ]] || fail 'Missing localization resources.'
for resource in "$src"/translator/Localizations/*.strings; do
  files+=("translator/Localizations/${resource:t}")
done
typeset -A v1
v1=(SKILL.md 360b0579b97b0c705f364fbbdd2babb4d6f8c8c409cd5992e51ba7c463d4ec4b
    agents/openai.yaml b588548247a9e76d22d6822a6f45822e2c8e66ebab438db0afe577de463ab1de
    scripts/keymap.js bc1d03ac994afe5fa45d8bb528a33c54ccd5a72596746386a3083feb693cae30
    scripts/setup.zsh 63c5d0ec9f2d3d8d60f51d7eb7e39d85d5b16e00e711feb18aeefb91a1d87f9f)

digest() {
  local sum
  sum=$(/usr/bin/shasum -a 256 < "$1") || return 1
  print -r -- "${sum%% *}"
}
valid_app() {
  local folder=$1 plist="$1/Contents/Info.plist"
  [[ -d $folder && ! -L $folder && ! -L "$folder/Contents" && ! -L "$folder/Contents/MacOS" &&
     -f $plist && ! -L $plist && -f "$folder/Contents/MacOS/DictationRelay" &&
     ! -L "$folder/Contents/MacOS/DictationRelay" &&
     "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" == local.codexskills.dictationrelay &&
     "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")" == DictationRelay ]] &&
     /usr/bin/codesign --verify --strict --all-architectures "$folder"
}
# Ask only the currently installed executable to quit. Keep an open capture
# panel intact so an upgrade cannot discard an unfinished dictation or result.
quit_previous_relay() {
  /usr/bin/osascript -l JavaScript - "$1" <<'JS'
ObjC.import('AppKit');
ObjC.import('CoreGraphics');
function location(url) {
    return url.isNil() ? '' : url.URLByResolvingSymlinksInPath.standardizedURL.path.js;
}
function run(args) {
    const app = $.NSURL.fileURLWithPath(args[0]);
    const executable = location(app.URLByAppendingPathComponent('Contents/MacOS/DictationRelay'));
    const installed = location(app);
    const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier('local.codexskills.dictationrelay');
    const matches = [];
    for (let i = 0; i < apps.count; i++) {
        const item = apps.objectAtIndex(i);
        if (location(item.bundleURL) === installed && location(item.executableURL) === executable) matches.push(item);
    }
    if (matches.length === 0) return 'absent';
    if (matches.length > 1) throw Error('有多個舊版聽寫翻譯程序，請先退出再安裝。');

    const relay = matches[0];
    const windows = ObjC.castRefToObject($.CGWindowListCopyWindowInfo(1, 0));
    if (windows.isNil() || relay.isHidden) throw Error('請先喺選單列退出舊版「聽寫翻譯」，再開安裝檔。');
    for (let i = 0; i < windows.count; i++) {
        const win = windows.objectAtIndex(i);
        if (Number(win.objectForKey('kCGWindowOwnerPID').js) === relay.processIdentifier &&
            Number(win.objectForKey('kCGWindowLayer').js) === 0) {
            throw Error('舊版聽寫翻譯仲有視窗開住。請保留需要嘅文字、關閉視窗，再開安裝檔。');
        }
    }
    if (!relay.terminate) throw Error('舊版聽寫翻譯未能正常退出，請喺選單列退出。');
    const deadline = Date.now() + 6000;
    while (!relay.isTerminated && Date.now() < deadline) {
        $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(0.1));
    }
    if (!relay.isTerminated) throw Error('舊版聽寫翻譯仍然運行緊，請喺選單列退出。');
    return 'stopped';
}
JS
}
# Native atomic directory rename. Both paths for each call are on the same volume.
publish() {
  /usr/bin/osascript -l JavaScript - "$1" "$2" "$3" <<'JS'
ObjC.bindFunction('renamex_np', ['int', ['char *', 'char *', 'unsigned int']]);
function run(args) {
    if ($.renamex_np(args[0], args[1], Number(args[2])) !== 0)
        throw Error('Could not update ' + args[1]);
}
JS
}

for rel in "${files[@]}"; do
  [[ ! -L $src && ! -L "$src/${rel:h}" && -f "$src/$rel" && ! -L "$src/$rel" ]] ||
    fail "安裝包缺少有效檔案 $rel。請先解壓整個 ZIP。"
done
valid_app "$pkg/$bundle" || fail "安裝包缺少有效嘅 $bundle。請先解壓整個 ZIP。"
release=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$pkg/$bundle/Contents/Info.plist")
[[ $release == 27 ]] || fail 'Please extract the complete 6.2 Beta 13 Mac package before installing.'
/bin/mkdir -p "${dest:h}" "${app:h}"
lock="${dest:h}/.install-$skill.lock"
/bin/mkdir "$lock" 2>/dev/null || fail "安裝位置暫時未能使用。請等上一次安裝完成，再檢查 $lock。"
skill_stage=''
app_stage=''
skill_applied=0
both_committed=0
relaunch=0
skill_mode=4 # RENAME_EXCL (new item)
app_mode=4
cleanup() {
  local rollback_ok=1
  if (( skill_applied && ! both_committed )); then
    if (( skill_mode == 2 )); then
      publish "$skill_stage/new" "$dest" 2 || rollback_ok=0
    else
      publish "$dest" "$skill_stage/new" 4 || rollback_ok=0
    fi
  fi
  if (( rollback_ok )); then
    [[ -z $skill_stage ]] || /bin/rm -rf "$skill_stage"
  else
    print -u2 -r -- "還原未完成，已保留 $skill_stage"
  fi
  [[ -z $app_stage ]] || /bin/rm -rf "$app_stage"
  /bin/rmdir "$lock"
  if (( relaunch )); then /usr/bin/open "$app" || print -u2 -r -- "請喺 Finder 開啟 $app。"; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

skill_stage=$(/usr/bin/mktemp -d "${dest:h}/.$skill.XXXXXXXX")
if [[ -e $dest || -L $dest ]]; then
  [[ -d $dest && ! -L $dest ]] || fail "安裝位置已有同名檔案或連結 $dest"
  for parent in agents scripts translator translator/Localizations; do
    [[ ! -L "$dest/$parent" && ( ! -e "$dest/$parent" || -d "$dest/$parent" ) ]] ||
      fail "已保留現有檔案或連結 $dest/$parent"
  done
  if [[ -e "$dest/$receipt" || -L "$dest/$receipt" ]]; then
    [[ -f "$dest/$receipt" && ! -L "$dest/$receipt" ]] || fail "無法確認安裝記錄 $dest/$receipt"
    # Look up only our fixed paths. Never follow paths supplied by a receipt.
    for rel in "${files[@]}"; do
      expected=$(/usr/bin/awk -v name="$rel" '$2 == name {print $1}' "$dest/$receipt")
      if [[ -n $expected ]]; then
        [[ -f "$dest/$rel" && ! -L "$dest/$rel" && "$(digest "$dest/$rel")" == "$expected" ]] ||
          fail "已保留經修改嘅檔案 $dest/$rel"
      elif [[ -e "$dest/$rel" || -L "$dest/$rel" ]]; then
        [[ -f "$dest/$rel" && ! -L "$dest/$rel" ]] && /usr/bin/cmp -s "$src/$rel" "$dest/$rel" ||
          fail "已保留同名自訂檔案 $dest/$rel"
      fi
    done
  else
    # Recognize a pristine v1 installation, or a manually installed identical skill.
    for rel in "${files[@]}"; do
      if [[ -f "$dest/$rel" && ! -L "$dest/$rel" ]]; then
        /usr/bin/cmp -s "$src/$rel" "$dest/$rel" && continue
        [[ -n "${v1[$rel]-}" && "$(digest "$dest/$rel")" == "${v1[$rel]}" ]] ||
          fail "已保留同名 skill 入面嘅自訂檔案 $dest/$rel"
      elif [[ -n "${v1[$rel]-}" || -e "$dest/$rel" || -L "$dest/$rel" ]]; then
        fail "同名 skill 內容唔同，已保留 $dest"
      fi
    done
  fi
  /usr/bin/ditto "$dest" "$skill_stage/new"
  skill_mode=2 # RENAME_SWAP (retain previous directory until both commits succeed)
else
  /bin/mkdir "$skill_stage/new"
fi
/bin/mkdir -p "$skill_stage/new/agents" "$skill_stage/new/scripts" "$skill_stage/new/translator/Localizations"
# Replace only managed files in the staged copy; annotations and extra files survive an upgrade.
for rel in "${files[@]}"; do
  /bin/rm -f "$skill_stage/new/$rel"
  /bin/cp "$src/$rel" "$skill_stage/new/$rel"
  print -r -- "$(digest "$src/$rel")  $rel"
done > "$skill_stage/receipt"
/bin/mv -f "$skill_stage/receipt" "$skill_stage/new/$receipt"
/bin/chmod 700 "$skill_stage/new/scripts/setup.zsh" "$skill_stage/new/scripts/build-relay.zsh"

app_changed=1
if [[ -e $app || -L $app ]]; then
  valid_app "$app" || fail "已保留同名應用程式 $app。請先將佢移去其他位置。"
  app_mode=2
  if /usr/bin/cmp -s "$pkg/$bundle/Contents/Info.plist" "$app/Contents/Info.plist" &&
     /usr/bin/cmp -s "$pkg/$bundle/Contents/MacOS/DictationRelay" "$app/Contents/MacOS/DictationRelay" &&
     /usr/bin/cmp -s "$pkg/$bundle/Contents/_CodeSignature/CodeResources" "$app/Contents/_CodeSignature/CodeResources"; then
    app_changed=0
  fi
fi
if (( app_changed )); then
  app_stage=$(/usr/bin/mktemp -d "${app:h}/.dictation-relay.XXXXXXXX")
  /usr/bin/ditto "$pkg/$bundle" "$app_stage/new.app"
  valid_app "$app_stage/new.app" || fail '未能核對應用程式副本。'
fi

if (( app_mode == 2 && app_changed )) && [[ ${CODEX_IME_NO_LAUNCH:-0} != 1 ]]; then
  previous=$(quit_previous_relay "$app") || fail '請按上面提示完成舊版聽寫，再重新安裝。'
  [[ $previous != stopped ]] || relaunch=1
fi

if (( skill_mode == 4 )) || ! /usr/bin/cmp -s "$dest/$receipt" "$skill_stage/new/$receipt"; then
  publish "$skill_stage/new" "$dest" "$skill_mode"
  skill_applied=1
fi
if (( app_changed )); then publish "$app_stage/new.app" "$app" "$app_mode"; fi
both_committed=1

# The standalone app and MCP work without Codex. Only an existing Codex installation needs its native dictation binding.
result=""
if [[ ${1:-} != --standalone && ( -d "${CODEX_HOME:-$HOME/.codex}" || -d '/Applications/ChatGPT.app' || -d '/Applications/Codex.app' || -d "$HOME/Applications/Codex.app" ) ]]; then
  map="${CODEX_HOME:-$HOME/.codex}/keybindings.json"
  if [[ -f $map && "$(/usr/bin/osascript -l JavaScript "$dest/scripts/keymap.js" native-hold "$map")" == selected ]]; then
    print -r -- "已沿用你揀嘅右 Option 長按聽寫。"
  else
    result=$(/bin/zsh "$dest/scripts/setup.zsh" apply) ||
      fail "Skill 同聽寫翻譯 App 已安裝。右 Option 設定未完成，請按上面提示處理。"
    print -r -- "$result"
    if [[ $result == *'已加入輸入框錄音快捷鍵。'* ]]; then
      print -r -- "首次設定原文鍵後，請用 ⌘Q 退出再開 Codex。"
    fi
  fi
fi
print -r -- '第一次開助手請揀語言、按儲存，並批准輔助使用同輸入監察。重開 ChatGPT 或 Codex 後，請確認聲音設定入面嘅長按聽寫係右 Option。'
print -r -- "右 Control＋右 Option 圈選或停止畫面翻譯。"
print -r -- "右 ⌥ 輸入原文；按住右 ⌘＋右 ⌥ 講嘢，放手就會輸入譯文。"
print -r -- "Choose your reading and reply languages in the menu bar. App: $app"
if [[ ${CODEX_IME_NO_LAUNCH:-0} != 1 ]]; then
  relaunch=0
  /usr/bin/open "$app" || print -u2 -r -- "請喺 Finder 開啟 $app。"
fi
