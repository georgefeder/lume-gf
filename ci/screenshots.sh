#!/bin/sh
# Screenshots of Lume GF's look, for review before TestFlight: builds Lume with our changes for the iPhone and Apple
# TV simulators with the demo switched in (-D GF_DEMO: made-up channels; never in a TestFlight build), starts it in
# each state and saves PNGs. Uses our patched Swift packages when GF_SPM is set (apply-dep-patches.sh).
# Usage: sh screenshots.sh <Lume checkout dir> <output dir>
set -eu
LUME="${1:?usage: screenshots.sh LUME_DIR OUT_DIR}"; OUT="${2:?usage: screenshots.sh LUME_DIR OUT_DIR}"
CI=$(cd "$(dirname "$0")" && pwd); LUME=$(cd "$LUME" && pwd); mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
DD="${GF_DERIVED_DATA:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}/gf-derived}"; WAIT="${GF_SHOT_WAIT:-15}"
SETTLE="${GF_BOOT_SETTLE:-120}"; FILM="${GF_FILM_SECONDS:-9}"; REC_GRACE="${GF_REC_GRACE:-20}"
REC_PAUSE="${GF_REC_PAUSE:-5}"; REBOOT_SETTLE="${GF_REBOOT_SETTLE:-45}"; BOOT_LIMIT="${GF_BOOT_LIMIT:-600}"
LOGS="$OUT/logs"; mkdir -p "$LOGS"; DIED=0; FLASHED=0; NOFILM=0; NOPIC=0  # the app's own output, kept with the pictures
SHOT_DISPLAYS=""  # "<id>:<name> ..." while shooting a simulator with more than one display
# Apple's public HLS test stream (bipbop), for the shots that need a playing picture
TEST_STREAM="https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_4x3/bipbop_4x3_variant.m3u8"
# the same in 16:9, as the channels are, for the half folded player: a 4:3 picture fills the upper half, so it cannot
# show whether the picture sits in its middle
WIDE_STREAM="https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_16x9/bipbop_16x9_variant.m3u8"
SPMARGS=""
[ -n "${GF_SPM:-}" ] && SPMARGS="-clonedSourcePackagesDirPath $GF_SPM -disableAutomaticPackageResolution"

build() {  # $1 = simulator id, $2 = products folder; prints the built .app
  # shellcheck disable=SC2086
  xcodebuild build -project "$LUME/Lume.xcodeproj" -scheme Lume -configuration Debug -destination "id=$1" \
    -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO 'OTHER_SWIFT_FLAGS=$(inherited) -D GF_DEMO -D GF_FOLD_API' $SPMARGS -quiet >&2
  find "$DD/Build/Products/Debug-$2" -maxdepth 1 -name '*.app' | head -1
}

booted() {  # $1 = simulator id: waits until it has started, BOOT_LIMIT seconds at most (macOS has no timeout command)
  # it takes three to five minutes; once it hung for an hour, half the job's time (run 52237465184, second try)
  perl -e 'alarm shift; exec @ARGV or exit 127' "$BOOT_LIMIT" xcrun simctl bootstatus "$1" -b >/dev/null
}

start() {  # $1 = simulator id, $2 = app; prints the bundle id
  # a second boot when the first one goes down: Xcode 27.1's simulator was "Shutdown" by install time (run 39984530532)
  for TRY in 1 2; do
    xcrun simctl boot "$1" >/dev/null 2>&1 || true
    booted "$1" && xcrun simctl install "$1" "$2" && break
    [ "$TRY" = 1 ] || return 1
    echo "screenshots: the simulator went down or hung while starting; booting it again" >&2
    xcrun simctl shutdown "$1" >/dev/null 2>&1 || true
  done
  plutil -extract CFBundleIdentifier raw -o - "$2/Info.plist"
}

picture() {  # $1 = simulator id, $2 = file, rest = simctl options; three tries, then on with the next picture
  # simctl's screenshot itself failed whole runs: "Timeout waiting for screen surfaces", SimError 405 (run 40088243506)
  # once one never came, one try each: a simulator that went down would otherwise add half a minute a picture
  PSIM="$1"; PFILE="$2"; shift 2; PTRIES="1 2 3"; [ "$NOPIC" -eq 0 ] || PTRIES="1"
  for PTRY in $PTRIES; do
    xcrun simctl io "$PSIM" screenshot "$@" "$PFILE" >/dev/null 2>"$LOGS/picture.err" && return 0
    [ "$PTRIES" = "1" ] || sleep 10
  done
  echo "screenshots: $(basename "$PFILE"): no picture after three tries: $(tail -n 1 "$LOGS/picture.err")"; NOPIC=1
  return 1
}

