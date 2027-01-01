#!/bin/bash
# macOS / Xcode. Only synthetic test inputs. The opt-in live parity and window
# checks are deliberately separate. See doc/acceptance/live-data.md for scope.
set -euo pipefail
cd "$(dirname "$0")/../.."
config=${1:-release}
case "$config" in
    release|debug) ;;
    *) echo "Usage: /bin/bash Tests/Integration/scoped-macos.sh [debug|release]" >&2; exit 64 ;;
esac
[[ $# -le 1 && "$(uname -s)" == Darwin && -x /usr/bin/sandbox-exec ]] || {
    echo "This test profile requires macOS, Xcode and sandbox-exec." >&2
    exit 1
}
export GIT_ALLOW_PROTOCOL=file
unset SWEEPPKG_LOCAL_PARITY
dev=$(xcode-select -p)
runner=$(xcrun --find xctest)
platform="$dev/Platforms/MacOSX.platform/Developer"
[[ -d "$platform/Library/Frameworks" && -x "$runner" ]]
common=(--disable-automatic-resolution -j 4 -Xswiftc -warnings-as-errors)
test_home=$(mktemp -d "${TMPDIR:-/tmp}/sweeppkg-scoped.XXXXXX")
trap 'rm -rf -- "$test_home"' EXIT

# SwiftPM itself must apply its own build sandbox. Run the already compiled
# Core and Mac bundles directly with additional restrictions on the test host.
profile='(version 1)
(allow default)
(deny network-outbound (remote ip "*:*"))
(deny file-read* (subpath "/opt/homebrew") (subpath "/usr/local/bin") (subpath "/usr/local/lib/node_modules") (subpath "/usr/local/Cellar") (subpath "/usr/local/Caskroom") (subpath "/opt/local/bin") (subpath "/usr/pkg/bin") (literal "/usr/bin/gem"))
(deny process-exec (subpath "/opt/homebrew") (subpath "/usr/local/bin") (subpath "/opt/local/bin") (subpath "/usr/pkg/bin") (literal "/usr/bin/gem"))
(deny process-exec (literal "/usr/sbin/diskutil") (literal "/usr/sbin/lsof") (literal "/bin/ps") (literal "/usr/bin/top"))'
run_bundle() {
    [[ -d "$1" ]]
    /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin GIT_ALLOW_PROTOCOL=file \
        SWEEPPKG_SCOPED_TESTS=1 HOME="$test_home" CFFIXED_USER_HOME="$test_home" \
        LC_ALL=en_US.UTF-8 DEVELOPER_DIR="$dev" DYLD_LIBRARY_PATH="$platform/usr/lib" \
        DYLD_FRAMEWORK_PATH="$platform/Library/Frameworks" \
        /usr/bin/sandbox-exec -p "$profile" "$runner" "$1"
}

# A targeted test compiles the complete bundles with @testable support.
swift test "${common[@]}" -c "$config" --filter 'Local(Scope|Inventory)Tests'
run_bundle "$PWD/.build/$config/SweepPkgCoreTests.xctest"

# CLIFixture already sandboxes executable discovery. Avoid nested sandbox-exec.
# The scoped fixture combines network, tool and system-probe rules. These legacy
# tests require host integrations or different evidence from scoped observation.
exclude='testMemoryOutputAndValidation|testCheckpointAndVerifyLiveOfflineAndStrict|testProjectRecoveryLiveAndOffline'
exclude+='|testProjectionMatchesBothCLIPathsUnderProtectionAndIncompleteEvidence|SystemCommandTests|TaskCommandTests'
SWEEPPKG_SCOPED_TESTS=1 swift test "${common[@]}" -c "$config" \
    --filter '^SweepPkgCLITests[.]' --skip "$exclude"

# GUI fixture parity always invokes the standalone CLI from this exact worktree.
swift build "${common[@]}" -c release --product sweep-pkg
swift test --package-path macOS --scratch-path .build/macOS "${common[@]}" -c "$config" --filter PackageBrowserTests
run_bundle "$PWD/.build/macOS/$config/SweepPkgMacTests.xctest"
/usr/bin/sandbox-exec -p "$profile" /bin/bash Tests/Integration/smoke.sh .build/release/sweep-pkg --scoped
