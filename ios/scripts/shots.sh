#!/usr/bin/env bash
# Walks the app on a simulator and takes a picture at every stop.
#   ios/scripts/shots.sh <Skleyka.app> <out-dir>
set -uo pipefail
app=$1; out=$2; id=space.fuckmmw.skleyka
mkdir -p "$out" /tmp/demo
ffmpeg -v error -y -f lavfi -i testsrc2=s=1080x1920:r=30:d=6 -f lavfi -i sine=440:d=6 -c:v h264_videotoolbox -b:v 8M -pix_fmt yuv420p -c:a aac /tmp/demo/1.mp4 \
  || brew install ffmpeg >/dev/null 2>&1 && \
ffmpeg -v error -y -f lavfi -i testsrc2=s=1080x1920:r=30:d=6 -f lavfi -i sine=440:d=6 -c:v libx264 -pix_fmt yuv420p -c:a aac /tmp/demo/1.mp4
ffmpeg -v error -y -f lavfi -i mandelbrot=s=1280x720:r=30 -t 5 -c:v libx264 -pix_fmt yuv420p /tmp/demo/2.mp4
ffmpeg -v error -y -f lavfi -i "gradients=s=1200x1600:c0=orange:c1=purple" -frames:v 1 /tmp/demo/3.jpg
# MOV with a silent PCM track first and an audible stereo AAC alternative.
ffmpeg -v error -y -i /tmp/demo/1.mp4 -f lavfi -i anullsrc=r=48000:cl=stereo:d=6 \
  -map 0:v -map 1:a -map 0:a -c:v copy -c:a:0 pcm_s16le -c:a:1 aac -ac:a:1 2 /tmp/demo/1.mov \
  && rm /tmp/demo/1.mp4
ls -la /tmp/demo
device=$(xcrun simctl list devices available -j | python3 -c "
import json,sys
all=[d for r,l in sorted(json.load(sys.stdin)['devices'].items()) if 'iOS' in r for d in l if d['name'].startswith('iPhone')]
best=[d for d in all if d['name'].endswith('Pro')] or all
print(best[-1]['udid'])")
xcrun simctl boot "$device"; xcrun simctl bootstatus "$device" -b >/dev/null
# No lesson over the keyboard.
xcrun simctl spawn "$device" defaults write com.apple.keyboard.preferences DidShowContinuousPathIntroduction -bool true
xcrun simctl install "$device" "$app"
xcrun simctl launch --console-pty "$device" "$id" -demo /tmp/demo -AppleLanguages "(ru)" -AppleLocale ru_RU > "$out/console.txt" 2>&1 &
data=$(xcrun simctl get_app_container "$device" "$id" data)
last=""
for _ in $(seq 1 600); do
  now=$(cat "$data/Documents/demo.txt" 2>/dev/null)
  if [ -n "$now" ] && [ "$now" != "$last" ]; then
    last=$now; echo "$now"
    [ "$now" = done ] && break
    sleep 2
    xcrun simctl io "$device" screenshot "$out/$now.png" >/dev/null 2>&1
  fi
  sleep 0.4
done
cp "$data/Documents/log.txt" "$data/Documents/demo.mp4" "$out/" 2>/dev/null
cp ~/Library/Logs/DiagnosticReports/Skleyka* "$out/" 2>/dev/null
tail -40 "$out/console.txt"
[ "$last" = done ]