shoot() {  # $1 = simulator id, $2 = bundle id, $3 = file name, rest = launch arguments
  SIM="$1"; BID="$2"; NAME="$3"; shift 3
  xcrun simctl terminate "$SIM" "$BID" >/dev/null 2>&1 || true
  # -ui-testing: Lume keeps iCloud off (an unsigned build crashes on it at launch), as Lume's own UI tests do
  SIMCTL_CHILD_TZ=Europe/London xcrun simctl launch --stdout="$LOGS/$NAME.out" --stderr="$LOGS/$NAME.err" \
    "$SIM" "$BID" -ui-testing "$@" >/dev/null
  sleep "$WAIT"
  if [ -n "$SHOT_DISPLAYS" ]; then  # a simulator with two displays (the iPhone Duo): one picture each
    for D in $SHOT_DISPLAYS; do
      picture "$SIM" "$OUT/$NAME-${D#*:}.png" --display="${D%%:*}" || true
    done
  else
    picture "$SIM" "$OUT/$NAME.png" || true
  fi
  # a picture of the home screen is no picture of Lume: say so, with the app's last words
  if xcrun simctl spawn "$SIM" launchctl list 2>/dev/null | grep -q "UIKitApplication:$BID"; then
    echo "screenshots: $NAME.png"
  else
    echo "screenshots: $NAME: the app was not running"; DIED=1
    tail -n 25 "$LOGS/$NAME.err" "$LOGS/$NAME.out" 2>/dev/null | sed 's/^/   /'
  fi
}

later() {  # $1 = simulator id, $2 = name: the same screen pictured again GF_LATER seconds on, the app not relaunched
  sleep "${GF_LATER:-3}"
  if [ -n "$SHOT_DISPLAYS" ]; then
    for D in $SHOT_DISPLAYS; do picture "$1" "$OUT/$2-later-${D#*:}.png" --display="${D%%:*}" || true; done
  else
    picture "$1" "$OUT/$2-later.png" || true
  fi
}

fresh() {  # $1 = simulator id: restarted, in the look it was in (the app stays installed)
  LOOK_WAS=$(xcrun simctl ui "$1" appearance 2>/dev/null || true)
  for BTRY in 1 2; do
    xcrun simctl shutdown "$1" >/dev/null 2>&1 || true
    xcrun simctl boot "$1" >/dev/null 2>&1 || true
    booted "$1" 2>/dev/null && break
    [ "$BTRY" = 1 ] || echo "screenshots: the simulator did not come back after a restart"
  done
  case "$LOOK_WAS" in dark | light) xcrun simctl ui "$1" appearance "$LOOK_WAS" >/dev/null 2>&1 || true ;; esac
  sleep "$REBOOT_SETTLE"
}

film() {  # $1 = simulator id, $2 = bundle id, $3 = name, rest = launch arguments; films the screen, keeps frames
  SIM="$1"; BID="$2"; NAME="$3"; shift 3
  for TRY in 1 2 3; do
    # the recorder right after the last one gave empty films (Lume 2.3 runs 37217369514, 37221326443): a pause first
    sleep "$REC_PAUSE"
    xcrun simctl terminate "$SIM" "$BID" >/dev/null 2>&1 || true
    SIMCTL_CHILD_TZ=Europe/London xcrun simctl launch --stdout="$LOGS/$NAME.out" --stderr="$LOGS/$NAME.err" \
      "$SIM" "$BID" -ui-testing "$@" >/dev/null
    xcrun simctl io "$SIM" recordVideo --codec=h264 --force "$LOGS/$NAME.mp4" >/dev/null 2>"$LOGS/$NAME.rec.txt" &
    REC=$!
    sleep "$FILM"
    kill -INT "$REC" 2>/dev/null || true
    # the simulator's recorder sometimes never finishes its file (an empty .mp4, and the job held until its time
    # limit): it gets REC_GRACE seconds, then is stopped, and the film is taken once more
    i=0
    while kill -0 "$REC" 2>/dev/null && [ "$i" -lt "$REC_GRACE" ]; do sleep 1; i=$((i + 1)); done
    kill -KILL "$REC" 2>/dev/null || true
    wait "$REC" 2>/dev/null || true
    [ -s "$LOGS/$NAME.mp4" ] && break
    WHY=$(tail -n 1 "$LOGS/$NAME.rec.txt" 2>/dev/null)
    echo "screenshots: film-$NAME: the simulator's recorder gave no film (try $TRY): $WHY"
    # a recorder stopped that way leaves its recording open in the simulator, which then refuses every later one ("A
    # recording is already in progress": all six tries of run 52237465184): only a restart ends it, so the next take,
    # of this film or the next, starts in a fresh simulator
    fresh "$SIM"
  done
  if [ ! -s "$LOGS/$NAME.mp4" ]; then
    echo "screenshots: no film of $NAME"; NOFILM=1; return 0
  fi
  # every 1/15 s a small frame and its brightness (luma.csv): a flash shows as a dip
  if swift "$CI/video-frames.swift" "$LOGS/$NAME.mp4" "$OUT/film-$NAME" 15 >&2; then
    echo "screenshots: film-$NAME"
    python3 "$CI/film-check.py" "$OUT/film-$NAME" || FLASHED=1
  else
    echo "screenshots: film-$NAME: no frames"
  fi
}

