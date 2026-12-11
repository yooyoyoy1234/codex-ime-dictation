# Agent Connect · Mac 預覽版

裝好同一個資料夾入面嘅 Mac 完整版，或者已經裝咗 [Mac 完整版 Beta 15](https://github.com/yooyoyoy1234/codex-ime-dictation/releases/tag/desktop-beta-15) 就可以直接試。保留原來嘅 App、語言同快捷鍵。**唔需要裝已封存嘅純聽寫 Skill。**

## 我想喺其他 Agent 講嘢出字

打開 Codex Dictation Relay，點入對話框，按住右 Command ＋ 右 Option，講完放手。譯文會按「我想用嚟覆」嘅語言填入草稿，等你睇完先傳送。想出原文可以喺波形選單開「自訂快捷鍵…」，為額外原文聽寫揀一組未被佔用嘅掣。左 Control ＋ 左 Option 用嚟圈選畫面或停止翻譯。

呢種用法毋須連接 Agent。輸入框要接受貼上。請留喺同一格等結果，切換視窗、組字或密碼欄可能阻止貼入。未見到文字可以喺波形選單揀「複製上次結果」。

## 我想叫 Agent 幫我譯

1. 完整解壓，雙擊 **連接 Agent.command**。建議用 Python 3.11 或以上。可以先揀「本機試譯」試英譯日，唔會改任何設定。普通本機翻譯需要 macOS 26 或以上，同埋已安裝相應語言包。
2. 揀你用緊嘅 Agent，再撳「加入設定」。每個 Agent 只需做一次。之後可以返嚟加第二個，或者揀同一個移除設定。
3. 重新載入該 Agent，喺信任嘅工作區開啟工具，試下講「用 screen-translate 將 Where is the station? 譯成日文」。請確認 Agent 真係用咗 translate_text。想翻譯畫面就講「用 screen-translate 開啟圈選」，再親手拖曳範圍。

支援設定範本包括 Grok CLI、Gemini CLI、Cursor、Claude Desktop、VS Code 同 Codex CLI。「已有設定」代表設定檔有呢個項目。Agent 仍然可能要求重新啟動、批准用工具，或者停用未信任工作區嘅工具。Grok CLI 同 Grok Bot 桌面 App 要分開驗證。其他支援本機 stdio MCP 嘅 Agent，揀「其他 Agent」複製設定片段，合併入客戶端原有設定。

連接工具只處理預設用戶設定。修改已有檔案前會喺同一資料夾留低隱藏備份，檔名以 .agent-connect.bak 結尾。備份可能有私人設定，唔好分享。遇到同名衝突、連結、JSON 註解或不支援嘅格式會保留原檔，請用「複製設定」。Python 3.9–3.10 只可自動修改 JSON，Grok CLI 同 Codex CLI 要用複製方式。若手動合併過設定，移除時只刪除 screen-translate 一項。

## 資料同測試範圍

Agent 可要求翻譯提供嘅文字、打開圈選、停止畫面翻譯或打開設定。工具唔會將桌面截圖、草稿或咪高峰交畀 Agent，亦唔會代你傳送訊息。文字翻譯喺 Mac 本機執行，但你貼入 Agent 嘅文字同工具回傳嘅譯文，仍受該 Agent 嘅資料處理方式影響。

草稿實測用速成同本機合成嘅廣東話錄音。Grok Bot、Muse 同 Cursor 嘅實際聊天框都見到原文同英文譯文。測試經本機錄音檔辨認後調用完整版寫入程式，未覆蓋實體快捷鍵同咪高峰收音。

實測 Grok CLI 列出四個工具、Gemini CLI 喺信任嘅測試目錄連線、Codex CLI 讀到設定。本機有經 MCP 英譯日試譯。六款 Agent 嘅設定已做自動測試，仍需逐款用真實對話驗證。

## For other agents

Install Mac Beta 15 once. Open 連接 Agent.command, choose your client, then choose 加入設定 to add screen-translate. Reload the client. Choose 移除設定 to disconnect. Keyboard shortcuts work independently. The connector requires Python 3.11+ for TOML profiles and 3.9+ for JSON profiles.

Clients that can run local commands without MCP can pipe text into the helper. Run this example from the extracted folder. Only translated text goes to standard output.

```sh
printf '%s' 'Where is the station?' | python3 codex-ime-dictation/scripts/agent_connect.py translate --source en --target ja
```

See the configuration guides for [Cursor](https://cursor.com/guides/coding-agent-mcp), [VS Code](https://code.visualstudio.com/docs/agents/reference/mcp-configuration) and [Claude Desktop](https://py.sdk.modelcontextprotocol.io/get-started/real-host/).
