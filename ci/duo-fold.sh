#!/bin/sh
# Folds a booted iPhone Duo simulator for real (ci/hinge) with the demo's player open and keeps a picture and the
# app's own "tabletop" lines after every move.
# Usage: sh duo-fold.sh <simulator id> <bundle id> <output dir>
set -u
SIM="${1:?usage: duo-fold.sh SIM BUNDLE OUT}"; BID="${2:?usage: duo-fold.sh SIM BUNDLE OUT}"
OUT="${3:?usage: duo-fold.sh SIM BUNDLE OUT}"; CI=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$OUT/logs"; WAIT="${GF_SHOT_WAIT:-15}"; STILL="${GF_FOLD_WAIT:-6}"
TEST_STREAM="https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_4x3/bipbop_4x3_variant.m3u8"
hinge() { "$CI/hinge/hinge" -d "$SIM" "$@"; }
told() {  # what the app wrote since the last call
  NOW=$(wc -l < "$ERR" 2>/dev/null || echo 0)
  sed -n "$((SEEN + 1)),${NOW}p" "$ERR" | grep "GFDemo tabletop" | sed 's/^GFDemo tabletop:/     /'
  SEEN=$NOW
}
open_player() {  # $1 = case, rest = launch arguments
  CASE="$1"; shift; ERR="$OUT/logs/$CASE.err"; SEEN=0
  xcrun simctl terminate "$SIM" "$BID" >/dev/null 2>&1 || true
  SIMCTL_CHILD_TZ=Europe/London xcrun simctl launch --stdout="$OUT/logs/$CASE.out" --stderr="$ERR" \
    "$SIM" "$BID" -ui-testing -GFDemo list -GFDemoMoves play -GFDemoStream "$TEST_STREAM" "$@" >/dev/null
  sleep "$WAIT"
}
look() {  # $1 = step
  hinge screenshot "$OUT/$CASE-$1.png" >/dev/null || echo "   no picture"
  echo "== $CASE: $1 ($(hinge get 2>/dev/null) degrees, $(hinge orientation 2>/dev/null))"; told
}
move() {  # $1 = step, rest = hinge's command
  STEP="$1"; shift; hinge "$@" >/dev/null || echo "   hinge $* failed"
  sleep "$STILL"; look "$STEP"
}
ready() {  # $1 = orientation, $2 = angle
  hinge "$2" --wait || true; hinge orient "$1" || true; sleep 3
}

# upright and flat, then bent slowly into the L, straighter, back a little, flat again
ready landscape-left 180; open_player stands
look flat; move bent sweep 180 110 2; move tighter sweep 110 90 1; move opened sweep 90 130 1; move flat-again sweep 130 180 2
# the same with Rotate to Landscape on
ready landscape-left 180; open_player locked -player.rotateToLandscape YES
look flat; move bent sweep 180 110 2; move opened sweep 110 130 1
# opened sideways and flat, bent like a book, then stood up
ready portrait 180; open_player turned
look flat; move book sweep 180 110 2; move stood orient landscape-left
# the channel opened with the phone already standing half folded
ready landscape-left 110; open_player already
look bent
# from the front screen, opened straight into the L
ready landscape-left 0; open_player closed
look closed; move bent sweep 0 110 2
