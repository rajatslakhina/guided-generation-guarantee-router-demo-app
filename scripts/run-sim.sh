#!/bin/bash
# Builds the demo, runs every scenario (and one follow-up that routes the same scenario a second
# time, through the same RouterModel.run() the Route request button calls) on a fresh simulator,
# captures one screenshot per launch, and deletes the simulator.
#
# usage: scripts/run-sim.sh <demo dir> <out dir>
# Environment (optional):
#   DEVICE_TYPE  simulator device type identifier, from `xcrun simctl list devicetypes`
#                (default: com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro)
#   RUNTIME      simulator runtime identifier, from `xcrun simctl list runtimes`
#                (default: com.apple.CoreSimulator.SimRuntime.iOS-27-3)
#   LIB_DIR      the library checkout, only used to name its commit when the project points at a
#                local package            (default: ../guided-generation-guarantee-router next to the demo)
# Note: it deletes and recreates `build/` in the demo directory.
set -euo pipefail
# The commit a tag points at: the peeled line for an annotated tag, the tag line for a lightweight one.
tag_commit() {
  git ls-remote "$1" "refs/tags/$2" "refs/tags/$2^{}" | awk -v t="refs/tags/$2" '$2==t"^{}"{p=$1} $2==t{l=$1} END{print (p!="" ? p : l)}'
}
[ $# -eq 2 ] || { echo "usage: $0 <demo dir> <out dir>"; exit 2; }
DEMO="$1"
# Absolute, so the paths still work after the `cd` below.
OUT=$(mkdir -p "$2" && cd "$2" && pwd)
echo "command: $0 $*"
cd "$DEMO"
echo "demo commit: $(git rev-parse HEAD)"; git status --short
if grep -q XCRemoteSwiftPackageReference Demo.xcodeproj/project.pbxproj; then MODE=remote; else MODE=local; fi
echo "package mode: $MODE"
if [ "$MODE" = local ]; then
  LIB_DIR="${LIB_DIR:-$(cd .. && pwd)/guided-generation-guarantee-router}"
  echo "library commit (local checkout $LIB_DIR): $(git -C "$LIB_DIR" rev-parse HEAD)"; git -C "$LIB_DIR" status --short
fi
grep -n "XCRemoteSwiftPackageReference\|XCLocalSwiftPackageReference\|kind = \|version = \|repositoryURL\|relativePath" Demo.xcodeproj/project.pbxproj | head -8
date -u
xcodebuild -version
DEVICE_TYPE="${DEVICE_TYPE:-com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro}"
RUNTIME="${RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-27-3}"
UDID=$(xcrun simctl create "GR-Demo-$$" "$DEVICE_TYPE" "$RUNTIME")
echo "simulator: $UDID"
cleanup() { xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true; xcrun simctl delete "$UDID" && echo "simulator deleted: $UDID"; }
trap cleanup EXIT
rm -rf build
# In remote mode, build exactly the committed pin (as CI does): fail rather than re-resolve.
LOCK=()
if [ "$MODE" = remote ]; then LOCK=(-onlyUsePackageVersionsFromResolvedFile -disableAutomaticPackageResolution); fi
xcodebuild -project Demo.xcodeproj -scheme Demo -destination "id=$UDID" -derivedDataPath build ${LOCK[@]+"${LOCK[@]}"} CODE_SIGNING_ALLOWED=NO build > "$OUT/xcodebuild.log" 2>&1 \
  || { tail -40 "$OUT/xcodebuild.log"; echo "FAIL: build, see $OUT/xcodebuild.log"; exit 1; }
grep -E "\*\* BUILD (SUCCEEDED|FAILED) \*\*" "$OUT/xcodebuild.log"
if [ "$MODE" = remote ]; then
  # Name the library code this build really used: the resolved pin, and the tag on GitHub.
  RESOLVED=Demo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
  python3 -c 'import json,sys; [print("resolved:", p["identity"], p["location"], p["state"]) for p in json.load(open(sys.argv[1]))["pins"]]' "$RESOLVED"
  VERSION=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["pins"][0]["state"]["version"])' "$RESOLVED")
  REVISION=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["pins"][0]["state"]["revision"])' "$RESOLVED")
  TAG_COMMIT=$(tag_commit https://github.com/rajatslakhina/guided-generation-guarantee-router.git "v$VERSION")
  echo "tag v$VERSION on GitHub points at: $TAG_COMMIT"
  [ "$TAG_COMMIT" = "$REVISION" ] || { echo "FAIL: the tag does not point at the resolved revision $REVISION"; exit 1; }
  echo "git status after the build (empty = the committed pin was not rewritten):"; git status --short
fi
grep -E "GuaranteeRouter|guided-generation" "$OUT/xcodebuild.log" | grep -iE "resolv|checkout|\.git|local" | head -3 || true
APP=$(find build/Build/Products -name Demo.app -maxdepth 3 | head -1)
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" -b > /dev/null
xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4 || true
xcrun simctl install "$UDID" "$APP"
BUNDLE=com.rajatslakhina.GuaranteeRouterDemo
for RUN in clean schemaMiss bedrock400 fenced invariant privacy budget "schemaMiss -repeat"; do
  # shellcheck disable=SC2086
  set -- $RUN
  SCENARIO="$1"; shift
  NAME=$(echo "$RUN" | tr -d ' -' )
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  DATA=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
  rm -f "$DATA/Documents/scenario-done.txt"
  PID=$(xcrun simctl launch "$UDID" "$BUNDLE" -scenario "$SCENARIO" "$@" | awk '{print $NF}')
  for _ in $(seq 1 120); do
    [ -f "$DATA/Documents/scenario-done.txt" ] && break
    sleep 1
  done
  if [ ! -f "$DATA/Documents/scenario-done.txt" ]; then echo "FAIL: $SCENARIO did not finish"; exit 1; fi
  sleep 2
  # grep -c reads all input (grep -q would close the pipe early and fail the pipeline).
  if [ "$(xcrun simctl spawn "$UDID" launchctl list | grep -c "$BUNDLE")" -gt 0 ]; then ALIVE=alive; else ALIVE=DEAD; fi
  echo "== $RUN (pid $PID, $ALIVE)"
  cat "$DATA/Documents/scenario-done.txt"
  [ "$ALIVE" = alive ] || exit 1
  xcrun simctl io "$UDID" screenshot "$OUT/$NAME.png" > /dev/null 2>&1
  md5 -q "$OUT/$NAME.png" | sed "s/^/md5 $NAME.png /"
done
echo "all scenarios finished"
