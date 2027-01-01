#!/usr/bin/env bash
set -euo pipefail

sweep_pkg=${1:-.build/release/sweep-pkg}
scope=${2:-}
if [[ -n "$scope" && "$scope" != --scoped ]]; then
    printf 'Usage: %s [binary] [--scoped]\n' "$0" >&2
    exit 64
fi
export SWEEPPKG_TEST_SCOPE="$scope"
if [[ ! -f "$sweep_pkg" || ! -x "$sweep_pkg" ]]; then
    printf 'Cannot execute %s. Build the release product or pass its path.\n' "$sweep_pkg" >&2
    exit 1
fi

# A binary name without a slash is still a path relative to the working directory.
case "$sweep_pkg" in
    /*) ;;
    *) sweep_pkg="$PWD/$sweep_pkg" ;;
esac

integration_dir=$(cd "$(dirname "$0")" && pwd -P)
temp_base=$(cd "${TMPDIR:-/tmp}" && pwd -P)
TMP=$(mktemp -d "$temp_base/sweep-pkg-smoke.XXXXXX")
trap 'rm -rf -- "$TMP"' EXIT
export SWEEP_PKG_REGISTRY_PATH="$TMP/registry.json"
export SWEEP_PKG_STATE_DIR="$TMP/state"

# Keep installed software and user caches out of the release-binary checks.
workspace="$TMP/workspace"
home_dir="$TMP/home"
fixture_bin="$TMP/env/bin"
export HOME="$home_dir" CFFIXED_USER_HOME="$home_dir" TMPDIR="$TMP/tmp/"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
if [[ "$scope" == --scoped ]]; then
    unset HOMEBREW_PREFIX HOMEBREW_CELLAR VIRTUAL_ENV CONDA_PREFIX NVM_DIR PYENV_ROOT
    export PIP_NO_INDEX=1 PIP_DISABLE_PIP_VERSION_CHECK=1 npm_config_offline=true HOMEBREW_NO_AUTO_UPDATE=1
fi
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
mkdir -p "$fixture_bin" "$workspace/.build" "$home_dir/.codex/cache" "$TMPDIR"
python3 -I -S "$integration_dir/agent_smoke.py" "$sweep_pkg" ${scope:+"$scope"}
cd "$workspace"
touch "$workspace/Package.swift"
printf 'build payload\n' >"$workspace/.build/product"
printf 'cache payload\n' >"$home_dir/.codex/cache/content"
git init -q "$workspace"

cat >"$fixture_bin/provider" <<'SH'
#!/bin/sh
case "${0##*/} $*" in
    'cargo install --list') if [ ! -f "$HOME/cargo-missing" ]; then echo 'smoke-tool v1.0.0:'; fi ;;
    'npm ls -g --depth=0 --json') echo '{"dependencies":{}}' ;;
    'python3 -m pip list --format=json --verbose') echo '[]' ;;
    'brew --prefix'|'gem env gemdir'|'npm root -g') echo "$HOME" ;;
    'brew list --formula --versions'|'brew list --cask --versions'|'gem list --local'|'uv tool list --show-paths --color never') ;;
    *) exit 1 ;;
esac
SH
chmod +x "$fixture_bin/provider"
for tool in brew cargo gem npm python3 uv; do
    ln "$fixture_bin/provider" "$fixture_bin/$tool"
done
for tool in docker limactl; do
    printf '#!/bin/sh\nexit 99\n' >"$fixture_bin/$tool"
    chmod +x "$fixture_bin/$tool"
done
isolated_env=(--env-path "$TMP/env" --only-env-path)

expect_exit() {
    local expected=$1
    shift
    local actual=0
    if [[ "$scope" == --scoped ]]; then
        case "$1 ${2:-}" in
            "reclaim estimate"|"disk "*) set -- "$@" --local-metadata ;;
            "reclaim checkpoint"|"reclaim verify") set -- "$@" --volume-counters-only ;;
        esac
    fi
    HOME="$home_dir" CARGO_HOME="$home_dir/.cargo" PATH="$fixture_bin:$PATH" "$sweep_pkg" "$@" 2>"$TMP/stderr" || actual=$?
    if [[ "$actual" -ne "$expected" ]]; then
        printf 'Expected exit %s, got %s when running:' "$expected" "$actual" >&2
        printf ' %q' "$sweep_pkg" "$@" >&2
        printf '\n' >&2
        cat "$TMP/stderr" >&2
        exit 1
    fi
}

