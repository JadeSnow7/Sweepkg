"""Run the independent executable against a disposable workspace, without third-party Python packages."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import tempfile
import time


def compare_baseline(invoke, baseline, binary, project, env_dir, item, source, base, pid, restricted):
    def run(executable, *args):
        result = invoke(args, executable)
        assert result.returncode == 0 and not result.stderr, (executable.name, args[0], result.returncode, result.stderr)
        return result.stdout

    def report(executable, *args):
        result = json.loads(run(executable, *args, "--json"))
        assert result["schemaVersion"] == 2
        return result

    def contains(old, new, key):
        # Compare the same stable fields. Additive v2 keys are allowed at every depth.
        if isinstance(old, dict):
            assert old.keys() <= new.keys(), (key, old.keys() - new.keys())
            for name, value in old.items():
                contains(value, new[name], key + "." + name)
        elif isinstance(old, list):
            assert len(old) == len(new), key
            for a, b in zip(old, new):
                contains(a, b, key + "[]")
        else:
            assert old == new, key

    def commands(executable):
        help_text = run(executable, "--help").split("SUBCOMMANDS:", 1)[1]
        return set(re.findall(r"^  ([a-z][a-z-]*)\s+", help_text, re.MULTILINE))

    assert run(baseline, "--version").strip() == "0.4.0"
    old_commands, new_commands = commands(baseline), commands(binary)
    assert old_commands and old_commands <= new_commands and "agent" in new_commands
    for name in sorted(old_commands):
        run(binary, name, "--help")
    scoped = ["--provider", "npm", "--env-path", env_dir, "--only-env-path"]
    cases = [
        (["project", "size", project, "--root", project], ["resources", "summary", "sharedFiles", "spaceAccounting", "coverage"]),
        (["disk", project, "--min-percent", 0], ["root", "summary", "byCategory"]),
        (["graph", *scoped], ["nodes", "edges", "clusters", "clusterLinks", "summary"]),
        (["reclaim", "estimate", "--path", item], ["targets", "totalFootprintBytes"]),
        (["reclaim", "plan", "--root", project, "--volume", project, "--goal-bytes", 1, "--pid", pid],
         ["scope", "plans", "blockerCodes", "executionAllowed"]),
    ]
    if restricted:
        # The installed binary predates opt-in volume counters and activity exclusions.
        cases = [(args, keys) for args, keys in cases if args[0] in {"project", "graph"}]
    for args, keys in cases:
        old, new = (report(exe, *args) for exe in [baseline, binary])
        assert old["kind"] == new["kind"]
        for key in keys:
            contains(old[key], new[key], old["kind"] + "." + key)

    snapshots = [base / "legacy.snapshot.json", base / "source.snapshot.json"]
    checkpoints = [base / "legacy.checkpoint.json", base / "source.checkpoint.json"]
    for exe, snapshot, checkpoint in zip([baseline, binary], snapshots, checkpoints):
        report(exe, "snapshot", "save", snapshot, *scoped)
        if restricted:
            # With no --path, both versions skip volume discovery. Each writes its
            # own checkpoint of the same protected, disposable fixture file.
            report(exe, "reclaim", "checkpoint", checkpoint, "--protect", source)
            evidence = json.loads(checkpoint.read_text())
            assert not evidence["targets"] and not evidence["volumeDiagnostics"]
            assert len(evidence["protectedTargets"]) == 1
        else:
            report(exe, "reclaim", "checkpoint", checkpoint, "--path", item, "--protect", source)
    for exe in [baseline, binary]:
        diff = report(exe, "snapshot", "diff", *snapshots)
        assert all(diff["summary"][name] == 0 for name in ["added", "removed", "changed", "incomparable"])
        checked = report(exe, "reclaim", "verify", *checkpoints)
        assert checked["integrity"]["passed"] and checked["footprintDeltaBytes"] == 0
        assert checked["integrity"]["checkedProtectedFileCount"] == 1
    print("v0.4.0 compatibility passed (%d legacy help entries, %d report comparisons, both writers and readers)." %
          (len(old_commands), len(cases)))


def exercise(binary, base, samples, baseline, restricted=False):
    # Test a single copied executable outside the Swift package and its build products.
    standalone = base / "sweep-pkg"
    shutil.copy2(binary, standalone)
    binary = standalone
    home = base / "home"
    tmp = base / "tmp"
    tools = base / "env/bin"
    project = base / "fixture project"
    cache = project / ".pytest_cache"
    modules = base / "node_modules"
    for path in [home, tmp, tools, cache, modules / "base", modules / "web"]:
        path.mkdir(parents=True)
    source = project / "pyproject.toml"
    source.write_text("[project]\nname='fixture'\n", encoding="utf-8")
    item = cache / "data"
    payload = b"sweep" * 16384
    item.write_bytes(payload)
    (modules / "base/package.json").write_text('{"dependencies":{}}')
    (modules / "web/package.json").write_text('{"dependencies":{"base":"1"}}')
    npm = tools / "npm"
    npm.write_text("""#!/bin/sh
