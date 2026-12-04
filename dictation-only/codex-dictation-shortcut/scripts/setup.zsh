#!/bin/zsh
set -eu
umask 077

command_name=${1:-apply}
if (( $# > 1 )); then
  print -u2 '用法：setup.zsh [apply|check|undo]'
  exit 2
fi
case "$command_name" in
  apply|check|undo) ;;
  *) print -u2 '用法：setup.zsh [apply|check|undo]'; exit 2 ;;
esac

codex_dir=${CODEX_HOME:-"$HOME/.codex"}
codex_dir=${codex_dir:a}
keymap="$codex_dir/keybindings.json"
backup="$codex_dir/codex-ime-dictation-backup"
lock_dir="$codex_dir/.codex-ime-dictation-lock"
parser="${0:A:h}/keymap.js"
scratch=''
locked=0

fail() { print -u2 -r -- "$1"; exit 2; }
regular_keymap() {
  [[ ! -L "$keymap" && ( ! -e "$keymap" || -f "$keymap" ) ]] ||
    fail "快捷鍵路徑並非普通檔案，請先檢查 $keymap"
}
parse_map() { /usr/bin/osascript -l JavaScript "$parser" "$@"; }
legacy_hints() {
  local json_file="$codex_dir/.codex-global-state.json" db="$codex_dir/.codex-global-state.sqlite"
  local file_hints='{}' db_hints='{}' has_table uri
  if [[ -e "$json_file" ]]; then file_hints=$(parse_map legacy "$json_file") || return 2; fi
  if [[ -e "$db" ]]; then
    [[ -r "$db" ]] || { print -u2 "讀唔到舊快捷鍵設定 $db"; return 2; }
    # A closed WAL database can be inspected without creating shared-memory sidecars.
    uri='file:.codex-global-state.sqlite?mode=ro'
    [[ -e "$db-wal" || -e "$db-journal" ]] || uri+='&immutable=1'
    local -a reader=(/usr/bin/sqlite3 -batch -noheader -readonly -cmd '.timeout 2000' "$uri")
    has_table=$(cd "$codex_dir" && "${reader[@]}" "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE type='table' AND name='settings')") || return 2
    if [[ "$has_table" == 1 ]]; then
      db_hints=$(cd "$codex_dir" && "${reader[@]}" "
        SELECT json_group_object(
          CASE key WHEN 'globalDictationHotkey' THEN 'globalDictationHold' ELSE 'globalDictationSingleTap' END,
          json_array(CASE WHEN json_valid(value) THEN json_extract(value,'$') ELSE value END))
        FROM settings WHERE scope='global' AND key IN ('globalDictationHotkey','globalDictationToggleHotkey')
          AND CASE WHEN json_valid(value) THEN json_type(value)!='null' ELSE value IS NOT NULL END;
      ") || return 2
    fi
  fi
  if [[ "$db_hints" == '{}' ]]; then print -r -- "$file_hints"; return; fi
  if [[ "$file_hints" == '{}' ]]; then print -r -- "$db_hints"; return; fi
  /usr/bin/osascript -l JavaScript -e '
    function run(args) {
      const merged = {};
      for (const map of args.map(JSON.parse)) {
        for (const key of Object.keys(map)) {
          merged[key] = [...new Set((merged[key] || []).concat(map[key]))].sort();
        }
      }
      return JSON.stringify(merged);
    }' "$file_hints" "$db_hints"
}
map_status() {
  regular_keymap
  local input="$keymap" result hints
  [[ -e "$input" ]] || input='-'
  result=$(parse_map check "$input" '{}') || return 2
  if [[ "$result" == ready ]]; then print ready; return; fi
  hints=$(legacy_hints) || return 2
  if [[ "$hints" == '{}' ]]; then print -r -- "$result"; else parse_map check "$input" "$hints" || return 2; fi
}
same_file() {
  [[ -f "$1" && ! -L "$1" && -f "$2" && ! -L "$2" ]] &&
    /usr/bin/cmp -s "$1" "$2" &&
    [[ $(/usr/bin/stat -f %Lp "$1") == $(/usr/bin/stat -f %Lp "$2") ]]
}
matches_before() {
  if [[ -f "$1/originally-missing" ]]; then
    [[ ! -e "$keymap" && ! -L "$keymap" ]]
  else
    same_file "$keymap" "$1/before.json"
  fi
}
cleanup() {
  if [[ -n "$scratch" && -d "$scratch" ]]; then /bin/rm -rf "$scratch"; fi
  if (( locked )); then /bin/rm -f "$lock_dir/pid"; /bin/rmdir "$lock_dir"; fi
  return 0
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

if [[ "$command_name" != undo ]]; then
  result=$(map_status) || exit 2
  case "$result" in
    ready) print '錄音快捷鍵已經設定好。'; exit 0 ;;
    missing)
      if [[ "$command_name" == check ]]; then print '未設定完整錄音快捷鍵。'; exit 1; fi ;;
    *) fail '無法確認快捷鍵設定。' ;;
  esac