check_no_ansi() {
    python3 -E -c '
import sys

output = sys.stdin.buffer.read()
shell = sys.argv[1]
if shell and not output.strip():
    sys.exit(f"Expected a non-empty {shell} completion script")
if b"\x1b[" in output:
    label = f"{shell} completion script" if shell else "text output"
    sys.exit(f"Unexpected ANSI escape sequence in {label}")
' "${1:-}"
}

check_json() {
    python3 -E - "$@" <<'PY'
import json
import os
import sys

kind, path, *options = sys.argv[1:]
with open(path, encoding="utf-8") as source:
    document = json.load(source)

assert type(document["schemaVersion"]) is int and document["schemaVersion"] == 2, path
assert document["kind"] == kind, path

if kind in {"providers", "list", "search", "snapshot"}:
    providers = document["providers"]
    assert isinstance(providers, list), path
    default_ids = ["homebrew_formula", "homebrew_cask", "npm", "pip", "gem", "cargo", "uv_tool"]
    assert [provider["id"] for provider in providers] == default_ids, path
    for provider in providers:
        assert isinstance(provider["id"], str), path
        assert isinstance(provider["displayName"], str), path
        if kind == "providers":
            assert isinstance(provider["available"], bool), path
        else:
            assert provider["status"] in {"ok", "notInstalled", "failed"}, path
            assert isinstance(provider["complete"], bool), path
            assert type(provider["scanDurationMs"]) is int, path
            assert isinstance(provider["environments"], list), path
            assert isinstance(provider["packages"], list), path
            for package in provider["packages"]:
                if "no-deps" in options:
                    assert "dependencies" not in package, path
                for field in ("name", "version", "environmentId", "fingerprint", "instanceId"):
                    assert isinstance(package[field], str), (path, field)

if kind == "list_summary":
    providers = document["providers"]
    for provider in providers:
        assert "packages" not in provider, path
        assert provider["packageCount"] == sum(e["packageCount"] for e in provider["environments"]), path
        assert all("packages" not in e for e in provider["environments"]), path
    assert document["totalPackages"] == sum(p["packageCount"] for p in providers), path
elif kind == "snapshot_saved":
    assert document["file"] == options[0], path
    with open(document["file"], encoding="utf-8") as source:
        snapshot = json.load(source)
    assert document["scope"] == snapshot["scope"], path
    assert document["providerCount"] == len(snapshot["providers"]), path
    assert document["packageCount"] == sum(len(p["packages"]) for p in snapshot["providers"]), path
elif kind == "search":
    assert document["query"] == "openssl", path
elif kind == "snapshot":
    assert document["scope"] == default_ids, path
    for field in ("os", "osVersion", "arch"):
        assert isinstance(document["host"][field], str), path
elif kind in {"deps", "duplicates", "doctor", "size"}:
    assert isinstance(document["summary"], dict), path
    fields = {"deps": ["leaves"], "duplicates": ["groups"], "doctor": ["issues"], "size": ["packages", "byProvider"]}
    for field in fields[kind]:
        assert isinstance(document[field], list), (path, field)
    if kind == "doctor":
        assert document["source"] == "snapshot", path
    if kind == "size":
        metric, limit = options
        assert document["sortBy"] == metric and len(document["packages"]) <= int(limit), path
        sizes = [p.get(metric + "Bytes", -1) for p in document["packages"]]
        assert sizes == sorted(sizes, reverse=True), path
elif kind == "memory":
    assert document["summary"]["totalBytes"] > 0 and 0 < len(document["topProcesses"]) <= 3, path
elif kind == "graph":
    assert document["mode"] == "live" and "totalBytes" not in document["summary"], path
    assert [(n["provider"], n["name"]) for n in document["nodes"]] == [("cargo", "smoke-tool")], path
elif kind == "worktrees":
    assert document["summary"]["repositoryCount"] == 1 and document["worktrees"][0]["isMain"], path
elif kind == "artifacts":
    assert [a["kind"] for a in document["artifacts"]] == ["swift_build"], path
elif kind == "caches":
    assert [e["category"] for e in document["entries"]] == ["ai_cache"], path
elif kind == "disk":
    assert document["summary"]["totalPhysicalBytes"] == document["root"]["physicalBytes"] > 0, path
elif kind == "reclaim":
    items = document["items"]
    assert [i["source"] for i in items] == ["cache", "artifact"], path
    assert document["summary"]["totalBytes"] == sum(i["sizeBytes"] for i in items), path
elif kind == "reclaim_checkpoint_saved":
    assert document["targetCount"] == document["protectedFileCount"] == document["repositoryCount"] == 1, path
    assert document["checkedProjectCount"] == 1, path
    assert document["totalFootprintBytes"] > 0, path
    assert document['spaceAccounting']['footprintBytes'] == document['totalFootprintBytes'], path
    assert 'safeFootprintBytes' not in document['spaceAccounting'], path
elif kind == "reclaim_verification":
    assert document["integrity"]["passed"], path
    assert document["isComplete"] == (os.environ.get("SWEEPPKG_TEST_SCOPE") != "--scoped"), path
    assert document["footprintReducedBytes"] == document["footprintBeforeBytes"] > 0, path
    assert document["footprintAfterBytes"] == 0 and not document["targetDeltas"][0]["existsAfter"], path
    assert "availableDeltaBytes" in document["volumeDeltas"][0], path
    assert 'baselineSpaceAccounting' in document, path
    project, = document["affectedProjects"]
    assert project["brokenSymlinkCount"] == 1 and project["isComplete"], path
    assert project["sampleBrokenLinks"][0]["linkPath"].endswith("/apps/server/node_modules/.bin/tool"), path
    assert project["recoveryCommands"] == ["pnpm install"], path
elif kind == "env_mutation":
    assert document["status"] == "added", path
elif kind == "env_list":
    assert document["checked"] and [e["valid"] for e in document["entries"]] == [True], path
elif kind == "link_check":
    assert any(link["path"].endswith("/smoke-link") for link in document["brokenSymlinks"]), path
elif kind == "operation_plan":
    command, count = options
    assert document["dryRun"] and document["command"] == command, path
    assert document["summary"]["totalSteps"] == int(count), path
elif kind == "manifest_exported":
    assert document["selectionMode"] == "explicit" and document["packageCount"] == 1, path
elif kind == "manifest":
    assert [p["name"] for p in document["packages"]] == ["smoke-tool"], path
elif kind == "manifest_check":
    missing = int(options[0])
    assert document["summary"]["satisfied"] == 1 - missing and document["summary"]["missing"] == missing, path
    assert len(document["plan"]["steps"]) == missing, path
elif kind == "diff":
    for field in ("before", "after", "summary"):
        assert isinstance(document[field], dict), path
    for field in ("changes", "incomparable"):
        assert isinstance(document[field], list), path
PY
}

