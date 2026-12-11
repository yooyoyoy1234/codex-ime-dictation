---
name: codex-ime-dictation
description: Set up translated drafts, keyboard shortcuts, screen translation and the MCP bridge on macOS or Windows. On Mac, translate WhatsApp voice messages inline and archive their audio by conversation. Native Codex dictation is configured separately.
---

# 跨輸入法聽寫及翻譯

- **Mac 完整版 Beta 16 預覽版自訂快捷鍵。** 打開選單列波形 →「自訂快捷鍵…」。點選左、右兩欄嘅 ⌃ Control、⌥ Option、⌘ Command 或 ⇧ Shift。純修飾鍵組合分左右，每行兩粒。額外嘅原文聽寫預設關閉，亦可以單用 Control、Command 或左 Option。
想用字母或數字，喺「主鍵」揀 A–Z 或 0–9，再配 Control 或 Command，例如 Control＋Shift＋J。F1–F12 可以單用，部份鍵盤要加按 fn。加咗主鍵之後，左右修飾鍵都用得，兩欄會同步。字母按美式鍵盤實體位置識別。
撳 × 清空一行即停用嗰組掣。「儲存」即時生效，「還原預設」再儲存可重設助手快捷鍵。助手會檢查重複鍵、常用編輯鍵同 macOS 拒絕登記嘅組合，未必認到其他 App 私下監聽嘅快捷鍵。撞掣時請換一組。
波形 →「權限與快捷鍵」可查看各項權限，按該項開啟系統設定。更新後如需重新授權，完成後揀「重新檢查權限」，按 macOS 提示重開。畫面翻譯先需要螢幕錄製。譯文未能直接貼入時，喺波形選單揀「複製上次結果」，再手動貼入。結果只暫存喺記憶體，退出助手前請先複製。

- **Mac WhatsApp 收到嘅語音。** 喺波形選單開啟「自動翻譯新收到嘅 WhatsApp 語音」。之後打開對話，新收到嘅普通語音喺畫面出現時會自動轉文字，再用「我想睇」嘅語言貼住氣泡顯示。開啟之前收到嘅語音可以滑鼠移上去撳「譯」，或者喺波形選單揀「點選 WhatsApp 語音翻譯…」再點訊息。撳「原文」可展開對照。錄音放喺 ~/WhatsApp Voice Messages/Conversations/，每個對話有一個同名資料夾。雙方嘅語音同屬一個對話，群組用群組名。首次匯出如果要用到氣泡嘅選項，助手會短暫隱藏游標，撳完即刻還原位置。想喺 Finder 睇檔案，可以喺波形選單揀「開啟 WhatsApp 語音資料夾」。重譯會先核對已歸檔嘅錄音。首次取得音檔會用 WhatsApp 嘅「儲存至下載項目」，再移出下載項目，並處理今次匯出嘅「最近已儲存」確認。第一次 macOS 可能會要求存取「下載項目」。自動翻譯喺本機處理。未支援嘅語言可手動選擇「對方講」再辨識，或就該次音訊選用 Apple 網上辨識。Codex 補譯只接收已辨識文字。

- **Mac 多語言語音訊息。** 要喺本機自動辨認西班牙文、英文、日文、韓文、法文、普通話、粵語等語音，可用 Homebrew 再執行 `zsh scripts/install-voice-languages.zsh`，一次下載約 574 MB 模型。喺「對方講」揀「自動（本機辨識）」；亦可就已知嘅口語手動選擇再辨識。此模型只負責語音轉原文，譯文沿用「我想睇」同已安裝嘅本機翻譯組合。

- **右 ⌥ 輸入原文。** 呢個版本唔會切換輸入法，安裝或升級亦唔會改動 Codex 嘅快捷鍵。舊設定會保留。只想用原生聽寫，可以喺 Codex 聽寫設定揀長按右 Option，毋須安裝助手。冇開 Codex 時，已啟用嘅助手仍可用 Apple 語音辨識輸入原文。 唔好安裝已停止開發嘅純聽寫 Skill。
- **右 ⌘ ＋ 右 ⌥ 輸入譯文。** 保持目的地文字框有游標，兩個掣一齊按住講，放手後將譯文放入草稿。Mac 波形選單「翻譯語言…」提供「我想睇」同「我想用嚟覆」兩個獨立選擇。「更多設定…」入面嘅「我講」揀口語。用捲軸瀏覽全部語言，或輸入中文名、英文名、當地語言名或代碼搜尋，例如「丹麥」、Danish 或 da。點選結果再按「儲存」。亦可輸入自訂語言或更改口語。

- **持續原位翻譯。** 左 Control＋左 Option 一齊撳再放手，拖過文字；再撳一次停止。圈選完成後可同時聽寫。畫面沿用獨立嘅閱讀語言，改語音語言時選區繼續更新。亦可以喺波形選單啟動。讀唔晒可揀「睇完整範圍譯文…」，漏譯可揀「重試未譯文字」或喺設定指定畫面原文語言。ScreenCaptureKit 只擷取呢個範圍並排除伴隨 App 嘅圖層。支援原況文字嘅 Mac 由 VisionKit 交回同一份辨識結果嘅文字同位置。未能核對完整位置時用 Vision 準確辨識。畫面會保留項目符號、欄位間距同氣泡邊界，只遮住有原文嘅行。已知嘅日文漏動詞或編號遺失會交本機校對，其他行先出。程式依照原行位置顯示，譯文覆喺原行，隨內容更新或清走，可以照常點擊底下嘅畫面。喺選單可停止或重新圈選。未有本機譯文時，用戶可明確允許 Codex 補譯該範圍之後新認到嘅文字，重新圈選後要重新選擇。
- **一次圈選畫面文字。** 撳選單列波形圖示，再揀「圈選畫面文字翻譯…」。拖過要譯嘅字，放手後浮窗會顯示同一目標語言嘅譯文。Esc 取消。Apple Vision 喺本機辨認範圍內嘅文字。本機語言組合唔支援時，浮窗會顯示原文，可以按「用 Codex 譯圈選文字」將呢段文字交畀 Codex。已有譯文時，可按「用 Codex 校對呢段」交出今次圈選嘅原文同初稿；校對失敗仍可複製原本嘅譯文。
- **聽寫語境及文法修正。** 喺「更多設定」揀「語境及文法修正」，回覆語氣可選「自然有禮」或「朋友口吻」。本機使用可用嘅 Apple Intelligence 模型，參考原句及同一視窗五分鐘內上次成功輸入嘅最後一句。修正同音字、慣用語同文法，保留人名、數字同語氣。揀「本機優先，Codex 補修」本機未能可靠修句時，會將今句、已有嘅初稿、所選語氣同上述上一句交畀 Codex 對照。修正服務暫時未能使用而普通本機翻譯可用時，選單會註明今次用了普通翻譯。

