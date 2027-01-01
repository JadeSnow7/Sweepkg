---
name: sweep-pkg
description: Use sweep-pkg v0.4.0 to compare Python environments across local, Docker and Lima targets, inspect local image metadata, and diagnose developer disk usage. For source builds, check project readiness, command origins, scoped processes, installation impact, volume plans and task evidence. Covers Homebrew, npm, pip, RubyGems, Cargo, uv Tools, dependency graphs, snapshots, memory, worktrees, artifacts, caches, reclaim reports, environment registration, link repair, guarded package operations and manifest sync.
---

# SweepPkg Agent Skill (`sweep-pkg` v0.4.0)

Always pass `--json` when parsing results programmatically. Every JSON document uses `schemaVersion: 2`.

## Probe for the source-build agent contract

Probe `sweep-pkg agent capabilities --json` without scanning. Use this group only for `schemaVersion` 2, `kind` `agent_capabilities` and a matching entry in `documents`. Installed v0.4.0 builds can lack this group. If unavailable, check the relevant legacy command's help and preserve its existing output contract. Never widen a requested scope to get a result.

- Use `agent scan --root "$ROOT"` for resource groups and `agent disk --root "$ROOT"` for a bounded disk tree. For package graphs select each `--provider` explicitly. Only npm and pip honor explicit environment paths. Add `--only-env-path` with `--env-path` to exclude automatic discovery.
- Use `agent estimate --path "$ITEM"` for a joint estimate. Use `agent plan --root "$ROOT" --volume "$VOLUME" --goal-bytes 1048576 --protect "$KEEP" --pid "$PID"` to preview within the authorized process scope. Omitting `--pid` checks all visible processes. `agent verify "$BEFORE" "$AFTER"` compares two explicit checkpoints offline.
- Capture stdout, stderr and exit status together. Parse the `resource_report` envelope and its `document` separately from the stderr `agent_diagnostic`. Keep partial results on exit 0 or strict exit 1. Treat unavailable evidence, runtime errors and integrity failures as exit 1, invalid usage as 2 and cooperative interruption as 130. Inspect `coverage`, `gaps`, protection and integrity independently.
- Match `resourceID` by path and packages by `instanceId`. Review a changed or absent `observationID` before relying on a refreshed plan. A report never grants write authority. Distinguish joint estimates, footprint changes and measured volume deltas.

See the [source contract](../../doc/spec/agent-cli.md) and [schema](../../doc/spec/agent-v2.schema.json).

## Scoped project and resource checks

Check `sweep-pkg project inspect --help` for `--include`. These commands are available in the current source build. The version number alone does not establish availability. Use only authorized roots and process scopes. When a command is missing, permissions are insufficient or a report is incomplete, state what you could not verify. Do not switch targets, widen scope, run project scripts or escalate privileges.

### Can this project run?

1. Start with `sweep-pkg project inspect . --include environment --summary --json`. For a nested directory, supply the authorized ancestor with `--root`. Use `project list --root ./workspace --json` only when workspace discovery is requested.
2. Read `summary.readiness`, `blockerCodes`, `coverage` and `gaps` together. A known blocker takes priority even when coverage is partial. `unknown` needs more evidence. `checks_passed` covers the static checks performed. Pass `nextQuery` as separate arguments to the trusted CLI. Never evaluate suggested text as a shell command.
3. Use `project doctor . --json` and `project why . --tool python3 --json` to compare declarations and command selection in the actual invocation context. For a verified instance, use `project impact . --instance "$INSTANCE_ID" --snapshot "$INVENTORY" --json`. For a process you are authorized to inspect, add `--pid "$PID"` to the impact query. Without an explicit PID the command does not check running processes. Check project-local requirements and dependency paths before interpreting an observation. A preview grants no permission to install, upgrade, remove or signal anything.
4. Request `--include activity` or `--include space` only when needed. Review each section independently. Use `system port 3000 --protocol tcp --root . --pid "$PID" --json` for a listener owned by a specified process. Repeat `--pid` to bound observation to authorized processes. Use `system activity --root . --pid "$PID" --samples 3 --interval-ms 1000 --json` for changes. Match PID and start time. One reading cannot establish a trend.

### Can this volume gain 30 GB?

1. Check `project size . --summary --json` for the selected project. Confirm the authorized roots, target volume and protected paths. Limit process visibility with repeated `--pid` when only specific processes are in scope. This example checks one authorized process.
   ```sh
   sweep-pkg reclaim plan --root ./workspace --volume ./workspace --goal-bytes 30000000000 \
     --protect ./workspace/current --preserve-recent-days 30 --pid "$PID" --json
   ```
