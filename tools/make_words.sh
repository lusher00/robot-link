#!/usr/bin/env bash
# Make the Pi's spoken-word clips on the Mac with the system voice, as 16-bit
# 22.05 kHz mono WAV, into ./sounds/. Copy that folder to the Pi's robot-link
# sound dir (ROBOT_LINK_SOUND_DIR, default /usr/local/share/robot-link/sounds).
#
#   tools/make_words.sh                 default voice, default word list
#   tools/make_words.sh -v Samantha     pick a voice (say -v '?' lists them)
#   tools/make_words.sh -v Daniel cat dog "hello there"
#
# The clip name is the word with spaces as underscores: "hello there" ->
# hello_there.wav. follow.py plays <class>.wav on lock, so the class names
# matter; the rest is whatever you want available to {"op":"sound"}.
set -euo pipefail
VOICE=""
if [ "${1:-}" = "-v" ]; then VOICE="$2"; shift 2; fi
WORDS=("$@")
if [ ${#WORDS[@]} -eq 0 ]; then
  WORDS=(cat dog animal bird person hello "link up" "link down" armed disarmed "battery low" following stopped)
fi
DIR=$(cd "$(dirname "$0")/.." && pwd)/sounds
mkdir -p "$DIR"
for w in "${WORDS[@]}"; do
  name=$(echo "$w" | tr ' ' '_' | tr 'A-Z' 'a-z')
  tmp="$DIR/$name.aiff"
  # Lead-in and tail silence: the Pi's amp swallows the first few ms after
  # it wakes and aplay stops before the last ones drain, so a clip that ends
  # on the final phoneme comes out clipped. [[slnc N]] is say's own pause.
  text="[[slnc 150]] $w [[slnc 400]]"
  if [ -n "$VOICE" ]; then say -v "$VOICE" -o "$tmp" "$text"; else say -o "$tmp" "$text"; fi
  afconvert -f WAVE -d LEI16@22050 -c 1 "$tmp" "$DIR/$name.wav"
  rm -f "$tmp"
  echo "$DIR/$name.wav"
done
echo
echo "copy to the Pi:  scp $DIR/*.wav pi5-0:/tmp/ && ssh pi5-0 'sudo mkdir -p /usr/local/share/robot-link/sounds && sudo mv /tmp/*.wav /usr/local/share/robot-link/sounds/'"