elif [[ ! -d "$codex_dir" ]]; then
  print '暫時冇需要還原嘅設定。'
  exit 0
fi

/bin/mkdir -p "$codex_dir"
# Cooperating installers share this lock. Recheck the live file before every replacement.
for (( attempt=0; attempt<100; attempt++ )); do
  if /bin/mkdir "$lock_dir" 2>/dev/null; then locked=1; break; fi
  /bin/sleep 0.05
done
(( locked )) || fail "另一個操作用緊鎖。若先前操作中斷，請檢查 $lock_dir/pid 嘅程序已結束，先移走該鎖目錄。"
print -r -- "$$" > "$lock_dir/pid"
regular_keymap
# Keep the earlier toggle installer’s snapshot available for a second undo.
hold_backup="$codex_dir/codex-ime-dictation-hold-backup"
if [[ -e "$hold_backup" || -L "$hold_backup" || ( "$command_name" == apply && -d "$backup" ) ]]; then
  backup="$hold_backup"
fi
[[ ! -L "$backup" ]] || fail "備份路徑係捷徑，請先檢查 $backup"

if [[ "$command_name" == undo ]]; then
  if [[ ! -e "$backup" ]]; then print '暫時冇需要還原嘅設定。'; exit 0; fi
  [[ -d "$backup" && -f "$backup/after.json" && ! -L "$backup/after.json" &&
     ( -f "$backup/originally-missing" || -f "$backup/before.json" ) ]] || fail "備份唔完整，請先檢查 $backup"
  scratch=$(/usr/bin/mktemp -d "$codex_dir/.codex-ime-dictation.XXXXXXXX")
  plan="$backup/undo-plan"
  before="$backup/before.json"
  if [[ -f "$backup/originally-missing" ]]; then print '[]' > "$scratch/empty.json"; before="$scratch/empty.json"; fi
  original_hints='{}'
  current_hints=$(legacy_hints) || exit 2
  if [[ -f "$backup/legacy.json" ]]; then
    original_hints=$(<"$backup/legacy.json")
  elif [[ "$current_hints" != '{}' ]]; then
    # Older backups predate the hint snapshot. For these, assume the current
    # cache pre-existed; never suppress a historic shortcut without evidence.
    original_hints="$current_hints"
  fi
  restore_map=$(parse_map undo-map "$before" "$backup/after.json" "$original_hints" "$current_hints") || exit 2
  plan_applied() {
    if [[ -f "$plan/remove" ]]; then [[ ! -e "$keymap" && ! -L "$keymap" ]];
    else same_file "$keymap" "$plan/restore.json"; fi
  }
  if [[ -d "$plan" ]] && plan_applied; then
    # A previous run may have finished the protected replacement before cleanup.
    :
  else
    matches_before "$backup" || same_file "$keymap" "$backup/after.json" ||
      fail "安裝後快捷鍵檔案有其他改動，已保留。請比較 $backup/after.json 同 $keymap，再按備份手動還原錄音快捷鍵。"
    [[ ! -e "$plan" ]] || /bin/mv "$plan" "$scratch/previous-undo-plan"
    /bin/mkdir "$scratch/undo-plan"
    if [[ "$restore_map" != original ]]; then
      print -r -- "$restore_map" > "$scratch/undo-plan/restore.json"
      /bin/chmod "$(/usr/bin/stat -f %Lp "$before")" "$scratch/undo-plan/restore.json"
      : > "$scratch/undo-plan/suppressed"
    elif [[ -f "$backup/originally-missing" ]]; then
      : > "$scratch/undo-plan/remove"
    else
      /bin/cp -p "$before" "$scratch/undo-plan/restore.json"
    fi
    /bin/mv "$scratch/undo-plan" "$plan"
  fi
  if ! plan_applied; then
    # An interrupted install can leave a backup before the keymap was changed.
    matches_before "$backup" || same_file "$keymap" "$backup/after.json" ||
      fail "安裝後快捷鍵檔案有其他改動，已保留。請比較 $backup/after.json 同 $keymap，再按備份手動還原錄音快捷鍵。"
    if [[ -f "$plan/remove" ]]; then
      /bin/rm "$keymap"
    else
      /bin/cp -p "$plan/restore.json" "$scratch/restore"
      matches_before "$backup" || same_file "$keymap" "$backup/after.json" || fail '快捷鍵檔案剛有改動，已停止還原。'
      /bin/mv -f "$scratch/restore" "$keymap"
    fi
  fi
  plan_applied || fail "還原後設定有變動，已保留備份 $backup"
  latest_hints=$(legacy_hints) || exit 2
  required=$(parse_map undo-map "$before" "$backup/after.json" "$original_hints" "$latest_hints") || exit 2
  if [[ "$required" != original && ( ! -f "$plan/restore.json" || "$required" != "$(<"$plan/restore.json")" ) ]]; then
    fail "還原期間 Codex 快取有更新，請保留並檢查備份 $backup。"
  fi
  if [[ -f "$plan/suppressed" ]]; then
    print '已還原快捷鍵，並停用安裝後 Codex 快取嘅錄音快捷鍵。'
  else
    print '已還原安裝前嘅快捷鍵。'
  fi
  /bin/mv "$backup" "$scratch/completed-backup"
  exit 0
