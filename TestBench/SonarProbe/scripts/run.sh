#!/bin/zsh
# Start a guided SonarProbe run on the iPhone over Wi-Fi, or pull saved runs.
#
#   scripts/run.sh start table -toneL 19000 -toneR 19500 -label try1 [-sweep 1] [-mic Front] [-levelDB -20] [-audible 1]
#   scripts/run.sh pull            # copies Documents/runs from the phone into ./runs
#   scripts/run.sh install         # build + install the current code
set -e
DEVICE=${SONAR_DEVICE:?set SONAR_DEVICE to your iPhone id (xcrun devicectl list devices)}
BUNDLE=com.keithahern.sonarprobe
ROOT=${0:A:h:h}
DERIVED=${SONAR_DERIVED:-$ROOT/build}

case "$1" in
  start)
    script=${2:-table}; shift 2 2>/dev/null || shift $#
    xcrun devicectl device process launch --device $DEVICE --terminate-existing $BUNDLE -- -guided $script "$@"
    ;;
  pull)
    mkdir -p $ROOT/runs
    xcrun devicectl device copy from --device $DEVICE --domain-type appDataContainer \
      --domain-identifier $BUNDLE --source Documents/runs --destination $ROOT/runs
    ls -1 $ROOT/runs
    ;;
  install)
    (cd $ROOT && xcodegen generate)
    xcodebuild -project $ROOT/SonarProbe.xcodeproj -scheme SonarProbe \
      -destination "id=$DEVICE" -derivedDataPath $DERIVED -allowProvisioningUpdates build | grep -E "error:|BUILD"
    xcrun devicectl device install app --device $DEVICE $DERIVED/Build/Products/Debug-iphoneos/SonarProbe.app
    ;;
  *)
    sed -n '2,7p' $0; exit 1 ;;
esac