## 其他 agent 同 Windows

Mac 跨 Agent 預覽沿用完整版嘅全域快捷鍵。想用語音寫草稿，直接點入目標 App 輸入框再撳快捷鍵。只有要 Agent 主動調用翻譯工具先需要 MCP。預覽包嘅「連接 Agent.command」可以揀 Grok CLI、Gemini CLI、Cursor、Claude Desktop、VS Code 或 Codex CLI，亦可複製標準設定。唔好假設桌面 App 同同名 CLI 共用設定。

用 Python 3.11 或以上執行 `python3 scripts/agent_connect.py check` 檢查本機四個工具，`test` 會試譯一個固定英文例句到日文。客戶端代號為 `grok`、`gemini`、`cursor`、`claude`、`vscode`、`codex`。`status 代號` 只核對設定，`config 代號` 產生片段。只按用戶指定用 `connect 代號` 加入或用 `remove 代號` 移除。唔好改信任選項。無 MCP 但可以行本機指令嘅 Agent 可以經標準輸入傳文字畀 `python3 scripts/agent_connect.py translate --target ja`。預覽包帶嘅腳本可直接使用，公開 Beta 15 包只有原有嘅 agent_bridge.py。

支援 stdio MCP 嘅 agent 可以直接用呢個 skill 入面嘅 `scripts/agent_bridge.py`。Mac 用 Python 3.9 或以上執行 `python3 scripts/agent_bridge.py config` 取得本機絕對路徑設定。Windows 雙擊發行包內嘅 `Install.cmd`，裝好後開始功能表有「Screen Translate MCP」設定檔捷徑。將輸出嘅 server 加入用戶揀嘅 MCP 客戶端。唔好覆寫現有設定。沒有 MCP 嘅 agent 可以用同一腳本執行 `select`、`stop` 或 `settings`，一般聊天框亦可以直接用快捷鍵。
MCP 有 `translate_text`、`select_translation_region`、`stop_screen_translation` 同 `open_translation_settings`。圈選要由用戶拖曳，呼叫工具只打開選取介面。文字翻譯走本機，工具唔會取得整個桌面或聊天草稿。

**Windows。** 右 Ctrl＋右 Alt 圈選或停止。按住右 Win＋右 Alt 講，放手輸入譯文。按住右 Alt 可輸入原文，AltGr 配置會保留畀平日打字。程式視窗有獨立嘅「畫面譯做」同「語音譯做」，可以指定畫面原文、重試未譯項目或睇完整譯文。離線包用 Whisper、M2M-100、Tesseract 同 PP-OCR，語言選擇以發行包實際支援為準。

## 安裝及檢查

Mac 試用版 ZIP 解壓後，執行上層嘅 `Install.command` 或 `安裝.command`。全新安裝跟 macOS 顯示語言。首次打開可搜尋閱讀及回覆語言，用本機例句試譯，再儲存。已用過嘅人可從選單「翻譯語言…」打開同一頁。佢會安裝 skill 同通用 macOS App 到 `~/Applications/Codex Dictation Relay.app` 並開啟。首次啟用時由用戶批准 macOS 咪高峰、語音辨識、輔助使用及輸入監察。已設定語言嘅用戶升級時沿用原設定。只取得 skill 原始碼時，可執行 `scripts/build-relay.zsh` 本機重建 App（需要具備適用 SDK 嘅 Swift 開發工具），然後開啟產生嘅 App。

## 翻譯及驗收

翻譯手勢由 macOS 伴隨 App 處理，使用 Apple Speech。支援本機辨識嘅口語喺裝置處理，其他可使用 Apple 語音服務。普通翻譯喺 macOS 26 或以上優先使用 Apple 已安裝嘅翻譯組合。若用戶選擇用 Codex 帳戶補譯，先將辨識文字同目標語言交畀已登入嘅 Codex CLI。可以自填語言或方言名，翻譯能力視乎供應服務同語言組合。伴隨 App 最低系統版本係 macOS 13。

外置聲卡沿用系統預設輸入，由首選輸入對選取有聲嘅聲道，轉成單聲道畀辨識器。若有錄音時間但冇文字，先檢查選單列顯示嘅咪高峰訊號或語音狀態。

驗收要睇原來嘅草稿有冇出現預期文字同有冇保持未送出。原生及網頁文字框均直接輸入。網頁冇公開游標座標時，按手勢當刻嘅視窗同鍵盤焦點輸入。切換視窗、進行緊輸入法組字或密碼欄時，可喺選單列「查看上次結果」取回譯文。退出伴隨 App 會停止全域翻譯。原生聽寫按鍵由用戶喺 Codex 自行設定。
