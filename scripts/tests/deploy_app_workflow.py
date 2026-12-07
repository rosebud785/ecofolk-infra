#!/usr/bin/env python3
"""Helper for test_deploy_app_tasks.sh (ecofolk#1500, ecofolk#1417). Reads .github/workflows/deploy-app.yml.

  deploy_app_workflow.py step <workflow.yml> <job> <step-name-prefix>   print that step's `run:` block
  deploy_app_workflow.py check <workflow.yml>                           the structural rules; prints one line per
                                                                        violation and exits 1 if there is any
Run with `python3 -I`. PyYAML is on the runner and is what the guard (check-workflow-permissions.py) already uses.
"""
import re
import sys

import yaml


def load(path):
    with open(path, encoding="utf-8") as fh:
        return yaml.safe_load(fh)


def step_run(doc, job, prefix):
    hits = [s["run"] for s in doc["jobs"][job]["steps"] if s.get("name", "").startswith(prefix) and "run" in s]
    if len(hits) != 1:
        sys.exit(f"expected exactly one step '{prefix}' with a run block in job {job}, found {len(hits)}")
    return hits[0]


INVITE_JOBS = ("invite-add", "invite-count")
DEPLOY_JOBS = ("resolve", "build", "tools", "deploy")
ADDR_USE = re.compile(r"\b(echo|printf)\b[^\n]*(\bADDR\b|INVITE_ADDRESS)")
ERR_PRINT = re.compile(r"\b(cat|echo|printf)\b[^\n]*(\$\{?err\b|execute\.err)")
FORBIDDEN_FLAGS = re.compile(r"--set-|--update-|--service-account|\bjobs update\b|\bservices? update\b")


def check(doc):
    bad = []
    jobs = doc["jobs"]
    inputs = doc[True]["workflow_dispatch"]["inputs"]  # PyYAML reads the key `on` as True
    if inputs["sha"].get("required") is not False:
        bad.append("input sha must be required: false")
    if inputs["task"]["options"] != ["deploy", "invite-count", "invite-add"] or inputs["task"].get("default") != "deploy":
        bad.append("input task must be a choice of deploy, invite-count, invite-add, default deploy")
    for j in DEPLOY_JOBS:
        if "inputs.task == 'deploy'" not in jobs[j]["if"]:
            bad.append(f"job {j} must run only for task == 'deploy'")
    for j in INVITE_JOBS:
        cond = jobs[j]["if"]
        for term in ("github.ref == 'refs/heads/main'", "github.ref_protected", "inputs.env == 'dev'", f"inputs.task == '{j}'"):
            if term not in cond:
                bad.append(f"job {j}: if must contain {term}")
        if jobs[j].get("environment") != "gcp-${{ inputs.env }}":
            bad.append(f"job {j}: environment must be gcp-${{{{ inputs.env }}}}")
        if jobs[j].get("permissions") != {"id-token": "write", "contents": "read"}:
            bad.append(f"job {j}: permissions must be exactly id-token write + contents read")
        for s in jobs[j]["steps"]:
            uses = s.get("uses", "")
            run = s.get("run", "")
            if "checkout" in uses:
                bad.append(f"job {j}: must not check anything out")
            if re.search(r"\b(npm|npx|yarn|pnpm)\b", run):
                bad.append(f"job {j}: must not run npm/npx")
            # the one allowed mention: the runner command that masks the address, on its own line
            if ADDR_USE.search(re.sub(r'(?m)^\s*echo "::add-mask::\$ADDR"\s*$', "", run)):
                bad.append(f"job {j}: a run block echoes or prints the address")
            if "--command" in run:
                bad.append(f"job {j}: `jobs execute` takes no --command flag")
            if FORBIDDEN_FLAGS.search(run):
                bad.append(f"job {j}: a run block passes a --set-*/--update-*/--service-account flag or updates a job")
            if re.search(r"\bset -[a-z]*x", run):
                bad.append(f"job {j}: set -x would trace the address")
    if "invite-add" in jobs:
        add_runs = "\n".join(s.get("run", "") for s in jobs["invite-add"]["steps"])
        if "logging read" in add_runs:
            bad.append("job invite-add must not read the CLI's log (it carries the masked address)")
        if ERR_PRINT.search(add_runs):
            bad.append("job invite-add must not print gcloud's stderr (it can echo the address)")
    count_text = yaml.safe_dump(jobs["invite-count"])
    if "INVITE_ADDRESS" in count_text:
        bad.append("job invite-count must not reference INVITE_ADDRESS")
    refused = jobs.get("invite-refused", {})
    if refused.get("environment") or (refused.get("permissions") or {}).get("id-token"):
        bad.append("job invite-refused must have no environment and no id-token")
    return bad


def main():
    cmd, path = sys.argv[1], sys.argv[2]
    doc = load(path)
    if cmd == "step":
        sys.stdout.write(step_run(doc, sys.argv[3], sys.argv[4]))
    elif cmd == "check":
        bad = check(doc)
        for line in bad:
            print(line)
        sys.exit(1 if bad else 0)
    else:
        sys.exit("usage: step|check")


if __name__ == "__main__":
    main()