fi

result=$(map_status) || exit 2
if [[ "$result" == ready ]]; then print '錄音快捷鍵已經設定好。'; exit 0; fi
[[ "$result" == missing ]] || fail '無法確認快捷鍵設定。'
[[ ! -e "$backup" ]] || fail "已有上一次安裝嘅備份。請先執行 undo 或檢查 $backup。"
scratch=$(/usr/bin/mktemp -d "$codex_dir/.codex-ime-dictation.XXXXXXXX")
/bin/mkdir "$scratch/snapshot"
if [[ -f "$keymap" ]]; then
  /bin/cp -p "$keymap" "$scratch/snapshot/before.json"
  input="$scratch/snapshot/before.json"
else
  : > "$scratch/snapshot/originally-missing"
  print '[]' > "$scratch/empty.json"
  input="$scratch/empty.json"
fi
captured_hints=$(legacy_hints) || exit 2
print -r -- "$captured_hints" > "$scratch/snapshot/legacy.json"
parse_map apply "$input" "$captured_hints" > "$scratch/install" || exit 2
[[ $(parse_map check "$scratch/install" "$captured_hints") == ready ]] || fail '新快捷鍵設定未能通過檢查。'
if [[ -f "$scratch/snapshot/before.json" ]]; then
  /bin/chmod "$(/usr/bin/stat -f %Lp "$input")" "$scratch/install"
fi
/bin/cp -p "$scratch/install" "$scratch/snapshot/after.json"
latest_hints=$(legacy_hints) || exit 2
[[ "$captured_hints" == "$latest_hints" ]] || fail 'Codex 錄音設定剛有改動，請再執行安裝。'
matches_before "$scratch/snapshot" || fail '快捷鍵檔案剛有改動，請再執行安裝。'
/bin/mv "$scratch/snapshot" "$backup"
matches_before "$backup" || fail "快捷鍵檔案剛有改動，請檢查 $backup。"
if [[ -f "$backup/originally-missing" ]]; then
  /bin/ln "$scratch/install" "$keymap" || fail '另外一個程序已建立快捷鍵檔案，已停止安裝。'
else
  /bin/mv -f "$scratch/install" "$keymap"
fi
same_file "$keymap" "$backup/after.json" || fail "安裝期間快捷鍵檔案再有改動，已保留備份 $backup"
print '已加入輸入框錄音快捷鍵。'