expect_exit 0 --version >"$TMP/version"
[[ "$(<"$TMP/version")" == "0.5.0" ]]
expect_exit 0 --help >/dev/null
TERM=xterm-256color NO_COLOR= expect_exit 0 providers | check_no_ansi
TERM=xterm-256color NO_COLOR= expect_exit 0 list --current-env-only | check_no_ansi
TERM=xterm-256color NO_COLOR= expect_exit 0 providers --no-color | check_no_ansi

for shell in zsh bash fish; do
    expect_exit 0 completion "$shell" | check_no_ansi "$shell"
done
expect_exit 2 completion powershell >/dev/null

expect_exit 0 providers --json >"$TMP/providers.json"
check_json providers "$TMP/providers.json"
expect_exit 0 list "${isolated_env[@]}" --json >"$TMP/list.json"
check_json list "$TMP/list.json"
expect_exit 0 list --current-env-only --json >"$TMP/current.json"
check_json list "$TMP/current.json"
expect_exit 0 list --summary --current-env-only --json >"$TMP/summary.json"
check_json list_summary "$TMP/summary.json"
expect_exit 0 search openssl "${isolated_env[@]}" --json >"$TMP/search.json"
check_json search "$TMP/search.json"

for snapshot in "$TMP/before.json" "$TMP/after.json"; do
    expect_exit 0 snapshot save "$snapshot" "${isolated_env[@]}" >"$TMP/save.stdout"
    if [[ -s "$TMP/save.stdout" || ! -f "$snapshot" ]]; then
        printf 'Expected a saved snapshot at %s and empty stdout.\n' "$snapshot" >&2
        exit 1
    fi
    check_json snapshot "$snapshot"