2. Read exclusions, the full selected set and the process scope. Uses outside that scope remain unknown. A protected, in-use, recently active or uncertain item stays out. Do not add directory sizes, separate plan totals or free space on other volumes. Report `estimated_met` as conditional, `shortfall` with the known bytes still needed, and `unknown` with the missing evidence. Never expand scope to reach the goal.
3. Plans cannot authorize cleanup. After any separately authorized change, compare same-volume checkpoints, protection checks and broken links. Report a new broken link even if verification exits zero. If integrity changes or net gain falls far short, stop and check open files, snapshots and concurrent writes.

## Independent task records

Use an existing evidence directory outside the scan root and the worktree. Choose fresh paths for each task. The controller must keep the baseline and any independent verification material out of the task's control. Record the scope before work starts. For a nested project, pass `--root` to identify the worktree. Use repeated `--pid` to limit process observation. The example assumes `../evidence` is protected and `$PID` identifies an authorized process.

```sh
sweep-pkg task begin --project . --id demo-1 --out ../evidence/demo-1-before.json --budget-bytes 1073741824 --pid "$PID" --json
sweep-pkg task inspect ../evidence/demo-1-before.json --json
sweep-pkg task finish ../evidence/demo-1-before.json --out ../evidence/demo-1-report.json --json
```

Reuse the same baseline after an interruption. Supply optional `--before-snapshot` and `--after-snapshot` together and repeat `--receipt` for separate records. For trusted controller records, supply the SHA-256 digests saved independently at operation time via `--receipt-sha256`. Never derive the expected digests from the untrusted inputs. The report flags evidence independence as unverified because the CLI cannot establish who else controls the files. Never infer removals from incomparable evidence. Distinguish `confirmed`, `observed_during_task` and `unattributed`. A shared path or a change during the task does not establish exclusive ownership. A budget warning authorizes no automatic action.

## Read-only targets

- Check `sweep-pkg --version` first. Target commands require 0.4.0 or newer. Omitting `--target` keeps the original local behavior.
- Only inspect an authorized local endpoint. For example, use `targets inspect docker:dev --docker-host "$SOCKET" --json` with an explicit `unix:///` socket URI. Images support metadata only. Use `targets inspect vm:dev --json` for an existing Lima Linux instance. Check state, limitations and evidence before proceeding. When using `targets list`, check both `targets` and `failures`.
- Running the existing interpreter and reading the named environment require separate authorization from inspecting metadata. Only after receiving that authorization, use `snapshot save dev.json --target docker:dev --docker-host "$SOCKET" --venv /opt/venv --allow-exec --strict --json`. For `host` or `vm:dev`, omit the socket and supply an absolute path in that target. Never start a target or retry a failed read on the host.
- Inspect the save summary and the saved `target_snapshot`. Check provider and environment coverage and `target.dependenciesComplete`. A failed scan does not establish that the environment is empty.
- For the same project role, use `compare host.json dev.json vm.json --role project-tests --json` on two or three files. Check each pair's `incomparable` before interpreting differences. Paths may vary. Never infer redundant installations across targets.
- To track one Docker instance over time, preview `targets register docker:dev --docker-host "$SOCKET" --json` before taking the baseline. Add `--apply` only with authorization to persist the local registration. Registration grants no execution rights. Use `snapshot diff` only when continuity is verifiable. Both comparisons run offline. Keep target snapshots out of local `doctor` and `graph` commands.

## Package management and migration

- Use `env add <path>` for a Python or Node environment or a workspace, and `env list --check --json` to verify it. Use `--no-registry` to ignore registrations.
- Inspect `duplicates --json` for dependents, PATH resolution, size and recommended instance IDs. Use `--no-size` when disk usage is unnecessary.
- Use `link check --scope <dir>` to inspect shadowing and broken links. Preview `link repair`, `link switch <formula>`, or `link relink --from <old> --to <new> --scope <dir>`.
- Preview native changes with `ops install <name> --provider <id>`, `ops upgrade`, `ops uninstall`, or `ops autoremove`. Review the plan before executing it with `--apply`. Add `--force` only when the caller authorizes overriding the reported guard.
- Use `manifest export packages.json` to save explicitly installed packages and registered environments. Use `--include-all` for the complete inventory. On the destination, run `manifest check packages.json --json`, then `manifest sync packages.json --json` for the dry-run plan. Restore missing environments and register them if discovery needs their paths.
- Sync installs missing packages. Add `--upgrade-mismatch` to upgrade differing versions and `--pin-versions` to pin missing pip, npm, Cargo and gem installs. After authorized `--apply`, inspect receipt status, before/after snapshots and diff. An incomplete or blocked receipt exits 1. Recheck the manifest to verify the destination.