new_tv() {  # an Apple TV simulator on the newest tvOS runtime this Xcode's SDK covers; prints its id
  RT=$(xcrun simctl list runtimes --json | MAX="$(xcrun --sdk appletvsimulator --show-sdk-version 2>/dev/null || echo 999)" \
    python3 -c 'import json, os, re, sys
v = lambda s: [int(n) for n in re.findall(r"\d+", s)]
r = [x for x in json.load(sys.stdin)["runtimes"] if x.get("platform") == "tvOS" and x.get("isAvailable")
     and v(x.get("version", "0")) <= (v(os.environ["MAX"]) or [999])]
print(max(r, key=lambda x: v(x["version"]))["identifier"] if r else "")')
  [ -n "$RT" ] || return 1
  xcrun simctl create "GF Apple TV" "com.apple.CoreSimulator.SimDeviceType.Apple-TV-4K-3rd-generation-4K" "$RT"
}

# what this Xcode offers for the iPhone Duo (log only, for its own screenshots later)
echo "screenshots: iPhone Duo simulator types: $(xcrun simctl list devicetypes 2>/dev/null | grep -i duo | tr '\n' ' ')"
new_duo() {  # an iPhone Duo simulator (Xcode 27.1 on) on the newest iOS runtime this Xcode's SDK covers; prints its id
  xcrun simctl list devicetypes 2>/dev/null | grep -q "SimDeviceType.iPhone-Duo" || return 1
  RT=$(xcrun simctl list runtimes --json | MAX="$(xcrun --sdk iphonesimulator --show-sdk-version 2>/dev/null || echo 999)" \
    python3 -c 'import json, os, re, sys
v = lambda s: [int(n) for n in re.findall(r"\d+", s)]
r = [x for x in json.load(sys.stdin)["runtimes"] if x.get("platform") == "iOS" and x.get("isAvailable")
     and v(x.get("version", "0")) <= (v(os.environ["MAX"]) or [999])]
print(max(r, key=lambda x: v(x["version"]))["identifier"] if r else "")')
  [ -n "$RT" ] || return 1
  xcrun simctl create "GF iPhone Duo" "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo" "$RT"
}
duo_displays() {  # $1 = simulator id; "<id>:inner <id>:outer", from the list simctl gives when asked without one
  for PROBE in 1 2 3; do  # the same screenshot command, so the same "Timeout waiting for screen surfaces" can hit it
    FOUND=$(xcrun simctl io "$1" screenshot "$LOGS/duo-probe.png" 2>&1 | python3 -c 'import re, sys
d = sorted(((int(w) * int(h), i) for i, w, h in re.findall(r"--display=(\d+)\s.*?\b(\d+)x(\d+)\b", sys.stdin.read())),
           reverse=True)
print(" ".join(f"{i}:{n}" for (_, i), n in zip(d, ["inner", "outer"])))' || true)
    [ -z "$FOUND" ] || { echo "$FOUND"; return 0; }
    sleep 10
  done
}

IOS=$(sh "$CI/pick-simulator.sh" iOS)
APP=$(build "$IOS" iphonesimulator); BID=$(start "$IOS" "$APP")
# CarPlay's scene as built (patch 0057; Xcode's generated manifest replaced it until patch 0058, build 133 crashed on HomeView)
[ "$(plutil -extract UIApplicationSceneManifest.UISceneConfigurations.CPTemplateApplicationSceneSessionRoleApplication.0.UISceneDelegateClassName raw -o - "$APP/Info.plist" 2>/dev/null)" = "Lume.GFCarPlaySceneDelegate" ] \
  || { echo "screenshots: the built app has no CarPlay scene (Lume.GFCarPlaySceneDelegate) in its scene manifest" >&2; exit 1; }
# a freshly booted iPhone shows first-boot notices (the Apple Intelligence banner covered a picture once)
echo "screenshots: letting the iPhone settle ($SETTLE s)"; sleep "$SETTLE"
for LOOK in dark light; do
  xcrun simctl ui "$IOS" appearance "$LOOK"
  shoot "$IOS" "$BID" "iphone-guide-$LOOK" -GFDemo guide
  shoot "$IOS" "$BID" "iphone-list-$LOOK" -GFDemo list
done
xcrun simctl ui "$IOS" appearance dark
shoot "$IOS" "$BID" iphone-guide-few-dark -GFDemo guide -GFDemoChannels 3
# Lume's Home, Movies and Series over made-up films and series (posters level at the top; Home's rows)
shoot "$IOS" "$BID" iphone-home-dark -GFDemo home
# Home's rows below the first screen are never drawn (Lume builds them as they scroll in): Recently Watched and
# Favorites switched off in Lume's own Home settings bring the recently added rows to the top
shoot "$IOS" "$BID" iphone-home-added-dark -GFDemo home -home.disabledSections.v1 favorites,recentlyWatched
# Home's Coming Up row: three programmes followed (GFFollowStore; Georgs, 4 Nov: Shark Tank on ABC)
shoot "$IOS" "$BID" iphone-home-follow-dark -GFDemo home -GFDemoFollow 1
shoot "$IOS" "$BID" iphone-movies-dark -GFDemo movies
shoot "$IOS" "$BID" iphone-series-dark -GFDemo series
# the continue banner over Home (another device played BBC One three minutes ago): above the tab bar, as wide as it
shoot "$IOS" "$BID" iphone-banner-dark -GFDemo banner
# search (GFSmartSearch): "All" ranked, a category on top; a Latvian word with a time word; a typo
shoot "$IOS" "$BID" iphone-search-sport-dark -GFDemo search -GFDemoQuery sport
shoot "$IOS" "$BID" iphone-search-futbols-dark -GFDemo search -GFDemoQuery "futbols šovakar"
shoot "$IOS" "$BID" iphone-search-typo-dark -GFDemo search -GFDemoQuery duen
# a channel opened in light mode, filmed (Georgs saw the screen flash dark): system light, then Lume's own Light setting
xcrun simctl ui "$IOS" appearance light
film "$IOS" "$BID" iphone-open-light -GFDemo list -GFDemoMoves play
film "$IOS" "$BID" iphone-open-lightsetting -GFDemo list -GFDemoMoves play -app.appearance light
xcrun simctl ui "$IOS" appearance dark
# the player's level pill (GFLevelSwipes, Georgs 3 Nov): what a swipe on the right half shows, the volume at 62 %
# (after the films: a playing channel may turn the iPhone sideways)
shoot "$IOS" "$BID" iphone-player-level-dark -GFDemo list -GFDemoMoves play,level -GFDemoStream "$TEST_STREAM"
shoot "$IOS" "$BID" iphone-guide-landscape-dark -GFDemo guide -GFDemoMoves landscape  # last: the iPhone stays sideways
xcrun simctl shutdown "$IOS" >/dev/null 2>&1 || true

# the iPhone Duo (Georgs' since 23 Oct; the iOS 27.1 SDK fills its inner display), in the pose it starts in: no
# command folds or unfolds the simulator
if DUO=$(new_duo) && [ -n "$DUO" ]; then
  DBID=$(start "$DUO" "$APP")
  echo "screenshots: letting the iPhone Duo settle ($SETTLE s)"; sleep "$SETTLE"
  xcrun simctl ui "$DUO" appearance dark
  SHOT_DISPLAYS=$(duo_displays "$DUO"); echo "screenshots: iPhone Duo displays: ${SHOT_DISPLAYS:-one}"
  # it boots folded and Xcode 27.1's simctl has nothing to unfold it (help, ui and io enumerate checked, run
  # 39978237971): the inner display pictures stay black until it does
  shoot "$DUO" "$DBID" duo-guide-dark -GFDemo guide
  shoot "$DUO" "$DBID" duo-list-dark -GFDemo list
  shoot "$DUO" "$DBID" duo-home-dark -GFDemo home
  # the continue banner above the tab bar on both screens (Georgs, 3 Nov: it sat wrong on every device)
  shoot "$DUO" "$DBID" duo-banner -GFDemo banner
  # the player upright, unfolded: on the front screen the controls take the whole width beside the column iOS keeps
  # down its side for the clock and the camera, as the picture does (Georgs, 31 Oct), and no guide below (29 Dec)
  shoot "$DUO" "$DBID" duo-player-upright -GFDemo list -GFDemoMoves play -GFDemoStream "$TEST_STREAM"
  # a channel that never starts (the demo's made-up address): the spinner centred, a close button to leave by
  # (Georgs, 1 Nov: "while its loading the screen is inactive")
  shoot "$DUO" "$DBID" duo-player-loading -GFDemo list -GFDemoMoves play
  # the level pill on the front screen: centred beside the side column, clear of the camera
  shoot "$DUO" "$DBID" duo-player-level -GFDemo list -GFDemoMoves play,level -GFDemoStream "$TEST_STREAM"
  # stood up half folded (a pretend fold: nothing folds the simulator): the picture above, the controls below over its
  # reflection; Apple's public test stream plays, the demo's made-up channels never do. Leaning back a little, then
  # opened further: the reflection is shorter
  shoot "$DUO" "$DBID" duo-player-folded -GFDemo list -GFDemoMoves play -GFDemoFold 1 -GFDemoHinge 95 \
    -GFDemoStream "$WIDE_STREAM"
  # a few seconds on: the glow below the fold follows the playing picture
  later "$DUO" duo-player-folded
  shoot "$DUO" "$DBID" duo-player-opened -GFDemo list -GFDemoMoves play -GFDemoFold 1 -GFDemoHinge 125 \
    -GFDemoStream "$WIDE_STREAM"
  # and with Apple's player, which has no split of its own (KSPlayer falling back to it): whole, above the fold
  shoot "$DUO" "$DBID" duo-player-folded-avplayer -GFDemo list -GFDemoMoves play -GFDemoFold 1 -GFDemoHinge 95 \
    -player.enginePriority avPlayer -GFDemoStream "$WIDE_STREAM"
  SHOT_DISPLAYS=""
  xcrun simctl shutdown "$DUO" >/dev/null 2>&1 || true
else
  echo "screenshots: no iPhone Duo simulator in this Xcode"
fi

TV=$(sh "$CI/pick-simulator.sh" tvOS 2>/dev/null) || TV=$(new_tv) \
  || { xcodebuild -downloadPlatform tvOS >&2; TV=$(new_tv); }
APP=$(build "$TV" appletvsimulator); BID=$(start "$TV" "$APP")
xcrun simctl ui "$TV" appearance dark >/dev/null 2>&1 || true
shoot "$TV" "$BID" tv-guide-channel -GFDemo guide
shoot "$TV" "$BID" tv-guide-programme -GFDemo guide -GFDemoMoves right
shoot "$TV" "$BID" tv-guide-bottom -GFDemo guide -GFDemoMoves down,down,down,down,down,down,down,down,down,down,down,right
# the second channel's six-hour programme after "No Programme", focused (Georgs' photo of build 9)
shoot "$TV" "$BID" tv-guide-long -GFDemo guide -GFDemoMoves right,down
shoot "$TV" "$BID" tv-home -GFDemo home
shoot "$TV" "$BID" tv-home-added -GFDemo home -home.disabledSections.v1 favorites,recentlyWatched
shoot "$TV" "$BID" tv-home-follow -GFDemo home -GFDemoFollow 1  # the Coming Up row, three programmes followed
shoot "$TV" "$BID" tv-movies -GFDemo movies
shoot "$TV" "$BID" tv-banner -GFDemo banner  # top right on the safe area and Home's margin, never focusable
shoot "$TV" "$BID" tv-list -GFDemo list
shoot "$TV" "$BID" tv-search-sport -GFDemo search -GFDemoQuery sport
[ "$DIED" -eq 0 ] || python3 "$CI/crash-summary.py" 3 || true
echo "screenshots: done"
# the dark flash Georgs saw on opening a channel must not come back
[ "$FLASHED" -eq 0 ] || { echo "screenshots: the screen flashed when a channel opened (see film-*/luma.csv)"; exit 1; }
[ "$NOPIC" -eq 0 ] || { echo "screenshots: the simulator gave no picture three times running (see above)"; exit 1; }
# a film the recorder never gave twice is a flash check not done
[ "$NOFILM" -eq 0 ] || { echo "screenshots: the simulator's recorder gave no film twice running (see above)"; exit 1; }
