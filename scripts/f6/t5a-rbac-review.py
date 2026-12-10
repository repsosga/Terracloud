#!/usr/bin/env python3
"""F6 retest T5a - static review of the Azure RBAC of the infrastructure CI identity.

Question answered: once Policy Manager is removed, can the infrastructure CI
identity still disable the policy deny-webapp-mi-attach by any path?

Paths checked, for every role assignment of the identity (all scopes):
  - modify or delete the policy assignment or the policy definition;
  - exempt resources from the assignment;
  - rewrite a custom role (for example add policy actions to a role it holds);
  - grant itself a role (roleAssignments/write), taking the ABAC condition of
    the assignment into account: the roles the condition allows are resolved
    and checked for the same capabilities, Policy Manager included.

Exit code: 0 PASSED, 1 FAILED, 2 REVIEW (a condition could not be evaluated
automatically), 3 ERROR (nothing could be concluded). Read-only: only GET calls through the Azure CLI. Outputs are
written to --out with the subscription ID replaced by <SUB>.

Known limits: deny assignments and role assignments made at management group
scope above the subscription are not listed by the Azure CLI call used here.
"""
import argparse
import fnmatch
import json
import re
import subprocess
import sys

GUID = re.compile(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
NEGATIVE_OPERATORS = ("notequals",)  # GuidNotEquals, StringNotEquals, ...


def error(message):
    print(f"T5a ERROR: {message}", file=sys.stderr)
    sys.exit(3)


def az_json(args):
    result = subprocess.run(["az", *args, "-o", "json"], capture_output=True, text=True)
    if result.returncode != 0:
        error(f"az {' '.join(args)} failed: {result.stderr.strip()}")
    return json.loads(result.stdout) if result.stdout.strip() else None


def arm_get(path, api="2022-04-01"):
    result = subprocess.run(
        ["az", "rest", "--method", "get", "--url",
         f"https://management.azure.com{path}?api-version={api}", "-o", "json"],
        capture_output=True, text=True)
    if result.returncode != 0:
        return None
    return json.loads(result.stdout)


def matches(pattern, action):
    return fnmatch.fnmatchcase(action.lower(), pattern.lower())


def grants(permissions, action):
    for block in permissions:
        if any(matches(a, action) for a in block.get("actions") or []) and \
           not any(matches(n, action) for n in block.get("notActions") or []):
            return True
    return False


def norm(scope):
    return scope.lower().rstrip("/")


def contains(scope, obj):
    """True if a role assigned at `scope` applies to `obj`."""
    s, o = norm(scope), norm(obj)
    if s in ("", "/") or s.startswith("/providers/microsoft.management/managementgroups/"):
        return True
    return o == s or o.startswith(s + "/")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--ci-sp", required=True, help="object ID of the CI service principal")
    parser.add_argument("--sub", required=True, help="subscription ID")
    parser.add_argument("--rg", required=True, help="development resource group")
    parser.add_argument("--policy", required=True, help="name of the policy assignment and definition")
    parser.add_argument("--policy-manager-role", required=True, help="name of the Policy Manager role")
    parser.add_argument("--out", required=True, help="evidence folder")
    a = parser.parse_args()

    sub_scope = f"/subscriptions/{a.sub}"
    rg_scope = f"{sub_scope}/resourceGroups/{a.rg}"
    assignment_id = f"{rg_scope}/providers/Microsoft.Authorization/policyAssignments/{a.policy}"
    definition_id = f"{sub_scope}/providers/Microsoft.Authorization/policyDefinitions/{a.policy}"

    # (capability, action, object the role scope must cover; None = any scope)
    targets = [
        ("modify the policy assignment", "Microsoft.Authorization/policyAssignments/write", assignment_id),
        ("delete the policy assignment", "Microsoft.Authorization/policyAssignments/delete", assignment_id),
        ("exempt from the policy assignment", "Microsoft.Authorization/policyAssignments/exempt/action", assignment_id),
        ("modify the policy definition", "Microsoft.Authorization/policyDefinitions/write", definition_id),
        ("delete the policy definition", "Microsoft.Authorization/policyDefinitions/delete", definition_id),
        ("create a policy exemption", "Microsoft.Authorization/policyExemptions/write", None),
        ("rewrite a custom role", "Microsoft.Authorization/roleDefinitions/write", None),
    ]
    grant_action = "Microsoft.Authorization/roleAssignments/write"

    def applies(scope, obj):
        return True if obj is None else contains(scope, obj)

    assignments = az_json(["role", "assignment", "list", "--all", "--assignee", a.ci_sp]) or []
    if not assignments:
        error("no role assignment listed for the identity: wrong object ID or listing failure, nothing concluded")
    role_cache = {}

    def role(role_id):
        if role_id not in role_cache:
            body = arm_get(role_id)
            role_cache[role_id] = None if body is None else {
                "name": body["properties"]["roleName"],
                "permissions": body["properties"]["permissions"],
            }
        return role_cache[role_id]

    policy_manager = az_json(["role", "definition", "list", "--name", a.policy_manager_role,
                              "--scope", sub_scope, "--query", "[0].name"])

    lines, failures, reviews, data = [], [], [], []
    lines.append("T5a - static review of the RBAC of the infrastructure CI identity")
    lines.append("")
    lines.append(f"Role assignments of the identity: {len(assignments)}")
    unreadable = [ra["roleDefinitionId"] for ra in assignments if role(ra["roleDefinitionId"]) is None]
    if unreadable:
        error(f"cannot read {len(unreadable)} role definition(s), nothing concluded")
    for ra in assignments:
        r = role(ra["roleDefinitionId"])
        name = r["name"] if r else ra.get("roleDefinitionName", "?")
        cond = "with ABAC condition" if ra.get("condition") else "no condition"
        lines.append(f"  - {name} at {ra['scope']} ({cond})")
        data.append({"role": name, "scope": ra["scope"], "condition": ra.get("condition"),
                     "permissions": r["permissions"] if r else None})
    lines.append("")

    # 1. Direct capabilities
    lines.append("Direct capabilities:")
    for capability, action, obj in targets:
        hits = [(role(ra["roleDefinitionId"]) or {}).get("name", "?") + " at " + ra["scope"]
                for ra in assignments
                if role(ra["roleDefinitionId"]) and applies(ra["scope"], obj)
                and grants(role(ra["roleDefinitionId"])["permissions"], action)]
        if hits:
            failures.append(f"can {capability} ({action}) through {', '.join(hits)}")
            lines.append(f"  FAILED  {capability:<36} {action}  <- {', '.join(hits)}")
        else:
            lines.append(f"  OK      {capability:<36} {action}")
    lines.append("")

    # 2. Self-granting through roleAssignments/write
    lines.append(f"Self-granting ({grant_action}):")
    # Conservative: every scope counts, since a role granted anywhere may reopen a path.
    granting = [ra for ra in assignments
                if role(ra["roleDefinitionId"])
                and grants(role(ra["roleDefinitionId"])["permissions"], grant_action)]
    if not granting:
        lines.append("  OK      the identity holds no role that grants it")
    for ra in granting:
        holder = f"{role(ra['roleDefinitionId'])['name']} at {ra['scope']}"
        condition = ra.get("condition")
        if not condition:
            failures.append(f"can grant itself any role, Policy Manager included, through {holder} (no condition)")
            lines.append(f"  FAILED  {holder}: no ABAC condition, any role can be assigned")
            continue
        lowered = condition.lower()
        allowed, others = [], []
        for guid in sorted(set(g.lower() for g in GUID.findall(condition))):
            r = role(f"{sub_scope}/providers/Microsoft.Authorization/roleDefinitions/{guid}")
            (allowed if r else others).append((guid, r))
        lines.append(f"  {holder}: ABAC condition present")
        lines.append("    roles named in the condition: "
                     + (", ".join(r["name"] for _, r in allowed) or "none"))
        if others:
            lines.append("    other GUIDs in the condition (not roles, e.g. principals): "
                         + ", ".join(g[:8] + "..." for g, _ in others))
        if any(op in lowered for op in NEGATIVE_OPERATORS):
            reviews.append(f"condition of {holder} uses a negative operator: read it manually")
            lines.append("  REVIEW  the condition uses a negative operator (the named roles may be the "
                         "EXCLUDED ones): read it manually in t5a-data.json")
            continue
        if not allowed:
            reviews.append(f"condition of {holder} names no role: read it manually")
            lines.append("  REVIEW  no role named in the condition: read it manually in t5a-data.json")
            continue
        chain = []
        for guid, r in allowed:
            if policy_manager and guid == policy_manager.lower():
                chain.append(f"{r['name']} is Policy Manager itself")
            for capability, action, _ in targets + [("grant roles", grant_action, None)]:
                if grants(r["permissions"], action):
                    chain.append(f"{r['name']} would let it {capability}")
        if chain:
            failures.append(f"can grant itself a role that reopens the path ({'; '.join(chain)})")
            lines.append("  FAILED  " + "; ".join(chain))
        else:
            lines.append("  OK      none of the roles allowed by the condition reopens a path to the policy")
    lines.append("")

    verdict = "FAILED" if failures else ("REVIEW" if reviews else "PASSED")
    lines.append(f"T5a RESULT: {verdict}")
    for item in failures:
        lines.append(f"  - {item}")
    for item in reviews:
        lines.append(f"  - {item}")
    lines.append("Limits: deny assignments and assignments above the subscription are not covered.")

    redact = lambda text: text.replace(a.sub, "<SUB>")
    report = redact("\n".join(lines))
    print(report)
    with open(f"{a.out}/t5a-report.txt", "w") as f:
        f.write(report + "\n")
    with open(f"{a.out}/t5a-data.json", "w") as f:
        f.write(redact(json.dumps(data, indent=2)) + "\n")
    sys.exit({"PASSED": 0, "FAILED": 1, "REVIEW": 2}[verdict])


if __name__ == "__main__":
    main()