## Canonical Provider IDs

Always use these exact IDs with `--provider <id>` (repeatable):

- `homebrew_formula` — Homebrew Formulae (`brew`)
- `homebrew_cask` — Homebrew Casks (`brew`)
- `npm` — npm Global (multi-environment: nvm, fnm, volta, mise, asdf, system)
- `pip` — Python packages (multi-environment: venv, pyenv, uv python, conda, mise, asdf, system)
- `gem` — Ruby Gems (`gem`)
- `cargo` — Cargo binaries (`cargo`)
- `uv_tool` — uv standalone CLI tools (`uv tool`)

## High-Signal Developer Space & Memory Commands (v0.2.0)

1. **One-shot developer disk triage (`reclaim`)**:
   - Aggregates orphan packages, Git worktrees (including T3/Codex/Cursor roots), project build artifacts, and package/AI caches with white-box `safety` (`safe` / `caution` / `protected`), `reasons`, and `suggestedCommand` — with nested-path deduplication so reclaimable totals are never double-counted:
     ```sh
     sweep-pkg reclaim --root ~/workspace --top 20 --json
     sweep-pkg reclaim --root ~/workspace --only-safe --no-packages --json
     ```
   - Treat ignored evidence, disk images, nested repositories, active caches and incomplete scans as unsafe. Never infer permission to delete from a missing `suggestedCommand`.
   - For a worktree you intend to keep, omit `--only-safe` and inspect `partialOptions` and `preservedPaths`. Never add `partialSafeBytes` to the whole-tree total.
   - For `reclaim` and `disk`, report `spaceAccounting.safeFootprintBytes` as directory usage. An omitted `estimatedImmediateReclaimBytes` means unknown. Check `volumeDiagnostics` and `reclaimConfidence`.
   - Use the summary for totals. Several items can refer to the same file. When available, explain `privateBytes`, conditional `reclaimableSharedBytes`, `retainedSharedBytes` and `unresolvedBytes` separately. Never sum these fields to fill a missing estimate. Read `confidenceReasons` for limits on clone coverage and cleanup scope.
   - For a specific selection, pass every path together to `sweep-pkg reclaim estimate --path ./dist --path ./node_modules --json`. Check `isComplete` and `warnings`. A selection has no safety grade and grants no permission to delete. Separate estimates can miss shared references.
   - Save checkpoints outside the measured paths. After separately authorized cleanup, verify read-only. Supply a second checkpoint instead of `--wait` for offline comparison.
     ```sh
     sweep-pkg reclaim checkpoint before.json --path ./dist --path ./node_modules --protect ./out --repo . --check-project . --json
     sweep-pkg reclaim verify before.json --strict --wait 30 --json
     ```
   - Check `isComplete` and `integrity.passed` even when the command succeeds. Strict mode reports failures before exiting 1. Compare `footprintReducedBytes` with each volume's `availableDeltaBytes`. If snapshots remain and free space barely increases, pause further cleanup and review `recommendations`.
   - When present, compare `baselineSpaceAccounting.estimatedImmediateReclaimBytes` with the same volume's immediate gain. `availableDeltaMinusEstimateBytes` is the signed gain minus the estimate. Preserve zero and leave missing values unknown.
   - Inspect `affectedProjects` even when integrity passes. Review sample links and suggest the listed `recoveryCommands` from each project root. Use `--check-project` on both checkpoints for offline comparisons. Offline verification cannot infer commands from live manifests.
2. **One-shot system memory & pressure snapshot (`memory`)**:
   ```sh
   sweep-pkg memory --top 10 --json
   sweep-pkg memory --top 0 --json   # skip ps process enumeration
   ```
3. **Git repository & AI worktree safety audit (`worktrees`)**:
   - Read-only (`GIT_OPTIONAL_LOCKS=0`), checks untracked files, merge status vs default branch, unpushed commits, `prunable` registrations, and external-drive symlinks:
     ```sh
     sweep-pkg worktrees --root ~/workspace --only-reclaimable --json
     sweep-pkg worktrees --root ./repo --no-ai-roots --stale-days 7 --json
     ```
   - For orphan worktrees, inspect `duplicateAnalysis` and its completeness before comparing copies. Even identical orphans require review.
