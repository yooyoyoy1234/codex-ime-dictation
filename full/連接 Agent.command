#!/bin/zsh
set -eu
umask 077
base=${0:A:h}
helper="$base/codex-ime-dictation/scripts/agent_connect.py"
# Prefer a stable interpreter, independent of the user's active virtualenv.
for py in /opt/homebrew/bin/python3 /usr/local/bin/python3 /usr/bin/python3; do
    if [[ -x "$py" ]] && "$py" -I -c 'import sys; sys.exit(sys.version_info < (3, 9))' 2>/dev/null; then
        break
    fi
    py=''
done
if [[ -z "$py" || ! -f "$helper" ]]; then
    print -u2 '請完整解壓，並安裝 Python 3.11 或更新版本。'
    exit 1
fi
exec /usr/bin/osascript - "$py" "$helper" <<'APPLESCRIPT'
on run argv
    set helper to quoted form of (item 1 of argv) & " -I " & quoted form of (item 2 of argv) & " "
    set names to {"Grok CLI", "Gemini CLI", "Cursor", "Claude Desktop", "VS Code", "Codex CLI", "其他 Agent · 複製通用 MCP 設定", "本機試譯 · 英文 → 日文"}
    set keys to {"grok", "gemini", "cursor", "claude", "vscode", "codex", "cursor"}
    set titleText to "連接 Agent · Mac 預覽版"
    repeat
        set picked to choose from list names with title titleText with prompt "揀要用翻譯工具嘅 Agent。只用快捷鍵輸入草稿可以直接關閉。" OK button name "繼續" cancel button name "完成"
        if picked is false then return
        set chosen to item 1 of picked
        repeat with i from 1 to count of names
            if item i of names is chosen then exit repeat
        end repeat
        try
            if i = 8 then
                set answer to do shell script helper & "test"
                display dialog "Where is the station?" & return & answer with title titleText buttons {"好"} default button "好"
            else
                set keyName to item i of keys
                set action to "複製設定"
                if i < 7 then
                    try
                        set stateText to do shell script helper & "status " & keyName
                        set choice to "加入設定"
                        if stateText is "已有設定" then set choice to "移除設定"
                        set action to button returned of (display dialog chosen & " · " & stateText & return & return & "只改呢個 Agent 嘅用戶設定。修改前會備份現有檔案。Agent 可要求本機翻譯文字或開啟圈選，範圍由你決定。" with title titleText buttons {"返回", "複製設定", choice} cancel button "返回")
                    on error errText number errID
                        if errID is -128 then error number -128
                        display dialog errText with title chosen buttons {"返回", "複製設定"} cancel button "返回"
                    end try
                end if
                if action is "複製設定" then
                    set configText to do shell script helper & "config " & keyName
                    set the clipboard to configText
                    set msg to "設定已複製。請加入 Agent 嘅 MCP 設定，保留原有項目。"
                else if action is "加入設定" then
                    set msg to do shell script helper & "connect " & keyName
                    set msg to msg & "。請重新載入 Agent，再試講「用 screen-translate 將 Hello 譯成日文」。" & return & "只喺你信任嘅工作區批准工具。"
                else
                    set msg to do shell script helper & "remove " & keyName
                    set msg to msg & "。請重新載入 Agent。"
                end if
                display dialog msg with title chosen buttons {"好"} default button "好"
            end if
        on error errText number errID
            if errID is not -128 then display dialog errText with title titleText buttons {"好"} default button "好" with icon caution
        end try
    end repeat
end run
APPLESCRIPT
