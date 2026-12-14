#!/usr/bin/env python3
"""
CI identities of TerraCloud: check, or (re)create (L9, gap #3 of the dependency map).

Covers the three GitHub Actions identities (app-lp-tc-ci, app-lp-tc-ci-plan,
app-lp-tc-ci-governance):
  - the Entra ID applications and their service principals (no secret, no
    certificate, no API permission);
  - their federated credentials (GitHub OIDC);
  - the five custom roles, defined in bootstrap/terraform-*.json;
  - the eight role assignments that no Terraform root declares.
The five role assignments declared in bootstrap/*.tf are only checked: Terraform
owns them.

Modes:
  (no argument)  check only: changes nothing, reports missing items, pending
                 items and drift.
  --create       creates the missing items whose prerequisites exist. Never
                 modifies or deletes an existing item: drift is only reported.
                 Re-run it after each rebuild step: items whose scope does not
                 exist yet (dev resource group, registry, web app identity) are
                 reported as PENDING.

Run manually by an administrator, never from the CI, from the repository root.
Output: evidence/ci-identities-<timestamp>/ (ignored by Git), sealed read-only.
Exit code: 0 = compliant, 3 = missing, pending or drift found.
"""
import argparse
import glob
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
from datetime import datetime, timezone

# --- Expected configuration (measured on 2026-12-14) -------------------------------
GITHUB_SUBJECT_PREFIX = "repo:repsosga@65459868/Terracloud@1335438826"
GITHUB_ISSUER = "https://token.actions.githubusercontent.com"
AUDIENCE = "api://AzureADTokenExchange"

DEV_RG = "rg-lp-tc-d-gwc-001"
STATE_RG = "rg-lp-tc-state-gwc-001"
UAI_NAME = "id-lp-tc-d-gwc-001"
ROLE_FILES = "bootstrap/terraform-*.json"
CONDITION_FILE = "bootstrap/ci-dev-role-condition.txt"
UAI_PLACEHOLDER = "<UAI_PRINCIPAL_ID>"
TFVARS_FILE = "bootstrap/ci.auto.tfvars"

# Application -> federated credentials (name, subject suffix after the repository prefix).
APPS = {
    "app-lp-tc-ci": [
        ("gh-env-plan-reviewer-immutable", "environment:Plan reviewer"),
        ("github-main", "ref:refs/heads/main"),
    ],
    "app-lp-tc-ci-plan": [
        ("gh-main-immutable", "ref:refs/heads/main"),
        ("github-pr", "pull_request"),
    ],
    "app-lp-tc-ci-governance": [
        ("gh-env-governance-immutable", "environment:governance"),
    ],
}

# (application, role, scope key, owner). owner "script": created here;
# owner "terraform": declared in bootstrap/*.tf, checked only.
ASSIGNMENTS = [
    ("app-lp-tc-ci", "Storage Blob Data Contributor", "state:tfstate", "script"),
    ("app-lp-tc-ci", "TerraCloud Terraform RG Manager", "subscription", "script"),
    ("app-lp-tc-ci", "AcrPush", "acr", "script"),
    ("app-lp-tc-ci", "TerraCloud Terraform Dev Resource Manager", "dev-rg", "script"),
    ("app-lp-tc-ci", "Managed Identity Operator", "uai", "terraform"),
    ("app-lp-tc-ci-plan", "Reader", "dev-rg", "script"),
    ("app-lp-tc-ci-plan", "TerraCloud Terraform Dev Plan Reader", "dev-rg", "script"),
    ("app-lp-tc-ci-plan", "Storage Blob Data Reader", "state:tfstate", "script"),
    ("app-lp-tc-ci-plan", "TerraCloud Terraform Policy Plan Reader", "subscription", "script"),
    ("app-lp-tc-ci-plan", "Storage Blob Data Reader", "state:tfstate-governance", "terraform"),
    ("app-lp-tc-ci-governance", "TerraCloud Terraform Policy Manager", "subscription", "terraform"),
    ("app-lp-tc-ci-governance", "Storage Blob Data Contributor", "state:tfstate-governance", "terraform"),
    ("app-lp-tc-ci-governance", "Reader", "dev-rg", "terraform"),
]
ABAC_ROLE = "TerraCloud Terraform Dev Resource Manager"   # the only assignment with a condition
TFVARS = {
    "app-lp-tc-ci": "ci_sp_object_id",
    "app-lp-tc-ci-plan": "plan_sp_object_id",
    "app-lp-tc-ci-governance": "governance_sp_object_id",
}

