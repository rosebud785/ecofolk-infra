#!/usr/bin/env python3
"""Helper for test_deploy_app_tasks.sh (ecofolk#1417). Reads .github/workflows/deploy-app.yml.

  deploy_app_workflow.py step <workflow.yml> <job> <step-name-prefix>   print that step's `run:` block
Run with `python3 -I`. PyYAML is on the runner and is what the guard (check-workflow-permissions.py) already uses.
"""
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


def main():
    if sys.argv[1] != "step":
        sys.exit("usage: step <workflow.yml> <job> <step-name-prefix>")
    sys.stdout.write(step_run(load(sys.argv[2]), sys.argv[3], sys.argv[4]))


if __name__ == "__main__":
    main()