done

for kind in deps duplicates; do
    expect_exit 0 "$kind" --current-env-only --json >"$TMP/$kind.json"
    check_json "$kind" "$TMP/$kind.json"
done
expect_exit 0 doctor --snapshot "$TMP/before.json" --json >"$TMP/doctor.json"
check_json doctor "$TMP/doctor.json"
expect_exit 0 size --current-env-only --top 5 --json >"$TMP/size.json"
check_json size "$TMP/size.json" own 5
expect_exit 0 size --sort closure --top 3 --current-env-only --json >"$TMP/closure.json"
check_json size "$TMP/closure.json" closure 3
expect_exit 0 snapshot save "$TMP/nodeps.json" --current-env-only --no-deps --json >"$TMP/saved.json"
check_json snapshot_saved "$TMP/saved.json" "$TMP/nodeps.json"
check_json snapshot "$TMP/nodeps.json" no-deps
expect_exit 2 size --top 0 >/dev/null
expect_exit 2 deps foo --leaves >/dev/null

expect_exit 0 snapshot diff "$TMP/before.json" "$TMP/after.json" --json >"$TMP/diff.json"
check_json diff "$TMP/diff.json"

cat >"$TMP/v1.json" <<'JSON'
{
    "schemaVersion": 1,
    "kind": "snapshot",
    "generatedAt": "2026-12-10T08:00:00Z",
    "tool": {"name": "sweep-pkg", "version": "0.1.0"},
    "scope": ["npm"],
    "host": {"os": "macOS", "osVersion": "13.0", "arch": "arm64"},
    "providers": [{
        "id": "npm", "displayName": "npm Global", "status": "notInstalled",
        "complete": true, "scanDurationMs": 0, "packages": []
    }]
}
JSON
expect_exit 0 snapshot diff "$TMP/v1.json" "$TMP/after.json" --json >"$TMP/v1-diff.json"
check_json diff "$TMP/v1-diff.json"

printf '%s\n' '{broken' >"$TMP/invalid.json"
python3 - "$TMP/before.json" "$TMP/unsupported.json" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as source:
    document = json.load(source)
document["schemaVersion"] = 99
with open(sys.argv[2], "w", encoding="utf-8") as destination:
    json.dump(document, destination)
PY

expect_exit 1 snapshot diff "$TMP/before.json" "$TMP/missing.json" --json >/dev/null
expect_exit 1 snapshot diff "$TMP/before.json" "$TMP/invalid.json" --json >/dev/null
expect_exit 1 snapshot diff "$TMP/before.json" "$TMP/unsupported.json" --json >/dev/null
expect_exit 2 unknown-command >/dev/null
expect_exit 2 list --provider nonexistent_provider >/dev/null
expect_exit 2 list --provider brew >/dev/null
if ! grep -Fq 'Did you mean homebrew_formula' "$TMP/stderr"; then
    printf 'Expected a Homebrew provider suggestion for --provider brew.\n' >&2
    cat "$TMP/stderr" >&2
    exit 1
fi
expect_exit 2 list --only-env-path >/dev/null
expect_exit 2 list --env-path "$TMP/does-not-exist" >/dev/null

check_command() {
    local kind=$1
    shift
    expect_exit 0 "$kind" "$@" --json >"$TMP/$kind.json"
    check_json "$kind" "$TMP/$kind.json"
}

