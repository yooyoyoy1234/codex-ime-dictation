# 純聽寫 Skill 歷史檔案 · Dictation-only Skill archive

**2026-12-12 起停止開發及維護。** 原始碼同過往安裝包保留作歷史參考。只想用速成聽寫，建議先用 Codex 內置功能。

## 點解停止開發

以前用 Mac 速成輸入法聽寫，有時錄到音，放手後聊天框卻冇字。純 Skill 負責設定右 Option 快捷鍵，完整版嘅助手先會暫時切換輸入法。

2026 年 12 月 12 日，我哋喺 Mac 桌面版 26.1209.22210 實測，原生聽寫已解決上述問題。助手已退出，保持「速成」，撳住右 Option 講廣東話，放手後文字直接出現喺 Codex 草稿，期間冇見到轉去 ABC。

測試沿用之前設好嘅右 Option 快捷鍵。未另外驗證全新安裝、其他輸入法或其他 App。今次只停止開發獨立純 Skill，[完整版同 Windows 測試版](../README.md)不受影響。

## Why development ended

We retired the standalone dictation-only Skill on 12 December 2026. In our test on Mac desktop version 26.1209.22210, native Codex dictation resolved the missing-text issue with Hong Kong Quick Cangjie. With the companion app closed, we held right Option, spoke Cantonese and released it. Text appeared in the Codex draft with no visible switch to ABC.

The existing right Option binding was still in place. This test did not cover a clean installation, other input methods or other apps. The Skill only configured shortcuts. The full companion handled input switching.

## 歷史下載 · Historical downloads

- [最後版本 · Right Option hold fix](https://github.com/yooyoyoy1234/codex-ime-dictation/releases/download/desktop-beta-13-hold-fix/Codex-Dictation-Only-Hold-Fix.zip)
- [初版 · Original release](https://github.com/yooyoyoy1234/codex-ime-dictation/releases/download/desktop-beta-1/Codex-Dictation-Only-macOS.zip)
- [原始碼 · Archived source](codex-dictation-shortcut/)