4. **Project build artifacts (`artifacts`) & package/AI caches (`caches`)**:
   ```sh
   sweep-pkg artifacts --root ~/workspace --stale-days 14 --json
   sweep-pkg caches --category all --json
   sweep-pkg caches --category ai_cache --json
   ```
   - Review npx cache keys individually for active processes. For versioned pnpm stores, suggest `pnpm store prune` only for a safe entry matching the active major version.
5. **Semantic disk tree for Treemap / directory triage (`disk`)**:
   - Single-pass `lstat` + inode-deduplicated tree with 8 semantic categories (`package`, `package_cache`, `ai_cache`, `ai_data`, `build_artifact`, `git_worktree`, `git_object`, `general`) and exact byte-conserving sibling folding:
     ```sh
     sweep-pkg disk ~/workspace/my-project --max-depth 2 --top-children 10 --json
     ```
6. **Dependency graph export (`graph`)**:
   - Exports `nodes`, `edges` (`depends_on`, `duplicate_of`), `clusters`, and verified cross-ecosystem `clusterLinks` (`runtime_provides`), or diffs two snapshots:
     ```sh
     sweep-pkg graph --provider homebrew_formula --provider pip --no-size --json
     sweep-pkg graph --diff before.json after.json --json
     ```

## High-Signal Package Patterns (Save Context & Latency)

1. **Isolate specific virtual environments (`--only-env-path`)**:
   ```sh
   sweep-pkg list --provider pip --env-path ./projA/.venv --only-env-path --json
   sweep-pkg duplicates --provider pip --env-path ./projA/.venv --env-path ./projB/.venv --only-env-path --json
   ```
2. **Get package counts without dumping full lists (`list --summary`)**:
   ```sh
   sweep-pkg list --summary --provider homebrew_formula --provider uv_tool --json
   ```
3. **Query a single package's disk attribution (`size <package>`)**:
   ```sh
   sweep-pkg size openjdk@17 --provider homebrew_formula --json
   sweep-pkg size --provider homebrew_formula --sort exclusive --top 5 --json
   ```
4. **Check removal risk (`deps <package>`) & broken paths (`doctor`)**:
   ```sh
   sweep-pkg deps openssl@4 --provider homebrew_formula --json
   sweep-pkg doctor --current-env-only --json
   sweep-pkg doctor --snapshot ./before.json --json
   ```

## Task Audit Workflow (Before / After Snapshot Diff)

```sh
# 1. Capture before snapshot
sweep-pkg snapshot save before.json --provider pip --env-path ./.venv --only-env-path --json

# 2. Execute the task that modifies packages

# 3. Capture after snapshot with identical scope
sweep-pkg snapshot save after.json --provider pip --env-path ./.venv --only-env-path --json

# 4. Diff snapshots or export a diff graph
sweep-pkg snapshot diff before.json after.json --json
sweep-pkg graph --diff before.json after.json --json
```

## JSON & Exit-Code Gotchas

For `project`, `system`, `reclaim plan` and `task`, inspect `coverage`, `gaps`, `summary` and `blockerCodes` even on exit 0. Use `--summary` to start, then retrieve the full evidence. A complete report can identify a blocker. Partial reports default to exit 0 and return 1 after output with `--strict`. Unavailable results return 1. Invalid arguments return 2.

- **Exit code `0` means the command completed**, even when:
  - A provider failed or returned incomplete data (unless `--strict` is passed, which exits `1` after printing output);
  - `doctor` found broken paths — always inspect `summary.issueCount`;
  - `snapshot diff` found changes or `incomparable` environments — inspect `summary.added`, `summary.removed`, `summary.changed`, and `summary.incomparable`;
  - `worktrees` / `artifacts` / `caches` / `reclaim` found `caution` items — always respect `safety` (`safe` vs `caution` vs `protected`) and `reasons` before suggesting deletion.
- **Exit code `1`**: runtime error (unreadable/invalid snapshot, unsupported `schemaVersion > 2`, or `--strict` failure).
- **Exit code `2`**: invalid CLI usage (unknown `--provider`, missing `--env-path`, negative `--top`/`--stale-days`/`--max-depth`, conflicting flags).
- **Environment key naming (v2 schema)**:
  - `list`, `search`, `snapshot`, `graph`: package items use `environmentId` (matching `environments[].id`).
  - `deps`, `duplicates`, `doctor`, `size`, `snapshot diff`: items use `environment`.