check_command graph --no-size --provider cargo
check_command disk "$workspace"
if [[ "$scope" != --scoped ]]; then
    check_command memory --top 3
    check_command worktrees --root "$workspace" --no-ai-roots
    check_command artifacts --root "$workspace"
    check_command caches
    check_command reclaim --root "$workspace" --no-ai-roots --no-packages
fi

# Every estimate uses explicit paths under this run's disposable fixture.
selection="$TMP/selection"
mkdir -p "$selection"
python3 -E - "$selection/first" <<'PY'
import pathlib, sys
pathlib.Path(sys.argv[1]).write_bytes(b'x' * 65536)
PY
ln "$selection/first" "$selection/second"
ln -s "$selection" "$TMP/selection-link"
expect_exit 0 reclaim estimate --path "$selection/first" --json >"$TMP/estimate-one.json"
expect_exit 0 reclaim estimate --path "$selection/first" --path "$selection/second" --path "$selection/first" --json >"$TMP/estimate-both.json"
expect_exit 0 reclaim estimate --path "$selection" --path "$selection/first" --path "$TMP/selection-link/" --json >"$TMP/estimate-overlap.json"
expect_exit 0 reclaim estimate --path "$TMP/absent-selection" --json >"$TMP/estimate-missing.json"
expect_exit 0 reclaim estimate --path "$selection/first" --no-color | check_no_ansi
expect_exit 2 reclaim estimate --json >/dev/null
python3 -E - "$TMP" "$sweep_pkg" <<'PY'
import json, os, pathlib, subprocess, sys
root = pathlib.Path(sys.argv[1])
one, both, overlap, missing = [json.loads((root / ('estimate-' + name + '.json')).read_text())
                                for name in ('one', 'both', 'overlap', 'missing')]
for report in (one, both, overlap, missing):
    assert report['kind'] == 'reclaim_estimate' and report['schemaVersion'] == 2, report
    assert 'safeFootprintBytes' not in report['spaceAccounting'], report
assert one['spaceAccounting']['retainedSharedBytes'] > 0, one
assert both['spaceAccounting']['retainedSharedBytes'] == 0, both
assert one['totalFootprintBytes'] == both['totalFootprintBytes'], (one, both)
assert len(both['targets']) == 2 and len(overlap['targets']) == 3, (both, overlap)
assert not missing['isComplete'] and 'estimatedImmediateReclaimBytes' not in missing['spaceAccounting'], missing
assert (root / 'selection/first').read_bytes() == (root / 'selection/second').read_bytes() == b'x' * 65536
assert (root / 'selection-link').is_symlink()
binary = str(pathlib.Path(sys.argv[2]).resolve())
before = dict(schemaVersion=2, kind='reclaim_checkpoint', generatedAt=one['generatedAt'], tool=one['tool'],
              targets=[dict(path=str(root / 'offline-selected'), exists=True, footprintBytes=100,
                            fileCount=1, isComplete=True, volumeMountPoint='/fixture-volume')],
              totalFootprintBytes=100, protectedTargets=[], repositories=[], warnings=[],
              volumeDiagnostics=[dict(mountPoint='/fixture-volume', fileSystemType='apfs', availableBytes=100,
                                      usedBytes=900, localSnapshotStatus='supported', localSnapshotCount=0,
                                      snapshots=[], deletedOpenFileCount=0, warnings=[])])
after = json.loads(json.dumps(before))
after['targets'][0].update(exists=False, footprintBytes=0, fileCount=0)
after['totalFootprintBytes'] = 0
after['volumeDiagnostics'][0].update(availableBytes=180, usedBytes=820)
before['spaceAccounting'] = dict(footprintBytes=100, privateBytes=100, reclaimableSharedBytes=0,
                                 retainedSharedBytes=0, unresolvedBytes=0, estimatedImmediateReclaimBytes=100,
                                 mayBeDelayedBySnapshots=False, reclaimConfidence='medium', confidenceReasons=[])
