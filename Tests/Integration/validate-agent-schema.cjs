// Optional development check. Requires an existing Ajv 8 installation, never downloads one.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const Ajv = require("ajv/dist/2020");
const schema = require("../../doc/spec/agent-v2.schema.json");
const validate = new Ajv({ strict: true }).compile(schema);
const dir = process.argv[2];
assert(dir, "Pass the sample directory produced by agent_smoke.py --samples");
const examples = fs.readdirSync(dir).filter(name => name.endsWith(".json")).map(name => {
  const value = JSON.parse(fs.readFileSync(path.join(dir, name), "utf8"));
  if (!validate(value)) {
    const errors = validate.errors.filter(error => error.keyword !== "const").slice(-12);
    throw new Error(name + ": " + JSON.stringify(errors));
  }
  assert(validate({ ...value, futureField: true }), "Additive fields must be accepted");
  return value;
});
const reports = examples.filter(value => value.kind === "resource_report");
const documents = new Set(reports.map(item => item.document.kind));
assert.equal(documents.size, 6);
assert(examples.some(value => value.kind === "agent_capabilities"));
const codes = new Set(examples.filter(value => value.kind === "agent_diagnostic").map(value => value.code));
for (const code of ["partial", "unavailable", "integrity_failed", "invalid_arguments", "report_failed", "cancelled"]) {
  assert(codes.has(code), "Missing runtime diagnostic " + code);
}
assert(reports.some(value => value.coverage === "partial"));
assert(reports.some(value => value.coverage === "unavailable"));
let negatives = 0;
function reject(example, modify) {
  const value = JSON.parse(JSON.stringify(example));
  modify(value);
  assert(!validate(value), "Accepted invalid example " + String(modify));
  negatives++;
}
for (const report of reports) {
  reject(report, x => { x.executionAllowed = true; });
  reject(report, x => { x.phase = x.phase === "scan" ? "preview" : "scan"; });
  reject(report, x => { x.document.schemaVersion = 3; });
  reject(report, x => { delete x.gaps; });
}
const capabilities = examples.find(x => x.kind === "agent_capabilities");
const previous = { ...capabilities };
delete previous.localMetadata;
assert(validate(previous), "The earlier v2 capability object must remain valid");
assert(capabilities.localMetadata, "The current CLI should advertise local metadata");
reject(capabilities, x => { x.localMetadata.launchesPackageManagers = true; });
reject(capabilities, x => { x.localMetadata.inspectsRunningProcesses = true; });
reject(capabilities, x => { x.localMetadata.graphProviders = []; });
reject(capabilities, x => { x.localMetadata.commands.push(x.localMetadata.commands[0]); });
reject(capabilities, x => { delete x.localMetadata.graphSkipSizeFlag; });
const ofKind = name => reports.find(x => x.document.kind === name);
reject(ofKind("disk"), x => { x.document.root.id = "host:fold:" + "a".repeat(32); });
reject(ofKind("graph"), x => { x.document.edges[0].kind = "runtime_provides"; });
reject(ofKind("reclaim_plan"), x => { x.document.executionAllowed = true; });
reject(ofKind("reclaim_verification"), x => { delete x.document.integrity.passed; });
reject(examples.find(x => x.kind === "agent_diagnostic"), x => { x.exitCode = 17; });
const scan = reports.find(x => x.document.kind === "project_size" && x.document.resources.length);
reject(scan, x => { x.document.resources[0].resourceID = x.document.resources[0].id; });
reject(scan, x => { x.document.coverage = "partial"; });
reject(ofKind("reclaim_estimate"), x => { delete x.document.targets[0].resourceID; });
reject(ofKind("reclaim_verification"), x => { delete x.document.targetDeltas[0].resourceID; });
console.log("Agent schema passed", examples.length, "examples and rejected", negatives, "invalid variants.");
