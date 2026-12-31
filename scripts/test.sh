#!/bin/bash
# Usage: scripts/test.sh [serial ...]
# Unit tests always run. Device tests run on the given devices, in parallel.
# With DAPPLEGRIM_TEST_MTP=<serial>, a phone with File transfer and USB debugging on is also tested without adb and compared.
# DAPPLEGRIM_TEST_CRASH=<package> opens that app on the device and makes it crash, to test copying its logs and crash.
# DAPPLEGRIM_TEST_BIG=1 adds a file over 4 GB, which takes about five minutes.
set -uo pipefail
cd "$(dirname "$0")/.."
swift build --build-tests 2>&1 | grep -E 'error|warning: [^u'"'"']' | cut -c1-300
[ "${PIPESTATUS[0]}" = 0 ] || { echo "build failed"; exit 1; }
bin=$(swift build --show-bin-path)
logs=$(mktemp -d); trap 'rm -rf "$logs"' EXIT
D=DapplegrimCoreTests.DeviceTests
big=$D/testProgressAndCancelLeaveNothingBehind
small=$D/testLineBreakInNameIsLeftOut,$D/testAwkwardNamesRoundTrip,$D/testFolderRoundTrip,$D/testReplaceAndConflict,$D/testRenameAndDelete,$D/testMoveBetweenFolders,$D/testMoveToAnotherStorage,$D/testListingMissingFolderFails,$D/testScreenshot,$D/testAppsAndTheirFiles,$D/testLogsAndLastCrash,$D/testEmptyFolderAndRecentFiles,$D/testPrivateStorage
thumbs=$D/testThumbnails
pids=()
mtp=${DAPPLEGRIM_TEST_MTP:-}; unset DAPPLEGRIM_TEST_MTP
run() { DAPPLEGRIM_TEST_SERIAL=$2 xcrun xctest -XCTest "$3" "$bin/${3%%.*}.xctest" >"$logs/$1" 2>&1 & pids+=($!); }
run unit "" DapplegrimCoreTests.ParseTests,DapplegrimCoreTests.ArrangementTests,DapplegrimCoreTests.PlatformToolsTests,DapplegrimCoreTests.USBPhoneTests,DapplegrimCoreTests.StorageSpaceTests,DapplegrimCoreTests.MirrorTests,DapplegrimCoreTests.MTPTests
run plan "" DapplegrimTests.UploadPlanTests,DapplegrimTests.UnlistedPhoneTests,DapplegrimTests.QuitPromptTests,DapplegrimTests.OldNameTests,DapplegrimTests.PhoneWithoutDebuggingTests,DapplegrimTests.SharingPhoneTests,DapplegrimTests.RunningHorseTests,DapplegrimTests.SwitchingTests,DapplegrimTests.PictureCacheTests,DapplegrimTests.TripTests,DapplegrimTests.UpdateCheckTests,DapplegrimTests.PhoneToolsTests
if [ $# -gt 0 ]; then run small "$1" "$small"; run big "${2:-$1}" "$big"; run thumbs "$1" "$thumbs"; A=DapplegrimTests.AppModelTests; run app "${2:-$1}" $A/testUploadBrowseDragOutAndShutDown; run views "$1" $A/testViewsSortGroupAndLoadThumbnails,$A/testRemovesPartialsLeftByAnUnpluggedPhone,$A/testRetryAfterFailure,$A/testScreenshotIsCopiedAndCanBeSaved; run large "$1" $A/testLargeFolder; fi
[ -z "$mtp" ] || DAPPLEGRIM_TEST_MTP=$mtp run mtp "" DapplegrimCoreTests.MTPDeviceTests,DapplegrimCoreTests.MTPWriteTests
status=0; for p in "${pids[@]}"; do wait "$p" || status=1; done
cat "$logs"/* | grep -E "error:|Test Case.*(passed|failed|skipped)|skipped:|LARGE FOLDER"
[ $status = 0 ] && echo "ALL PASSED" || echo "FAILED"
exit $status
