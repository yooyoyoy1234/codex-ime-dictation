#!/bin/zsh
set -eu
umask 022

# Developer build only. The recipient installer uses the finished universal app.
(( $# <= 1 )) || { print -u2 'Usage: build-relay.zsh [output.app]'; exit 2; }
skill_dir=${0:A:h:h}
out=${1:-"${skill_dir:h}/Codex Dictation Relay.app"}
out=${out:a}
[[ $out == *.app ]] || { print -u2 'Output must be an .app bundle.'; exit 2; }
identifier=local.codexskills.dictationrelay
if [[ -e $out || -L $out ]]; then
  [[ -d $out && ! -L $out && -f "$out/Contents/Info.plist" &&
      "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$out/Contents/Info.plist")" == "$identifier" ]] ||
    { print -u2 "Refusing to replace another app at $out"; exit 1; }
fi

/bin/mkdir -p "${out:h}"
build=$(/usr/bin/mktemp -d "${out:h}/.relay-build.XXXXXXXX")
trap '/bin/rm -rf "$build"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
bundle="$build/Relay.app"
exe="$bundle/Contents/MacOS/DictationRelay"
/bin/mkdir -p "${exe:h}" "$build/sources"
sources=()
for swift_file in RelayApp.swift RegionOverlay.swift LiveScreenTranslation.swift ScreenTranslation.swift ScreenReader.swift SpeechRevision.swift TargetLanguagePicker.swift WelcomeWindow.swift TranslationEngine.swift CodexTranslation.swift DraftDestination.swift HoldSpeech.swift RightHandShortcut.swift SystemHotKeys.swift ShortcutWindow.swift VoiceMessageAudio.swift MultilingualVoice.swift WhatsAppVoice.swift VoiceMessageDownload.swift VoiceMessageArchive.swift IncomingVoice.swift VoiceMessageBubble.swift VoiceMessageWindow.swift; do
  /bin/cp "$skill_dir/translator/$swift_file" "$build/sources/$swift_file"
  sources+=("$build/sources/$swift_file")
done
jobs_to_wait=()
for cpu in arm64 x86_64; do
  /usr/bin/xcrun swiftc -O -parse-as-library -swift-version 5 -target "${cpu}-apple-macos13.0" \
    -module-cache-path "$build/cache-$cpu" "${sources[@]}" -o "$build/executable-$cpu" &
  jobs_to_wait+=($!)
done
compile_failed=0
for build_pid in "${jobs_to_wait[@]}"; do wait "$build_pid" || compile_failed=1; done
(( ! compile_failed )) || exit 1
/usr/bin/lipo -create "$build/executable-arm64" "$build/executable-x86_64" -output "$exe"
/bin/cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.codexskills.dictationrelay</string>
  <key>CFBundleName</key><string>Dictation Relay</string>
  <key>CFBundleDisplayName</key><string>Dictation Relay</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>DictationRelay</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleShortVersionString</key><string>6.2</string>
  <key>CFBundleVersion</key><string>30</string>
  <key>DictationRelayChannel</key><string>Beta 16 Preview</string>
  <key>CFBundleDocumentTypes</key><array><dict><key>CFBundleTypeName</key><string>Voice message</string><key>CFBundleTypeRole</key><string>Viewer</string><key>LSHandlerRank</key><string>Alternate</string><key>LSItemContentTypes</key><array><string>public.audio</string><string>org.xiph.ogg-audio</string><string>org.xiph.opus</string></array></dict></array>
  <key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>Agent Screen Translate</string><key>CFBundleURLSchemes</key><array><string>agent-screen-translate</string></array></dict></array>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Dictation Relay records your voice while you hold the dictation shortcut.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Transcribes your dictation and the voice messages you select for translation.</string>
</dict></plist>
PLIST
for translation in "$skill_dir"/translator/Localizations/*.strings; do
  resource_dir="$bundle/Contents/Resources/${translation:t:r}.lproj"
  /bin/mkdir -p "$resource_dir"
  /usr/bin/plutil -convert binary1 -o "$resource_dir/Localizable.strings" "$translation"
  /usr/bin/plutil -create binary1 "$resource_dir/InfoPlist.strings"
  for key in CFBundleDisplayName NSMicrophoneUsageDescription NSSpeechRecognitionUsageDescription; do
    if value=$(/usr/bin/plutil -extract "$key" raw -o - "$translation" 2>/dev/null); then
      /usr/bin/plutil -insert "$key" -string "$value" "$resource_dir/InfoPlist.strings"
    fi
  done
done
/usr/bin/codesign --force --sign - --timestamp=none "$bundle"
/usr/bin/codesign --verify --strict --all-architectures "$bundle"
architectures=$(/usr/bin/lipo -archs "$exe")
[[ $architectures == 'x86_64 arm64' || $architectures == 'arm64 x86_64' ]] ||
  { print -u2 "Unexpected architectures: $architectures"; exit 1; }
for compiled in "${sources[@]}"; do
  /usr/bin/cmp -s "$compiled" "$skill_dir/translator/${compiled:t}" ||
    { print -u2 'A Swift source changed during compilation. Run the build again.'; exit 1; }
done
flags=4 # RENAME_EXCL
[[ ! -e $out ]] || flags=2 # RENAME_SWAP
/usr/bin/osascript -l JavaScript - "$bundle" "$out" "$flags" <<'JS'
ObjC.bindFunction('renamex_np', ['int', ['char *', 'char *', 'unsigned int']]);
function run(args) {
    if ($.renamex_np(args[0], args[1], Number(args[2])) !== 0)
        throw Error('Could not publish the staged app at ' + args[1]);
}
JS
print -r -- "Built $out"
