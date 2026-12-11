# Mac 完整版開發路線

純聽寫 Skill 已經[停止開發](../dictation-only/README.md)。完整版同 Codex 各自管理快捷鍵。安裝、升級、錄音同貼字都要保留使用者揀嘅輸入法，唔改 Codex 快捷鍵。跨 Agent 工具只會喺用戶另行選擇連接時改 MCP 設定。

## 6.2 Beta 15 · 快捷鍵與權限

- [x] 移除自動轉 ABC、監察 Codex 收音同改寫原生快捷鍵嘅程式。升級只清理安裝記錄可以核對嘅舊檔案，保留使用者改過嘅內容。
- [x] 保留 Beta 14 左右修飾鍵設定，支援英文字母、數字同 F1–F12。系統拒絕登記時保留原設定。
- [x] 選單列顯示權限同快捷鍵監聽狀態。未能確認貼入草稿時，可直接複製上次結果。
- [ ] 實機試用。喺速成及拼音分別試 Codex 原生右 Option、助手翻譯草稿、圈選畫面同外置鍵盤。確認新舊 Mac 升級後嘅權限提示、語音啟動、草稿同原來輸入法。唔好傳送測試訊息。

## 跨 Agent 連接 · Mac Beta 16 本機預覽

- [x] 沿用 Beta 15 完整版。同一套快捷鍵可喺支援嘅輸入框填入草稿，唔需要登記 MCP。純聽寫版繼續封存。
- [x] 加入可選嘅「連接 Agent.command」同命令列試譯。只喺用戶指定嘅客戶端加入或移除設定。提供通用 MCP 設定畀其他客戶端。
- [x] 暫存設定測試。Grok CLI 列出四個工具，Gemini CLI 喺信任嘅測試目錄連線，Codex CLI 讀取設定。Mac 本機經 MCP 試譯英語至日文。
- [ ] 逐一驗證六款客戶端由對話呼叫到譯文，測試取消圈選、權限提示、升級後重新連接。Grok Bot 同 Grok CLI 分開測試。記錄支援版本同未支援情況。
- [x] 在速成下用本機合成嘅廣東話錄音驗證原文同英譯。Grok Bot 1.11.1、Cursor 3.34.8 逐字讀回並核對畫面，Muse 16.0 以輸入框畫面核對。測試用 Apple DictationTranscriber 讀取錄音，再經完整版 SpeechRevision 同 DraftDestination 寫入，無傳送測試訊息。
- [x] 修正英文問路時將「最近」錯譯為 recently。加入距離、時間同唔相關語句嘅回歸測試。
- [ ] 逐款試實體快捷鍵、咪高峰同原生聽寫，另試組字中、轉視窗同密碼欄，確認無誤送或重複貼入。

喺 full 目錄執行 `python3 -B tests/AgentConnect.py`。完整測試用 Python 3.11 或以上。測試資料只寫入臨時資料夾。使用方法見 [Agent Connect](Agent%20Connect.md)。

## 後續 · 安裝同更新

1. 驗證穩定簽署身份同公證流程，記錄乾淨安裝及升級時需要重新批准嘅權限。保留使用者選擇，唔自動改 macOS 授權。
2. 加入可關閉嘅更新檢查，分開穩定版同測試版，核對版本及來源，更新失敗可以還原。
3. 用無私人資料嘅測試草稿核對貼字結果。測試 App 切換、輸入法組字、密碼欄同選取文字，避免重複貼入。

## 穩定版候選功能

優先試個人詞庫、按 App 記住閱讀及回覆語言、日文語境及語氣。用同一批例句比較翻譯速度同意思有冇偏差。後續按試用結果決定雙向翻譯、手機版同 Windows 功能。

## 測試方法

喺 full 目錄使用 Swift 5 語言模式。下列快捷鍵測試只用模擬手勢，最後一項會喺登入咗嘅 Mac 暫時登記兩組快捷鍵，再釋放。

```zsh
set -e
d=$(mktemp -d)
for test in RightHandShortcutHold CustomShortcuts StandardHotKeys ShortcutRegistration; do
  swiftc -swift-version 5 codex-ime-dictation/translator/{RightHandShortcut,SystemHotKeys}.swift "tests/$test.swift" -o "$d/$test"
  "$d/$test"
done
```

用 `zsh tests/NoInputSwitch.zsh 新版解壓目錄 舊版解壓目錄` 檢查兩種架構、全新安裝、重裝同升級。目錄內應有 Install.command，舊版用 Beta 13、14 或 15。測試會喺臨時目錄執行安裝程式，唔會啟動助手。

用以下指令驗證「最近」嘅語境。已裝中英翻譯同本機模型嘅 Mac 可以再加 `--local` 跑試譯。

```zsh
d=$(mktemp -d)
swiftc -swift-version 5 codex-ime-dictation/translator/{SpeechRevision,CodexTranslation,TranslationEngine,TargetLanguagePicker}.swift tests/SpokenDirections.swift -o "$d/directions"
"$d/directions"
```
