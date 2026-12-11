# Codex IME Dictation

> **純聽寫 Skill 已停止開發 · 2026-12-12**
> 實測 Codex 原生聽寫已解決我哋遇到嘅 Mac 速成出字問題。只想用速成講廣東話，可以先用內置聽寫，毋須另外安裝純 Skill。舊版保留喺[歷史檔案](dictation-only/README.md)。完整版同 Windows 測試版不受影響。
>
> **Dictation-only Skill retired.** Native Codex dictation now works with Hong Kong Quick Cangjie in our Mac test. The [archive](dictation-only/README.md) preserves the original downloads. This change applies only to the standalone Skill.

## 用速成講廣東話

喺 Codex 聽寫設定啟用全域聽寫，將長按快捷鍵設為右 Option。保持「速成」，點入聊天框，撳住右 Option 講廣東話，放手後檢查草稿。

## 聽寫及翻譯工具 · Downloads

| Choose a download | What you get |
| --- | --- |
| [聽寫＋翻譯 · Mac Beta 15 · 自訂快捷鍵](https://github.com/yooyoyoy1234/codex-ime-dictation/releases/download/desktop-beta-15/Codex-IME-Dictation-Beta-15-Mac.zip) | Mac menu bar app for dictation, translated drafts, live screen translation and inline WhatsApp voice message translation. |
| [Windows x64 · Experimental](https://github.com/yooyoyoy1234/codex-ime-dictation/releases/download/desktop-beta-1/Screen-Translate-Windows-x64-beta.1.zip) | Standalone live screen translation and voice drafts. Bundled offline models, approximately 1.17 GB. |


[Beta 15 發佈說明及 SHA-256](https://github.com/yooyoyoy1234/codex-ime-dictation/releases/tag/desktop-beta-15) · [快速使用說明](full/由此開始%20-%20快速使用說明.txt)

## 完整翻譯版

**Mac 6.2 Beta 15** 已移除聽寫期間自動轉換輸入法嘅功能。安裝同升級都唔會改 Codex 快捷鍵。波形選單提供「自訂快捷鍵…」、「權限與快捷鍵」同「複製上次結果」。英文字母同數字可配 Control 或 Command，F1–F12 亦可單用。詳見[使用說明](full/使用說明.txt)及[開發路線](full/ROADMAP.md)。

Mac Beta 15 leaves your input method and native Codex bindings untouched. It adds customizable shortcuts, permission checks and recovery for drafts that could not be inserted.


解壓 ZIP，雙擊「安裝.command」，揀好語言後按「儲存」。按住右 Command＋右 Option 講嘢，放手後譯文會填入原本嘅輸入框。已測試 macOS 原生同 WebKit 文字框，其他 App 嘅支援視乎輸入框實作。

可以喺 WhatsApp 語音泡泡下面睇譯文，唔使播錄音。喺選單列波形開啟「自動翻譯新收到嘅 WhatsApp 語音」，打開對話，見到新收到嘅語音就會自動翻譯。舊語音可以移滑鼠上去撳「譯」。譯過嘅語音會喺你部 Mac 按對話分夾儲存。第一次取得音檔時，WhatsApp 儲存選單可能會短暫出現。

如需啟用可選嘅本機多語言辨識。裝好 Homebrew 後，喺解壓資料夾執行下面指令，一次下載約 574 MB 嘅 Whisper 模型。將「對方講」設為「自動（本機辨識）」，收到西班牙文、法文、日文等語音時，就可以沿用「我想睇」嘅語言出譯文。本機翻譯需要相應語言組合。

```sh
zsh codex-ime-dictation/scripts/install-voice-languages.zsh
```

如果助手未能辨認目前對話，語音泡泡可能顯示「再試」。請保持該對話開啟，再按一次。

[第一次安裝同試用](full/由此開始%20-%20快速使用說明.txt) · [English setup and WhatsApp guide](full/Read%20Me.txt)

想用原生長按聽寫，喺 Codex 或 ChatGPT 嘅聽寫設定將長按設為右 Option，並清走用同一粒掣嘅語音對話或單次點按綁定。點入聊天框，按住講、放手出草稿。升級後如果快捷鍵冇反應，請喺 macOS「私隱與保安」重新准許 Codex Dictation Relay 使用輔助使用同輸入監察，再重開助手。

用選單列波形分開揀畫面同回覆語言。左 **Control＋左 Option** 圈選或停止畫面翻譯。喺文字框按住右 **Command＋右 Option** 講嘢，放手輸入翻譯草稿。普通本機翻譯需要 macOS 26 或以上，同已安裝嘅相應語言包。其他選擇及使用 Codex 帳戶補譯時會分享嘅資料，見[完整說明](full/使用說明.txt)。

The companion app is ad-hoc signed for beta testing. macOS can ask you to approve screen capture or other permissions again after an update. The [English guide](full/Read%20Me.txt) explains the shortcuts and language controls. To build the companion app locally with a compatible Swift SDK, run `zsh full/codex-ime-dictation/scripts/build-relay.zsh` from the repository root.

Independent community project for the Codex desktop app.

## Windows x64 測試版

適用於 Windows 10 2004 或更新版本嘅 x64 電腦。解壓整個 Windows ZIP，雙擊 **Install.cmd**。首次設定按 Windows 顯示語言預選閱讀同回覆語言。右 Ctrl＋右 Alt 圈選畫面，喺輸入框按住右 Win＋右 Alt 講翻譯草稿。Windows 版用自己嘅本機模型。見[Windows 使用說明](windows/使用說明.txt)。

The Windows OCR and translation engines have been exercised on test images using the bundled models on a Mac. Windows installation, global shortcuts, microphone capture and draft insertion still need testing on a Windows PC. [Report your result](https://github.com/yooyoyoy1234/codex-ime-dictation/issues) with your Windows version, keyboard layout, app and which step worked or failed.

Licensed under the [MIT License](LICENSE). Copyright (c) 2026 Choi Kwok Yin.
