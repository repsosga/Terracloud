#!/usr/bin/env python3
"""
GitHub configuration of TerraCloud: check, or (re)create (L9, gap #2 of the
dependency map). This configuration lives in GitHub, not in the repository:
without it, the workflows cannot authenticate to Azure.

Covers:
  - the deployment environments used by the federated credentials
    (`governance`, `Plan reviewer`) and their branch policy;
  - the repository variables and secrets used by the workflows. Secret values
    are never readable: they are computed from Azure and from the administrator;
  - the Actions settings (allowed actions, default token permissions);
  - the OIDC subject template (immutable subject format), checked against the
    prefix expected by bootstrap/create-ci-identities.py.
Not covered: branch protection and rulesets (not available on the Free plan for
a private repository).

Modes:
  (no argument)  check only: changes nothing, reports missing items and drift.
  --create       creates the missing environments, variables and secrets, and
                 applies the expected repository settings. Never deletes and
                 never overwrites an existing environment, variable or secret.
  --sync-values  (re)writes every variable and secret with the value computed
                 from Azure: use it after the CI identities were recreated
                 (new client IDs). Needs ALERT_EMAIL for ALERT_EMAIL_ADDRESS.

Run manually by an administrator, from the repository root, signed in with both
`gh` (repository administrator) and `az` (user account).
Output: evidence/github-config-<timestamp>/ (ignored by Git), sealed read-only.
Exit code: 0 = compliant, 3 = missing items or drift found.
"""
import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import urllib.parse
from datetime import datetime, timezone

# --- Expected configuration (measured on 2026-12-14) -------------------------------
DEFAULT_REPO = "repsosga/Terracloud"
IDENTITY_SCRIPT = "bootstrap/create-ci-identities.py"

# Environment -> deployment branch policy (None: any branch). No protection rule other
# than the branch policy itself.
ENVIRONMENTS = {
    "governance": None,
    "Plan reviewer": {"protected_branches": True, "custom_branch_policies": False},
}
# Items that differ from the target but are already tracked: reported, not failed.
KNOWN = {"environment AZURE": "orphan environment, tracked in docs/backlog.md"}

# Name -> where the value comes from.
REPO_VARIABLES = {"AZURE_PLAN_CLIENT_ID": ("app", "app-lp-tc-ci-plan")}
REPO_SECRETS = {
    "AZURE_CLIENT_ID": ("app", "app-lp-tc-ci"),
    "AZURE_GOVERNANCE_CLIENT_ID": ("app", "app-lp-tc-ci-governance"),
    "AZURE_SUBSCRIPTION_ID": ("subscription",),
    "AZURE_TENANT_ID": ("tenant",),
    "ALERT_EMAIL_ADDRESS": ("env", "ALERT_EMAIL"),
}

# Repository settings: (API path, expected values, keys sent when applying them).
SETTINGS = [
    ("actions/permissions", {"enabled": True, "allowed_actions": "all", "sha_pinning_required": False},
     ("enabled", "allowed_actions")),
    ("actions/permissions/workflow", {"default_workflow_permissions": "read",
                                      "can_approve_pull_request_reviews": False},
     ("default_workflow_permissions", "can_approve_pull_request_reviews")),
    ("actions/oidc/customization/sub", {"use_default": True, "use_immutable_subject": True},
     ("use_default", "use_immutable_subject")),
]

# --- Helpers -----------------------------------------------------------------------
GUID = r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"


def ts():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def redact(text):
    return re.sub(GUID, lambda m: m.group(0)[:8] + "…", text)


def stop(message):
    sys.exit(f"STOP: {message}")


def run(cmd, stdin=None, check=True):
    """Run a command; return parsed JSON ({} when empty), or None on failure with check=False."""
    result = subprocess.run(cmd, input=stdin, capture_output=True, text=True)
    if result.returncode != 0:
        if check:
            stop(f"{' '.join(cmd[:4])} failed:\n{result.stderr.strip()}")
        return None
    return json.loads(result.stdout) if result.stdout.strip() else {}


def gh_api(path, method="GET", body=None, check=True):
    cmd = ["gh", "api", "-X", method, path]
    if body is not None:
        cmd += ["--input", "-"]
    return run(cmd, stdin=json.dumps(body) if body is not None else None, check=check)