case "$*" in
    'ls -g --depth=0 --json') echo '{"dependencies":{"web":{"version":"2"},"base":{"version":"1"}}}' ;;
    'root -g') cd "$HOME/../node_modules" && pwd -P ;;
    *) exit 97 ;;
esac
""")
    npm.chmod(0o755)
    cargo = tools / "cargo"
    cargo.write_text('#!/bin/sh\n: > "$HOME/unexpected-probe"\nexit 94\n')
    cargo.chmod(0o755)
    env = dict(HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(tmp) + "/",
               PATH=str(tools) + ":/usr/bin:/bin:/usr/sbin:/sbin",
               SWEEP_PKG_STATE_DIR=str(base / "state"), SWEEP_PKG_REGISTRY_PATH=str(base / "registry.json"))
    saved = 0

    def invoke(args, executable=binary):
        return subprocess.run([str(executable)] + [str(x) for x in args], cwd=base, env=env,
                              stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              text=True, timeout=60, check=False)

    def save(value):
        nonlocal saved
        assert value["schemaVersion"] == 2
        saved += 1
        if samples:
            name = value.get("document", {}).get("kind", value["kind"])
            (samples / ("%02d-%s.json" % (saved, name))).write_text(json.dumps(value, sort_keys=True, indent=2))

    def agent(*args, status=0, issue=None, output=True):
        if restricted and args[0] in {"disk", "estimate"}:
            args = (*args, "--local-metadata")
        result = invoke(["agent", *args])
        assert result.returncode == status, (args, result.returncode, result.stderr)
        assert "\x1b" not in result.stdout + result.stderr
        if issue:
            assert len(result.stderr.splitlines()) == 1, result.stderr
            diagnostic = json.loads(result.stderr)
            assert diagnostic["kind"] == "agent_diagnostic" and diagnostic["code"] == issue, diagnostic
            assert diagnostic["exitCode"] == status
            save(diagnostic)
        elif result.stderr:
            diagnostic = json.loads(result.stderr)
            assert diagnostic["kind"] == "agent_diagnostic" and diagnostic["code"] == "partial", diagnostic
            assert diagnostic["exitCode"] == status == 0
            save(diagnostic)
        if not output:
            assert result.stdout == "", result.stdout
            return None
        assert result.stdout.endswith("\n")
        value = json.loads(result.stdout)
        save(value)
        assert value["executionAllowed"] is False and value["tool"]["name"] == "sweep-pkg"
        if args[0] == "capabilities":
            assert not result.stderr and value["kind"] == "agent_capabilities" and value["interactive"] is False
            return value
        assert value["kind"] == contract["resultKind"]
        document = value["document"]
        assert document["kind"] == contract["documents"][args[0]] and document["schemaVersion"] == 2
        phase = {"plan": "preview", "estimate": "estimate", "verify": "verification"}.get(args[0], "scan")
        assert value["phase"] == phase
        if issue != "integrity_failed":
            assert bool(result.stderr) == (value["coverage"] != "complete"), value
        assert bool(value["gaps"]) == (value["coverage"] != "complete"), (args[0], value["coverage"])
        if "coverage" in document:
            assert value["coverage"] == document["coverage"]
        return document

    help_result = invoke(["agent", "--help"])
    assert help_result.returncode == 0 and "130" in help_result.stdout and not help_result.stderr
    contract = agent("capabilities")
    assert contract["exitCodes"] == {"result": 0, "failure": 1, "invalid_arguments": 2, "cancelled": 130}
    assert contract["diagnosticKind"] == "agent_diagnostic"
    assert set(contract["documents"]) == {"scan", "disk", "graph", "estimate", "plan", "verify"}
    local = contract["localMetadata"]
    assert local["flag"] == "--local-metadata" and local["graphSkipSizeFlag"] == "--no-size"
    assert set(local["graphProviders"]) == {"homebrew_formula", "homebrew_cask", "npm"}
    assert not local["launchesPackageManagers"] and not local["inspectsRunningProcesses"]
    agent("apply", "plan.json", status=2, issue="invalid_arguments", output=False)
    agent("scan", "--root", "absent", status=1, issue="unavailable")
    agent("disk", "--root", "absent", status=1, issue="report_failed", output=False)

    scan = agent("scan", "--root", project, "--json")
    again = agent("scan", "--root", project.name)
    assert scan["resources"] == again["resources"]
    cache_row = next(x for x in scan["resources"] if x["category"] == "cache")
    rid = cache_row["resourceID"]
    assert re.fullmatch(r"host:path:[0-9a-f]{32}", rid)
    assert re.fullmatch(r"host:group:[0-9a-f]{32}", cache_row["id"])
    disk = agent("disk", "--root", project, "--min-percent", 0)
    assert any(x["id"] == rid and x["path"] == cache_row["source"] for x in disk["root"]["children"])
    small = agent("disk", "--root", project, "--top-children", 1, "--min-percent", 0)
    folded = next(x for x in small["root"]["children"] if x.get("isCollapsedOther"))
    assert folded["id"].startswith("host:fold:") and folded["id"] != small["root"]["id"]

    agent("graph", "--provider", "cargo", "--env-path", tools.parent, "--only-env-path",
          status=2, issue="invalid_arguments", output=False)
    for incompatible in [[], ["--provider", "cargo"], ["--provider", "npm", "--current-env-only"],
                         ["--provider", "npm", "--env-path", tools.parent, "--only-env-path"]]:
        agent("graph", "--local-metadata", "--no-size", *incompatible, status=2, issue="invalid_arguments", output=False)
    assert not (home / "unexpected-probe").exists()
    graph = agent("graph", "--provider", "npm", "--env-path", tools.parent, "--only-env-path", "--no-size")
    ids = {x["name"]: x["id"] for x in graph["nodes"]}
    assert set(ids) == {"base", "web"} and all("ownBytes" not in node for node in graph["nodes"])
    assert [(edge["kind"], edge["source"], edge["target"]) for edge in graph["edges"]] == [
        ("depends_on", ids["web"], ids["base"])]
    estimate = agent("estimate", "--path", item, "--path", item)
    assert len(estimate["targets"]) == 1 and "footprintReducedBytes" not in estimate
    measured_id = estimate["targets"][0]["resourceID"]
    cache_node = next(x for x in disk["root"]["children"] if x["id"] == rid)
    assert cache_node["children"][0]["id"] == measured_id
    with subprocess.Popen(["/bin/cat"], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, env=env, cwd=base) as child:
        if baseline:
            compare_baseline(invoke, baseline, binary, project, tools.parent, item, source, base, child.pid, restricted)
        base_options = ["plan", "--root", project, "--volume", project, "--goal-bytes", 1]
        agent(*base_options, "--local-metadata", "--pid", child.pid, status=2, issue="invalid_arguments", output=False)
        options = base_options + (["--local-metadata"] if restricted else ["--pid", child.pid])
        preview = agent(*options)
        assert preview["executionAllowed"] is False
        if restricted:
            assert preview["scope"]["pids"] == [] and "--local-metadata" in preview["nextQuery"]
            assert preview["coverage"] == "partial" and "observationID" not in preview
            assert all(not plan["selected"] for plan in preview["plans"])
            assert any(x["resourceID"] == rid and "activity_unknown" in x["reasonCodes"]
                       for plan in preview["plans"] for x in plan["excluded"])
            agent(*options, "--strict", status=1, issue="partial")
        else:
            assert any(x["resourceID"] == rid for plan in preview["plans"] for x in plan["selected"])
        assert ("observationID" in preview) == (preview["coverage"] == "complete")
        protected = agent(*options, "--protect", item)
        for plan in protected["plans"]:
            assert not plan["selected"]
            assert any(x["resourceID"] == rid and "user_protected" in x["reasonCodes"] for x in plan["excluded"])
        agent(*options, "--apply", status=2, issue="invalid_arguments", output=False)
    assert item.read_bytes() == payload
    assert not (base / "state").exists() and not (base / "registry.json").exists()

    narrow = home / ".npm/_npx/fixture/subdir"
    narrow.mkdir(parents=True)
    (narrow / "visible").write_bytes(payload)
    (narrow.parent / "sibling").write_text("outside")
    narrow_report = agent("disk", "--root", narrow, "--strict", status=1, issue="partial")
    assert narrow_report["root"]["category"] == "package_cache" and narrow_report["root"]["safety"] == "caution"
    assert narrow_report["summary"]["fileCount"] == 1 and narrow_report["summary"]["reclaimableBytes"] == 0
    assert "sibling" not in json.dumps(narrow_report)
    alias = project / "skipped"
    alias.symlink_to("../unavailable")
    partial = agent("scan", "--root", project, issue="partial")
    strict = agent("scan", "--root", project, "--strict", status=1, issue="partial")
    assert partial["coverage"] == "partial" and partial["resources"] == strict["resources"]
    alias.unlink()

    def checkpoint(name):
        path = base / name
        assert type(restricted) is bool
        volume_flags = ["--volume-counters-only"] if restricted else []
        result = invoke(["reclaim", "checkpoint", path, "--path", item, "--protect", source, "--json", *volume_flags])
        assert result.returncode == 0 and path.exists(), result.stderr
        return path

    before = checkpoint("before.json")
    item.unlink()  # The only measured change is to a file created above in the disposable workspace.
    after = checkpoint("after.json")
    item.write_bytes(payload)
    verified = agent("verify", before, after)
    assert verified["integrity"]["passed"] is True and "volumeDeltas" in verified
    assert verified["footprintReducedBytes"] == estimate["totalFootprintBytes"]
    assert [x["resourceID"] for x in verified["targetDeltas"]] == [measured_id]
    source.write_text("[project]\nname='modified'\n", encoding="utf-8")
    changed = checkpoint("changed.json")
    failure = agent("verify", before, changed, status=1, issue="integrity_failed")
    assert failure["integrity"]["passed"] is False
    assert item.read_bytes() == payload
    # Interrupt just our CLI, after the slow probe reports that it started.
    ready = home / "ready"
    npm.write_text('#!/bin/sh\n: > "$HOME/ready"\nexec /bin/sleep 8\n')
    command = [str(binary), "agent", "graph", "--provider", "npm", "--no-size",
               "--env-path", str(tools.parent), "--only-env-path"]
    with subprocess.Popen(command, cwd=base, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True) as process:
        deadline = time.monotonic() + 10
        while not ready.exists() and process.poll() is None and time.monotonic() < deadline:
            time.sleep(0.02)
        assert ready.is_file() and process.poll() is None, "The test provider failed to start"
        process.send_signal(signal.SIGINT)
        output, errors = process.communicate(timeout=5)
        assert process.returncode == 130 and not output, (process.returncode, errors)
    issue = json.loads(errors)
    assert issue["kind"] == "agent_diagnostic" and issue["code"] == "cancelled" and issue["exitCode"] == 130
    save(issue)
    print("SweepPkg agent checks passed (%d JSON documents, six report kinds)." % saved)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("binary", type=Path)
    parser.add_argument("--baseline", type=Path, help="Optional installed v0.4.0 binary for compatibility checks.")
    parser.add_argument("--scoped", action="store_true", help="Avoid host-wide process and volume probes.")
    parser.add_argument("--samples", type=Path, help="Write synthetic schema samples to a new directory.")
    args = parser.parse_args()
    if args.samples:
        args.samples.mkdir()
    with tempfile.TemporaryDirectory(prefix="sweep-pkg-agent-") as work:
        exercise(args.binary.resolve(strict=True), Path(work).resolve(), args.samples,
                 args.baseline.absolute() if args.baseline else None, restricted=args.scoped)