after_file = root / 'offline-after.json'
after_file.write_text(json.dumps(after))
def verify(name):
    before_file = root / name
    before_file.write_text(json.dumps(before))
    result = subprocess.run([binary, 'reclaim', 'verify', str(before_file), str(after_file), '--json'],
                            env=dict(os.environ, HOME=str(root / 'home'), CFFIXED_USER_HOME=str(root / 'home'),
                                     PATH=str(root / 'env/bin') + ':/usr/bin:/bin:/usr/sbin:/sbin'),
                            capture_output=True, text=True)
    assert result.returncode == 0, result.stderr
    return json.loads(result.stdout)
measured = verify('offline-accounted-before.json')
assert measured['baselineSpaceAccounting']['estimatedImmediateReclaimBytes'] == 100, measured
assert measured['volumeDeltas'][0]['availableDeltaMinusEstimateBytes'] == -20, measured
del before['spaceAccounting']
legacy = verify('offline-legacy-before.json')
assert 'baselineSpaceAccounting' not in legacy, legacy
assert 'availableDeltaMinusEstimateBytes' not in legacy['volumeDeltas'][0], legacy
PY

project="$TMP/pnpm-project"
mkdir -p "$project/node_modules" "$project/apps/server/node_modules/.bin"
touch "$project/pnpm-lock.yaml" "$project/pnpm-workspace.yaml"
printf 'temporary cleanup target\n' >"$project/node_modules/tool"
ln -s ../../../../node_modules/tool "$project/apps/server/node_modules/.bin/tool"
ln -s missing "$project/old"
expect_exit 0 reclaim checkpoint "$TMP/reclaim-before.json" --path "$project/node_modules" --check-project "$project" \
    --protect "$workspace/Package.swift" --repo "$workspace" --json >"$TMP/checkpoint.json"
check_json reclaim_checkpoint_saved "$TMP/checkpoint.json"
rm -- "$project/node_modules/tool"
rmdir "$project/node_modules"
verify_status=0
if [[ "$scope" == --scoped ]]; then verify_status=1; fi
expect_exit "$verify_status" reclaim verify "$TMP/reclaim-before.json" --strict --json >"$TMP/verification.json"
check_json reclaim_verification "$TMP/verification.json"

expect_exit 0 env add "$workspace" --kind workspace --json >"$TMP/added.json"
check_json env_mutation "$TMP/added.json"
expect_exit 0 env list --check --json >"$TMP/env.json"
check_json env_list "$TMP/env.json"

mkdir -p "$TMP/links" "$TMP/new"
touch "$TMP/new/tool"
ln -s "$TMP/old/tool" "$TMP/links/smoke-link"
# link check augments PATH and discovered environments even with --scope.
if [[ "$scope" != --scoped ]]; then
    expect_exit 0 link check --scope "$TMP/links" --json >"$TMP/links.json"
    check_json link_check "$TMP/links.json"
fi
expect_exit 0 link relink --from "$TMP/old" --to "$TMP/new" --scope "$TMP/links" --json >"$TMP/relink.json"
check_json operation_plan "$TMP/relink.json" "link relink" 1
[[ "$(readlink "$TMP/links/smoke-link")" == "$TMP/old/tool" ]]

expect_exit 0 ops install smoke-tool --provider cargo --json >"$TMP/ops.json"
check_json operation_plan "$TMP/ops.json" "ops install" 1
expect_exit 0 manifest export "$TMP/manifest.json" --provider cargo --json >"$TMP/export.json"
check_json manifest_exported "$TMP/export.json"
check_json manifest "$TMP/manifest.json"
expect_exit 0 manifest check "$TMP/manifest.json" --json >"$TMP/manifest-present-check.json"
check_json manifest_check "$TMP/manifest-present-check.json" 0
touch "$home_dir/cargo-missing"
expect_exit 0 manifest check "$TMP/manifest.json" --json >"$TMP/manifest-missing-check.json"
check_json manifest_check "$TMP/manifest-missing-check.json" 1
expect_exit 0 manifest sync "$TMP/manifest.json" --json >"$TMP/sync.json"
check_json operation_plan "$TMP/sync.json" "manifest sync" 1
expect_exit 0 manifest sync "$TMP/manifest.json" | grep -F 'Re-run with --apply' >/dev/null
[[ ! -e "$SWEEP_PKG_STATE_DIR" ]]

