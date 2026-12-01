# Codex IME Dictation for Mac

保持速成，用 Codex 內置聽寫直接出字喺聊天草稿。Use native Codex dictation while keeping your usual keyboard input source. Tested with Hong Kong Quick Cangjie (速成).

| Choose one Mac download | What you get |
| --- | --- |
| [純聽寫 · Dictation only](https://github.com/yooyoyoy1234/codex-ime-dictation/releases/download/mac-beta-1/Codex-Dictation-Only-macOS.zip) | A small Codex skill that configures right Option for native dictation. |
| [聽寫＋翻譯 · Full translation beta](https://github.com/yooyoyoy1234/codex-ime-dictation/releases/download/mac-beta-1/Codex-IME-Dictation-6.2-beta.1-macOS.zip) | The same shortcut plus a Mac menu bar app for live screen translation and translated voice drafts. |

## 純聽寫點用

1. 下載上面「純聽寫」，解壓後雙擊 **Install.command**。
2. 用 ⌘Q 退出再開 Codex。喺 Codex 設定啟用全域聽寫。
3. 保持速成，點一下聊天框。撳一下鍵盤右邊嘅 **Option**，講完再撳一下，文字就會入草稿。

To install, extract the chosen ZIP and double-click **Install.command**. Quit and reopen the Codex desktop app, enable global dictation in Codex settings, focus the composer and tap **right Option** to start and finish. To restore the previous shortcut, ask Codex to use the installed skill to undo the change.

## 完整翻譯版

用選單列波形分開揀畫面同回覆語言。右 **Control＋右 Option** 圈選或停止畫面翻譯。喺文字框按住右 **Command＋右 Option** 講嘢，放手輸入翻譯草稿。普通本機翻譯需要 macOS 26 或以上，同已安裝嘅相應語言包。其他選擇及使用 Codex 帳戶補譯時會分享嘅資料，見[完整說明](full/使用說明.txt)。

The companion app is ad-hoc signed for beta testing. macOS can ask you to approve screen capture or other permissions again after an update. The [English guide](full/Read%20Me.txt) explains the shortcuts and language controls. To build the companion app locally with a compatible Swift SDK, run `zsh full/codex-ime-dictation/scripts/build-relay.zsh` from the repository root.

Independent community project for the Codex desktop app.