class Report:
    STATUSES = ("OK", "CREATED", "UPDATED", "KNOWN", "MISSING", "DRIFT")

    def __init__(self):
        self.lines = []
        self.counts = dict.fromkeys(self.STATUSES, 0)

    def __call__(self, status, message):
        line = redact(f"{ts()} {status:<8} {message}")
        print(line)
        self.lines.append(line)
        self.counts[status] += 1


# --- Main --------------------------------------------------------------------------
def main():
    parser = argparse.ArgumentParser(description="Check or (re)create the GitHub configuration of TerraCloud.")
    parser.add_argument("--repo", default=DEFAULT_REPO, help=f"owner/name (default {DEFAULT_REPO})")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--create", action="store_true", help="create missing items, apply settings")
    group.add_argument("--sync-values", action="store_true", help="rewrite every variable and secret")
    args = parser.parse_args()
    repo = args.repo
    mode = "create" if args.create else "sync-values" if args.sync_values else "check"
    writes = mode != "check"

    top = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True).stdout.strip()
    if top != os.getcwd():
        stop("Run this script from the repository root.")
    if subprocess.run(["gh", "auth", "status"], capture_output=True).returncode != 0:
        stop("gh is not signed in.")
    account = run(["az", "account", "show", "-o", "json"])
    if account["user"]["type"] != "user":
        stop("Azure CLI is not signed in with a user account.")
    match = re.search(r'^GITHUB_SUBJECT_PREFIX = "([^"]+)"', open(IDENTITY_SCRIPT).read(), re.M)
    if not match:
        stop(f"GITHUB_SUBJECT_PREFIX not found in {IDENTITY_SCRIPT}.")
    expected_prefix = match.group(1)

    cache = {}

    def value(source):
        """Compute the value of a variable or secret (lazily: ALERT_EMAIL is only needed to write)."""
        if source in cache:
            return cache[source]
        kind = source[0]
        if kind == "app":
            ids = run(["az", "ad", "app", "list", "--filter", f"displayName eq '{source[1]}'",
                       "--query", "[].appId", "-o", "json"])
            if len(ids) != 1:
                stop(f"{len(ids)} applications named {source[1]}: run {IDENTITY_SCRIPT} first.")
            result = ids[0]
        elif kind == "subscription":
            result = account["id"]
        elif kind == "tenant":
            result = account["tenantId"]
        else:
            result = os.environ.get(source[1], "")
            if not result:
                stop(f"Set {source[1]} for this run, e.g. {source[1]}=you@domain {sys.argv[0]} --{mode}")
            if re.search(r"example|exemple", result, re.I):
                stop(f"{source[1]} looks like a placeholder address: {result}")
        cache[source] = result
        return result

    def set_secret(name, secret):
        # The value goes through stdin, never on the command line.
        run(["gh", "secret", "set", name, "--repo", repo], stdin=secret)

    # Fail before any write if the administrator's address will be needed and is not usable.
    existing_secrets = {x["name"] for x in gh_api(f"repos/{repo}/actions/secrets").get("secrets", [])}
    if mode == "sync-values" or (mode == "create" and "ALERT_EMAIL_ADDRESS" not in existing_secrets):
        value(REPO_SECRETS["ALERT_EMAIL_ADDRESS"])

    print(f"Mode:         {mode}")
    print(f"Repository:   {repo}")
    print(f"Subscription: {account['name']}")
    if input("Continue? [y/N] ").strip() != "y":
        stop("Cancelled.")

    out = f"evidence/github-config-{datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')}"
    if os.path.exists(out):
        stop(f"{out} already exists: wait one second and run again.")
    os.makedirs(out)
    log = Report()
    log("OK", f"Started, mode {mode}")

    # --- 1. Environments -----------------------------------------------------------
    environments = {e["name"]: e for e in gh_api(f"repos/{repo}/environments").get("environments", [])}
    for name, policy in ENVIRONMENTS.items():
        enc = urllib.parse.quote(name)
        env = environments.pop(name, None)
        if env is None:
            if mode == "create":
                gh_api(f"repos/{repo}/environments/{enc}", "PUT", {"deployment_branch_policy": policy})
                log("CREATED", f"environment {name} (branch policy: {policy})")
            else:
                log("MISSING", f"environment {name}")
            continue
        rules = sorted(r["type"] for r in env.get("protection_rules") or [])
        expected_rules = ["branch_policy"] if policy else []
        current_policy = env.get("deployment_branch_policy")
        if rules != expected_rules:
            log("DRIFT", f"environment {name}: protection rules {rules}, expected {expected_rules}")
        if (policy is None and current_policy is not None) or (
                policy is not None and {k: (current_policy or {}).get(k) for k in policy} != policy):
            log("DRIFT", f"environment {name}: branch policy {current_policy}, expected {policy}")
        else:
            log("OK", f"environment {name}: branch policy {policy}")
        for kind in ("variables", "secrets"):
            items = gh_api(f"repos/{repo}/environments/{enc}/{kind}").get(kind, [])
            if items:
                log("DRIFT", f"environment {name}: unexpected {kind} {[i['name'] for i in items]}")
    for name in environments:
        key = f"environment {name}"
        if key in KNOWN:
            log("KNOWN", f"{key}: {KNOWN[key]}")
        else:
            log("DRIFT", f"unexpected {key}")

    # --- 2. Repository variables ---------------------------------------------------
    variables = {v["name"]: v["value"] for v in gh_api(f"repos/{repo}/actions/variables").get("variables", [])}
    for name, source in REPO_VARIABLES.items():
        want = value(source)
        have = variables.pop(name, None)
        if have == want:
            log("OK", f"variable {name} matches Azure")
        elif have is not None and mode == "sync-values":
            gh_api(f"repos/{repo}/actions/variables/{name}", "PATCH", {"name": name, "value": want})
            log("UPDATED", f"variable {name}")
        elif have is not None:
            log("DRIFT", f"variable {name} differs from Azure (run with --sync-values after an identity rebuild)")
        elif writes:
            gh_api(f"repos/{repo}/actions/variables", "POST", {"name": name, "value": want})
            log("CREATED", f"variable {name}")
        else:
            log("MISSING", f"variable {name}")
    for name in variables:
        log("DRIFT", f"unexpected repository variable {name}")

    # --- 3. Repository secrets (names only: values are never readable) --------------
    secrets = {s["name"] for s in gh_api(f"repos/{repo}/actions/secrets").get("secrets", [])}
    for name, source in REPO_SECRETS.items():
        present = name in secrets
        secrets.discard(name)
        if mode == "sync-values":
            set_secret(name, value(source))
            log("UPDATED" if present else "CREATED", f"secret {name}")
        elif present:
            log("OK", f"secret {name} present (value not readable)")
        elif mode == "create":
            set_secret(name, value(source))
            log("CREATED", f"secret {name}")
        else:
            log("MISSING", f"secret {name}")
    for name in secrets:
        log("DRIFT", f"unexpected repository secret {name}")

    # --- 4. Repository settings ----------------------------------------------------
    for path, expected, keys in SETTINGS:
        current = gh_api(f"repos/{repo}/{path}")
        diffs = {k: current.get(k) for k, v in expected.items() if current.get(k) != v}
        if not diffs:
            log("OK", f"setting {path}")
        elif mode == "create":
            gh_api(f"repos/{repo}/{path}", "PUT", {k: expected[k] for k in keys})
            log("UPDATED", f"setting {path}: was {diffs}")
        else:
            log("DRIFT", f"setting {path}: {diffs}, expected {expected}")

    # --- 5. OIDC subject prefix vs federated credentials ------------------------------
    prefix = gh_api(f"repos/{repo}/actions/oidc/customization/sub").get("sub_claim_prefix")
    if prefix == expected_prefix:
        log("OK", f"OIDC subject prefix {prefix} matches {IDENTITY_SCRIPT}")
    else:
        log("DRIFT", f"OIDC subject prefix is {prefix}, the federated credentials expect {expected_prefix}: "
                     f"update GITHUB_SUBJECT_PREFIX and run {IDENTITY_SCRIPT} --create")

    log("OK", "Result: " + ", ".join(f"{k} {v}" for k, v in log.counts.items() if k != "OK"))
    with open(f"{out}/timeline.txt", "w") as f:
        f.write("\n".join(log.lines) + "\n")
    with open(f"{out}/summary.json", "w") as f:
        json.dump({"mode": mode, "repository": repo, "counts": log.counts}, f, indent=2)
    with open(f"{out}/SHA256SUMS", "w") as f:
        for file in ("summary.json", "timeline.txt"):
            f.write(f"{hashlib.sha256(open(f'{out}/{file}', 'rb').read()).hexdigest()}  {file}\n")
    for file in os.listdir(out):
        os.chmod(f"{out}/{file}", 0o444)
    os.chmod(out, 0o555)
    print(f"\nEvidence sealed in {out}")
    sys.exit(3 if log.counts["MISSING"] or log.counts["DRIFT"] else 0)


if __name__ == "__main__":
    main()