# Exercise the real CLI with a real isolated host venv and simulated runtime boundaries.
# The runtime scripts never dispatch to Docker/Lima or execute a guest command.
python3 -E - "$sweep_pkg" "$TMP" <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys

binary = str(Path(sys.argv[1]).resolve())
root = Path(sys.argv[2]) / 'targets'
root.mkdir()
venv = root / 'host-venv'
subprocess.run([sys.executable, '-I', '-m', 'venv', '--without-pip', str(venv)], check=True)
site = subprocess.check_output([str(venv / 'bin/python'), '-I', '-c', 'import sysconfig; print(sysconfig.get_path("purelib"))'], text=True).strip()
assert venv.resolve() in Path(site).resolve().parents, 'fixture site-packages escaped temporary venv'
metadata = Path(site) / 'smoke_demo-1.0.dist-info'
metadata.mkdir()
(metadata / 'METADATA').write_text('Metadata-Version: 2.1\nName: smoke-demo\nVersion: 1.0\n\n')
fixture_bin = root / 'bin'
fixture_bin.mkdir()
(root / 'version').write_text('2.0')
log = root / 'calls'
native_id = 'a' * 64
endpoint = 'unix://' + str(root / 'never-opened.sock')
source = '''import json, pathlib, sys
root = pathlib.Path(ROOT)
args = sys.argv[1:]
with (root / 'calls').open('a') as stream:
    stream.write(json.dumps([pathlib.Path(sys.argv[0]).name, args[:7]]) + '\\n')
if (root / 'offline').exists():
    raise SystemExit('unexpected runtime access during offline comparison')
if pathlib.Path(sys.argv[0]).name == 'docker':
    assert args[:2] == ['--host', ENDPOINT], args
    args = args[2:]
    if args == ['container', 'ls', '--all', '--quiet', '--no-trunc']:
        print('a'*64 + '\\n' + 'd'*64 + '\\n' + 'e'*64)
        raise SystemExit(0)
    if args[:2] == ['container', 'inspect']:
        if args[-1] == 'd'*64:
            raise SystemExit(1)
        if args[-1] in ('ambiguous', 'e'*64):
            print(json.dumps([dict(Id='b'*64), dict(Id='c'*64)]))
            raise SystemExit(0)
        print(json.dumps([dict(Id=NATIVE, Name='/sample', Image='sha256:fixture', Platform='linux',
                              Config=dict(User='1000'), State=dict(Status='running', StartedAt='session-1'), Mounts=[])]))
        raise SystemExit(0)
    assert args[:2] == ['exec', NATIVE], args
    venv = args[-1]
    version = (root / 'version').read_text()
else:
    if args in (['list', '--json'], ['list', '--json', 'sample']):
        print(json.dumps(dict(name='sample', dir='/fixture/lima', status='Running', os='Linux', arch='aarch64',
                              hostAgentPID=42, config=dict(os='Linux', ssh=dict(forwardAgent=False), user=dict(name='fixture'), mounts=[]))))
        raise SystemExit(0)
    assert args[:4] == ['shell', '--start=false', '--workdir=/', 'sample'], args
    venv, version = args[-1], '3.0'
print(json.dumps(dict(root=venv, version='3.12.0', platform='Linux/aarch64', interpreter=venv+'/bin/python', user='1000',
                      packages=[dict(name='smoke-demo', version=version, path=venv+'/lib/site-packages', dependencies=None if (root / 'dependency-gap').exists() else [])])))
'''.replace('ROOT', repr(str(root))).replace('ENDPOINT', repr(endpoint)).replace('NATIVE', repr(native_id))
for name in ('docker', 'limactl'):
    tool = fixture_bin / name
    tool.write_text('#!' + sys.executable + '\n' + source)
    tool.chmod(0o755)
environment = dict(os.environ, PATH=str(fixture_bin) + ':/usr/bin:/bin:/usr/sbin:/sbin',
                   HOME=str(root), CFFIXED_USER_HOME=str(root),
                   SWEEP_PKG_REGISTRY_PATH=str(root / 'registry.json'), SWEEP_PKG_STATE_DIR=str(root / 'state'))
