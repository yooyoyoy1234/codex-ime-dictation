# Codex IME Dictation

保持速成，用 Codex 內置聽寫直接出字喺聊天草稿。Use native Codex dictation while keeping your usual keyboard input source. Tested with Hong Kong Quick Cangjie (速成).

| Choose a download | What you get |
| --- | --- |
| [純聽寫 · Dictation only](https://github.com/yooyoyoy1234/codex-ime-dictation/releases/download/desktop-beta-1/Codex-Dictation-Only-macOS.zip) | A small Codex skill that configures right Option for native dictation. |
| [聽寫＋翻譯 · Full translation beta](https://github.com/yooyoyoy1234/codex-ime-dictation/releases/download/desktop-beta-3/Codex-IME-Dictation-6.2-beta.3-macOS.zip) | The same shortcut plus a Mac menu bar app for live screen translation and translated voice drafts. |
| [Windows x64 · Experimental](https://github.com/yooyoyoy1234/codex-ime-dictation/releases/download/desktop-beta-1/Screen-Translate-Windows-x64-beta.1.zip) | Standalone live screen translation and voice drafts. Bundled offline models, approximately 1.17 GB. |

## 純聽寫點用

1. 下載上面「純聽寫」，解壓後雙擊 **Install.command**。
2. 用 ⌘Q 退出再開 Codex。喺 Codex 設定啟用全域聽寫。
3. 保持速成，點一下聊天框。撳一下鍵盤右邊嘅 **Option**，講完再撳一下，文字就會入草稿。

To install, extract the chosen ZIP and double-click **Install.command**. Quit and reopen the Codex desktop app, enable global dictation in Codex settings, focus the composer and tap **right Option** to start and finish. To restore the previous shortcut, ask Codex to use the installed skill to undo the change.

## 完整翻譯版

Mac 6.2 Beta 3 已喺微信實機試過。保持速成，點入聊天輸入框，長按右 Option 講嘢，放手後原文就會出喺草稿。升級後如果快捷鍵冇反應，請喺 macOS「私隱與保安」重新准許 Codex Dictation Relay 使用輔助使用同輸入監察，再重開助手。

用選單列波形分開揀畫面同回覆語言。右 **Control＋右 Option** 圈選或停止畫面翻譯。喺文字框按住右 **Command＋右 Option** 講嘢，放手輸入翻譯草稿。普通本機翻譯需要 macOS 26 或以上，同已安裝嘅相應語言包。其他選擇及使用 Codex 帳戶補譯時會分享嘅資料，見[完整說明](full/使用說明.txt)。

The companion app is ad-hoc signed for beta testing. macOS can ask you to approve screen capture or other permissions again after an update. The [English guide](full/Read%20Me.txt) explains the shortcuts and language controls. To build the companion app locally with a compatible Swift SDK, run `zsh full/codex-ime-dictation/scripts/build-relay.zsh` from the repository root.

Independent community project for the Codex desktop app.

## Windows x64 測試版

適用於 Windows 10 2004 或更新版本嘅 x64 電腦。解壓整個 Windows ZIP，雙擊 **Install.cmd**。首次設定按 Windows 顯示語言預選閱讀同回覆語言。右 Ctrl＋右 Alt 圈選畫面，喺輸入框按住右 Win＋右 Alt 講翻譯草稿。Windows 版用自己嘅本機模型。見[Windows 使用說明](windows/使用說明.txt)。

The Windows OCR and translation engines have been exercised on test images using the bundled models on a Mac. Windows installation, global shortcuts, microphone capture and draft insertion still need testing on a Windows PC. [Report your result](https://github.com/yooyoyoy1234/codex-ime-dictation/issues) with your Windows version, keyboard layout, app and which step worked or failed.

Licensed under the [MIT License](LICENSE). Copyright (c) 2026 Choi Kwok Yin.
