---
name: screen-translate
description: Connect a local macOS or Windows translator to an agent, translate text on-device, start or stop live translation of a user-selected screen region, and help dictate translated drafts into the active editor.
---

# Desktop translation

Install the desktop companion from the matching OS release first. Its physical shortcuts work in editable fields across apps. The user reviews the draft before sending.

For an MCP client, add the server entry printed by the companion's adapter. On macOS run `python3 ~/.agents/skills/codex-ime-dictation/scripts/agent_bridge.py config`. On Windows open **Screen Translate MCP** from Start. Merge the single server into the client’s existing configuration. A client with shell tools can run the installed adapter with `select`, `stop` or `settings` directly.

- `translate_text` accepts `text` plus optional language codes `target` and `source`. The default target is the saved screen target. The supplied text is translated locally.
- `select_translation_region` asks the user to drag the area of the desktop they want translated. `stop_screen_translation` removes that region. The agent receives the command result. The screen stays on the user's machine.
- `open_translation_settings` opens searchable, independent screen and voice targets. Users can dictate a draft in one language while the selected screen region continues in another. The speech input language can be set separately.

On Mac, tap and release **right Control + right Option** to select or stop. Hold **right Command + right Option** to dictate a translated draft. On Windows the equivalents are **right Ctrl + right Alt** and **right Win + right Alt**. Original Windows dictation uses right Alt. Users with AltGr or without a right Win key can enable F8 for original and F9 for translated dictation. For a short label guessed in the wrong language, specify the source in desktop settings. **完整譯文** shows text too long to fit in place.