def cli(*args, status=0):
    result = subprocess.run([binary, *map(str, args)], env=environment, text=True, capture_output=True)
    assert result.returncode == status, (args, result.returncode, result.stderr)
    return json.loads(result.stdout) if result.stdout.strip() else None

def save(name, target, path):
    file = root / (name + '.json')
    args = ['snapshot', 'save', file, '--target', target, '--venv', path, '--allow-exec', '--json']
    if target.startswith('docker:'):
        args += ['--docker-host', endpoint]
    cli(*args)
    return file

host = save('host', 'host', venv)
assert not (root / 'state').exists(), 'temporary inspection wrote registration'
preview = cli('targets', 'register', 'docker:sample', '--docker-host', endpoint, '--json')
assert preview['applied'] is False
assert not (root / 'state').exists(), 'registration preview wrote state'
registration = cli('targets', 'register', 'docker:sample', '--docker-host', endpoint, '--apply', '--json')
assert registration['applied'] is True
assert registration['targets'][0]['verified'] is True
assert registration['targets'][0]['nativeID'] == native_id
listing = cli('targets', 'list', '--kind', 'docker', '--docker-host', endpoint, '--json')
assert len(listing['targets']) == 1 and len(listing['failures']) == 2, listing
assert {item['name'] for item in listing['failures']} == {'d'*64, 'e'*64}, listing
assert next(item for item in listing['failures'] if item['name'] == 'e'*64)['candidates'] == ['b'*64, 'c'*64]
text = subprocess.run([binary, 'targets', 'list', '--kind', 'docker', '--docker-host', endpoint], env=environment, text=True, capture_output=True)
assert text.returncode == 0 and 'sample' in text.stdout and 'd'*64 in text.stderr and 'e'*64 in text.stderr, text
ambiguous = subprocess.run([binary, 'targets', 'inspect', 'docker:ambiguous', '--docker-host', endpoint], env=environment, text=True, capture_output=True)
assert ambiguous.returncode == 1 and 'b'*64 in ambiguous.stderr and 'c'*64 in ambiguous.stderr, ambiguous
text = subprocess.run([binary, 'list', '--target', 'docker:sample', '--venv', '/opt/venv', '--allow-exec', '--docker-host', endpoint], env=environment, text=True, capture_output=True)
assert text.returncode == 0 and 'sample' in text.stdout, text
container = save('container', 'docker:sample', '/opt/venv')
vm = save('vm', 'vm:sample', '/srv/venv')
(root / 'version').write_text('2.1')
updated = save('container-updated', 'docker:sample', '/opt/venv')
(root / 'dependency-gap').touch()
(root / 'version').write_text('2.2')
gap = save('container-gap', 'docker:sample', '/opt/venv')
strict = cli('list', '--target', 'docker:sample', '--venv', '/opt/venv', '--allow-exec', '--docker-host', endpoint, '--strict', '--json', status=1)
assert strict['target']['dependenciesComplete'] is False
assert strict['providers'][0]['complete'] is True
call_count = log.read_text().count('\n')
(root / 'offline').touch()
diff = cli('snapshot', 'diff', container, updated, '--json')
assert diff['summary'] == dict(added=0, removed=0, changed=1, incomparable=0), diff
gap_diff = cli('snapshot', 'diff', container, gap, '--json')
assert gap_diff['summary']['changed'] == 1 and gap_diff['summary']['incomparable'] > 0, gap_diff
comparison = cli('compare', host, container, vm, '--role', 'project-tests', '--json')
assert len(comparison['pairs']) == 3, comparison
for pair in comparison['pairs']:
    assert not pair['incomparable'], pair
    assert sum(row['category'] == 'version' for row in pair['differences']) == 1, pair
    assert not any(row['category'] == 'unique' for row in pair['differences']), pair
    assert any(row['category'] == 'path' for row in pair['differences']), pair
cli('doctor', '--snapshot', container, status=2)
cli('graph', '--diff', container, updated, status=2)
assert log.read_text().count('\n') == call_count, 'offline commands contacted a runtime'
print('SweepPkg isolated target checks passed.')
PY

printf 'SweepPkg smoke checks passed.\n'
