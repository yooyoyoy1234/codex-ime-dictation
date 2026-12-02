#!/bin/zsh
# Installs only the local recognition tools and multilingual model.
set -eu
umask 077
brew_bin=$(command -v brew || true)
if [[ -z $brew_bin ]]; then
  for location in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [[ -x $location ]]; then brew_bin=$location; break; fi
  done
fi
[[ -n $brew_bin ]] || { print -u2 'Install Homebrew from https://brew.sh and run this script again.'; exit 1; }
HOMEBREW_NO_INSTALL_CLEANUP=1 "$brew_bin" install ffmpeg whisper-cpp
dir="$HOME/Library/Application Support/Codex Dictation Relay/Models"
mkdir -p "$dir"
model=ggml-large-v3-turbo-q5_0.bin
expected=394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2
valid() { [[ -f $1 ]] && [[ "$(/usr/bin/shasum -a 256 < "$1")" == "$expected  -" ]]; }
if ! valid "$dir/$model"; then
  temp=$(/usr/bin/mktemp "$dir/.whisper.XXXXXXXX")
  trap '/bin/rm -f "$temp"' EXIT
  /usr/bin/curl --fail --location --retry 2 "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$model" -o "$temp"
  valid "$temp" || { print -u2 'The language model checksum did not match.'; exit 1; }
  /bin/mv -f "$temp" "$dir/$model"
fi
print 'Multilingual on-device voice recognition is ready.'