# --- Helpers -----------------------------------------------------------------------
GUID = r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"


def ts():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def redact(text):
    text = re.sub(r"/subscriptions/" + GUID, "/subscriptions/<SUB>", text, flags=re.I)
    return re.sub(GUID, lambda m: m.group(0)[:8] + "…", text)


def stop(message):
    sys.exit(f"STOP: {message}")


def az(*args, check=True):
    """Run an Azure CLI command and return its JSON output (None if empty or failed with check=False)."""
    result = subprocess.run(["az", *args, "-o", "json"], capture_output=True, text=True)
    if result.returncode != 0:
        if check:
            stop(f"az {' '.join(args)} failed:\n{result.stderr.strip()}")
        return None
    return json.loads(result.stdout) if result.stdout.strip() else None


def norm(text):
    return re.sub(r"\s+", "", text or "").casefold()


class Report:
    STATUSES = ("OK", "CREATED", "MISSING", "PENDING", "DRIFT")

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
    parser = argparse.ArgumentParser(description="Check or (re)create the CI identities of TerraCloud.")
    parser.add_argument("--create", action="store_true", help="create the missing items")
    create = parser.parse_args().create
    mode = "create" if create else "check"

    top = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True).stdout.strip()
    if top != os.getcwd():
        stop("Run this script from the repository root.")
    condition_template = open(CONDITION_FILE).read()
    if condition_template.count(UAI_PLACEHOLDER) != 2:
        stop(f"{CONDITION_FILE} must contain the placeholder {UAI_PLACEHOLDER} twice (write and delete clauses).")
    account = az("account", "show")
    if account["user"]["type"] != "user":
        stop("Azure CLI is not signed in with a user account.")

    print(f"Mode:         {mode}")
    print(f"Subscription: {account['name']}")
    print(f"Identities:   {', '.join(APPS)}")
    if input("Continue? [y/N] ").strip() != "y":
        stop("Cancelled.")

    out = f"evidence/ci-identities-{datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')}"
    if os.path.exists(out):
        stop(f"{out} already exists: wait one second and run again.")
    os.makedirs(out)
    log = Report()
    log("OK", f"Started, mode {mode}")

    # --- Context: scopes that may not exist yet during a rebuild -------------------
    sub = account["id"]
    sub_scope = f"/subscriptions/{sub}"
    dev_rg_scope = f"{sub_scope}/resourceGroups/{DEV_RG}"
    state_account = f"lptcstategwc001{sub[-6:]}"
    dev_rg_exists = bool(az("group", "exists", "-n", DEV_RG))
    acr_id = az("acr", "list", "-g", DEV_RG, "--query", "[0].id") if dev_rg_exists else None
    uai = az("identity", "show", "-g", DEV_RG, "-n", UAI_NAME,
             "--query", "{id:id, principalId:principalId}", check=False) if dev_rg_exists else None

    def resolve(key):
        """Return (scope, reason it is not available yet)."""
        if key == "subscription":
            return sub_scope, None
        if key == "dev-rg":
            return (dev_rg_scope, None) if dev_rg_exists else (None, f"resource group {DEV_RG} does not exist yet")
        if key == "acr":
            return (acr_id, None) if acr_id else (None, "container registry does not exist yet")
        if key == "uai":
            return (uai["id"], None) if uai else (None, f"identity {UAI_NAME} does not exist yet")
        container = key.split(":", 1)[1]
        scope = (f"{sub_scope}/resourceGroups/{STATE_RG}/providers/Microsoft.Storage/storageAccounts/"
                 f"{state_account}/blobServices/default/containers/{container}")
        exists = az("storage", "container-rm", "show", "-g", STATE_RG, "--storage-account", state_account,
                    "-n", container, check=False) is not None
        return (scope, None) if exists else (None, f"state container {container} does not exist yet "
                                                   "(run bootstrap/create-state-backend.sh)")

    # --- 1. Applications, service principals, federated credentials ----------------
    identities = {}   # application -> {"appId", "spId"}
    for name, credentials in APPS.items():
        # Exact match: --display-name filters with startswith, so app-lp-tc-ci would also match -plan and -governance.
        apps = az("ad", "app", "list", "--filter", f"displayName eq '{name}'", "--query",
                  "[].{appId:appId, secrets:length(passwordCredentials), certs:length(keyCredentials), "
                  "api:length(requiredResourceAccess)}")
        if len(apps) > 1:
            log("DRIFT", f"{name}: {len(apps)} applications share this name, skipped")
            continue
        if apps:
            app_id = apps[0]["appId"]
            log("OK", f"{name}: application exists (client {app_id})")
            for field, label in (("secrets", "client secret"), ("certs", "certificate"), ("api", "API permission")):
                if apps[0][field]:
                    log("DRIFT", f"{name}: {apps[0][field]} {label}(s), expected none")
        elif create:
            app_id = az("ad", "app", "create", "--display-name", name, "--sign-in-audience", "AzureADMyOrg",
                        "--query", "appId")
            log("CREATED", f"{name}: application created (client {app_id})")
        else:
            log("MISSING", f"{name}: application")
            continue

        sp_id = az("ad", "sp", "show", "--id", app_id, "--query", "id", check=False)
        if sp_id:
            log("OK", f"{name}: service principal exists")
        elif create:
            sp_id = az("ad", "sp", "create", "--id", app_id, "--query", "id")
            log("CREATED", f"{name}: service principal created")
        else:
            log("MISSING", f"{name}: service principal")
        identities[name] = {"appId": app_id, "spId": sp_id}

        existing = {c["name"]: c for c in az("ad", "app", "federated-credential", "list", "--id", app_id) or []}
        for cred_name, suffix in credentials:
            subject = f"{GITHUB_SUBJECT_PREFIX}:{suffix}"
            current = existing.pop(cred_name, None)
            if current:
                if (current["subject"], current["issuer"], current["audiences"]) != (subject, GITHUB_ISSUER, [AUDIENCE]):
                    log("DRIFT", f"{name}: federated credential {cred_name} is {current['subject']} "
                                 f"({current['issuer']}, {current['audiences']}), expected {subject}")
                else:
                    log("OK", f"{name}: federated credential {cred_name}")
            elif create:
                params = {"name": cred_name, "issuer": GITHUB_ISSUER, "subject": subject, "audiences": [AUDIENCE]}
                az("ad", "app", "federated-credential", "create", "--id", app_id, "--parameters", json.dumps(params))
                log("CREATED", f"{name}: federated credential {cred_name} ({subject})")
            else:
                log("MISSING", f"{name}: federated credential {cred_name} ({subject})")
        for extra in existing.values():
            log("DRIFT", f"{name}: unexpected federated credential {extra['name']} ({extra['subject']}), "
                         "never deleted by this script")

    # --- 2. Custom roles ------------------------------------------------------------
    role_ready = {}
    for path in sorted(glob.glob(ROLE_FILES)):
        spec = json.load(open(path))
        spec.pop("id", None)
        spec["AssignableScopes"] = [re.sub(r"^/subscriptions/" + GUID, sub_scope, s, flags=re.I)
                                    for s in spec["AssignableScopes"]]
        role = spec["Name"]
        found = az("role", "definition", "list", "--name", role, "--custom-role-only", "true")
        if found:
            role_ready[role] = True
            perms = found[0]["permissions"][0]
            for key, field in (("Actions", "actions"), ("NotActions", "notActions"),
                               ("DataActions", "dataActions"), ("NotDataActions", "notDataActions")):
                want = {a.casefold() for a in spec.get(key, [])}
                have = {a.casefold() for a in perms.get(field) or []}
                if want != have:
                    log("DRIFT", f"role {role}: {key} differ from {path} "
                                 f"(only in Azure: {sorted(have - want)}, only in file: {sorted(want - have)})")
            if {s.casefold() for s in spec["AssignableScopes"]} != {s.casefold() for s in found[0]["assignableScopes"]}:
                log("DRIFT", f"role {role}: assignable scopes differ from {path}")
            log("OK", f"role {role}: checked against {path}")
            continue
        role_ready[role] = False
        if not dev_rg_exists and dev_rg_scope.casefold() in (s.casefold() for s in spec["AssignableScopes"]):
            log("PENDING", f"role {role}: its assignable scope {DEV_RG} does not exist yet")
        elif create:
            with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as tmp:
                json.dump(spec, tmp)
            az("role", "definition", "create", "--role-definition", f"@{tmp.name}")
            os.unlink(tmp.name)
            role_ready[role] = True
            log("CREATED", f"role {role}: created from {path} (allow a few minutes for replication)")
        else:
            log("MISSING", f"role {role}")

    # --- 3. Role assignments --------------------------------------------------------
    condition = condition_template.replace(UAI_PLACEHOLDER, uai["principalId"]) if uai else None

    current = {}
    for name, ids in identities.items():
        if ids["spId"]:
            current[name] = az("role", "assignment", "list", "--assignee", ids["spId"], "--all", "--query",
                               "[].{role:roleDefinitionName, scope:scope, condition:condition}") or []

    for name, role, key, owner in ASSIGNMENTS:
        label = f"{name}: {role} on {key}"
        if name not in current:
            log("PENDING", f"{label}: the service principal does not exist yet")
            continue
        scope, reason = resolve(key)
        if not scope:
            log("PENDING", f"{label}: {reason}")
            continue
        matches = [a for a in current[name]
                   if a["role"].casefold() == role.casefold() and a["scope"].casefold() == scope.casefold()]
        if matches:
            for a in matches:
                a["matched"] = True
            found_condition = matches[0]["condition"]
            if role == ABAC_ROLE:
                if condition is None:
                    log("PENDING", f"{label}: condition not checked, {UAI_NAME} does not exist yet")
                elif norm(found_condition) != norm(condition):
                    log("DRIFT", f"{label}: the ABAC condition differs from {CONDITION_FILE}")
                else:
                    log("OK", f"{label}, ABAC condition matches {CONDITION_FILE}")
            elif found_condition:
                log("DRIFT", f"{label}: unexpected condition")
            else:
                log("OK", label)
        elif owner == "terraform":
            log("MISSING", f"{label}: declared in bootstrap/*.tf, run terraform apply in bootstrap/")
        elif not create:
            log("MISSING", label)
        elif role.startswith("TerraCloud") and not role_ready.get(role):
            log("PENDING", f"{label}: the custom role does not exist yet")
        elif role == ABAC_ROLE and condition is None:
            log("PENDING", f"{label}: the ABAC condition needs the principal ID of {UAI_NAME}, "
                           "which does not exist yet")
        else:
            args = ["role", "assignment", "create", "--assignee-object-id", identities[name]["spId"],
                    "--assignee-principal-type", "ServicePrincipal", "--role", role, "--scope", scope]
            if role == ABAC_ROLE:
                args += ["--condition", condition, "--condition-version", "2.0"]
            if az(*args, check=False) is None:
                # Typical cause: a role or service principal created seconds ago is not replicated yet.
                log("PENDING", f"{label}: creation refused by Azure, run the script again in a few minutes")
            else:
                log("CREATED", label)

    for name, assignments in current.items():
        for a in assignments:
            if not a.get("matched"):
                log("DRIFT", f"{name}: unexpected role assignment {a['role']} on {a['scope']}, "
                             "never deleted by this script")

    # --- 4. Values to report to Terraform and GitHub ---------------------------------
    tfvars = {}
    if os.path.exists(TFVARS_FILE):
        for line in open(TFVARS_FILE):
            m = re.match(r'\s*(\w+)\s*=\s*"([^"]*)"', line)
            if m:
                tfvars[m.group(1)] = m.group(2)
    else:
        log("MISSING", f"{TFVARS_FILE} (values below)")
    for name, variable in TFVARS.items():
        sp_id = identities.get(name, {}).get("spId")
        if sp_id and tfvars and tfvars.get(variable) != sp_id:
            log("DRIFT", f"{TFVARS_FILE}: {variable} differs from the service principal of {name}, "
                         "update it before applying bootstrap/")

    log("OK", "Result: " + ", ".join(f"{k} {v}" for k, v in log.counts.items() if k != "OK"))
    with open(f"{out}/timeline.txt", "w") as f:
        f.write("\n".join(log.lines) + "\n")
    with open(f"{out}/summary.json", "w") as f:
        json.dump({"mode": mode, "counts": log.counts}, f, indent=2)
    with open(f"{out}/SHA256SUMS", "w") as f:
        for file in ("summary.json", "timeline.txt"):
            f.write(f"{hashlib.sha256(open(f'{out}/{file}', 'rb').read()).hexdigest()}  {file}\n")
    for file in os.listdir(out):
        os.chmod(f"{out}/{file}", 0o444)
    os.chmod(out, 0o555)

    print(f"\nEvidence sealed in {out}")
    print("\nValues to keep in step (terminal only, never committed):")
    for name, variable in TFVARS.items():
        ids = identities.get(name, {})
        print(f'  {TFVARS_FILE}: {variable} = "{ids.get("spId")}"')
        print(f"  GitHub, client ID of {name}: {ids.get('appId')}")

    sys.exit(3 if any(log.counts[s] for s in ("MISSING", "PENDING", "DRIFT")) else 0)


if __name__ == "__main__":
    main()