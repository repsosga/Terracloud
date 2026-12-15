#!/usr/bin/env python3
"""
Measure the detection delays of the Activity Log alerts over a time window
(L9: break-glass accesses of the data export, 2026-12-15). Read-only.

For every event of the subscription Activity Log in the window:
  - find the alert rules whose real condition (read from Azure, not assumed)
    matches it: category, operation name, status, other equals fields, scope;
  - pair it with the first alert of that rule fired at or after the event
    (Alerts Management API), and compute the time to detect.
Also lists the administrative write, delete and action operations that no rule
covers: they are detection gaps.

Usage (from the repository root):
  scripts/l9/detection-delays.py <start> <end>      e.g. 2026-12-15T21:45:00Z 2026-12-15T23:30:00Z
Output: evidence/detection-delays-<timestamp>/ (ignored by Git), sealed read-only.
Identifiers and e-mail addresses are redacted in the evidence.
"""
import hashlib
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone

GUID = r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"


def stop(message):
    sys.exit(f"STOP: {message}")


def az(*args):
    result = subprocess.run(["az", *args, "-o", "json"], capture_output=True, text=True)
    if result.returncode != 0:
        stop(f"az {' '.join(args[:3])} failed:\n{result.stderr.strip()}")
    return json.loads(result.stdout) if result.stdout.strip() else None


def parse(ts):
    # Azure returns up to 7 fractional digits; Python accepts 6.
    ts = re.sub(r"(\.\d{6})\d+", r"\1", ts.replace("Z", "+00:00"))
    return datetime.fromisoformat(ts)


def redact(text):
    text = re.sub(r"/subscriptions/" + GUID, "/subscriptions/<SUB>", text, flags=re.I)
    text = re.sub(r"[\w.+-]+(#EXT#)?@[\w.-]+", "<user>", text)
    return re.sub(GUID, lambda m: m.group(0)[:8] + "…", text)


def event_value(event, field):
    """Value of an Activity Log event for a condition field (case-insensitive)."""
    field = field.lower()
    if field in ("category", "operationname", "status", "resourcetype", "substatus"):
        key = {"category": "category", "operationname": "operationName", "status": "status",
               "resourcetype": "resourceType", "substatus": "subStatus"}[field]
        value = event.get(key)
        return (value or {}).get("value") if isinstance(value, dict) else value
    if field in ("resourceid", "resourcegroup", "caller", "level"):
        key = {"resourceid": "resourceId", "resourcegroup": "resourceGroupName",
               "caller": "caller", "level": "level"}[field]
        return event.get(key)
    return None


def leaf_matches(event, leaf):
    value = event_value(event, leaf["field"])
    if value is None:
        return False
    value = str(value).lower()
    if leaf.get("equals") is not None:
        return value == str(leaf["equals"]).lower()
    if leaf.get("containsAny"):
        return any(str(c).lower() in value for c in leaf["containsAny"])
    return False


def rule_matches(rule, event):
    resource = (event.get("resourceId") or "").lower()
    if not any(resource.startswith(scope.lower()) for scope in rule["scopes"]):
        return False
    for clause in rule["condition"]["allOf"]:
        if clause.get("anyOf"):
            if not any(leaf_matches(event, leaf) for leaf in clause["anyOf"]):
                return False
        elif not leaf_matches(event, clause):
            return False
    return True


def main():
    if len(sys.argv) != 3:
        stop(f"usage: {sys.argv[0]} <start> <end>  (UTC, e.g. 2026-12-15T21:45:00Z)")
    start, end = sys.argv[1], sys.argv[2]
    top = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True).stdout.strip()
    if top != os.getcwd():
        stop("Run this script from the repository root.")
    sub = az("account", "show")["id"]

    rules = []
    for r in az("monitor", "activity-log", "alert", "list"):
        props = r.get("properties") or r   # the CLI flattens properties; the API nests them
        if props.get("enabled", True):
            rules.append({"id": r["id"], "name": r["name"], "scopes": props["scopes"], "condition": props["condition"]})
    events = az("monitor", "activity-log", "list", "--start-time", start, "--end-time", end, "--max-events", "5000")
    alerts, url = [], (f"https://management.azure.com/subscriptions/{sub}/providers/Microsoft.AlertsManagement/alerts"
                       f"?api-version=2019-05-05-preview&pageCount=250&customTimeRange={start}/{end}")
    while url:
        page = az("rest", "--method", "get", "--url", url)
        alerts += page.get("value", [])
        url = page.get("nextLink")

    fired = {}   # rule id (lowercase) -> sorted fired times
    for alert in alerts:
        essentials = alert["properties"]["essentials"]
        fired.setdefault(essentials["alertRule"].lower(), []).append(parse(essentials["startDateTime"]))
    for times in fired.values():
        times.sort()

    rows, gaps, used = [], [], {}
    for event in sorted(events, key=lambda e: e["eventTimestamp"]):
        when = parse(event["eventTimestamp"])
        matched = [r for r in rules if rule_matches(r, event)]
        operation = event_value(event, "operationName") or ""
        status = event_value(event, "status") or ""
        if not matched:
            if (status == "Succeeded" and event_value(event, "category") == "Administrative"
                    and re.search(r"/(write|delete|action)$", operation, re.I)):
                gaps.append(f"{when:%H:%M:%S}  {operation}  (no rule)")
            continue
        for rule in matched:
            key = rule["id"].lower()
            candidates = [t for t in fired.get(key, []) if t >= when and t not in used.setdefault(key, set())]
            if candidates:
                used[key].add(candidates[0])
                delay = int((candidates[0] - when).total_seconds())
                rows.append((when, operation, status, rule["name"], f"{candidates[0]:%H:%M:%S}", f"{delay // 60}m{delay % 60:02d}s", delay))
            else:
                rows.append((when, operation, status, rule["name"], "NOT FIRED", "-", None))

    lines = [f"Window {start} -> {end} | {len(rules)} enabled rules, {len(events)} events, {len(alerts)} fired alerts", "",
             f"{'Event (UTC)':<12}{'Operation':<58}{'Status':<11}{'Rule':<40}{'Fired':<11}TTD"]
    for when, operation, status, rule, fired_at, ttd, _ in rows:
        lines.append(f"{when:%H:%M:%S}    {operation:<58}{status:<11}{rule:<40}{fired_at:<11}{ttd}")
    delays = [r[6] for r in rows if r[6] is not None]
    missed = sum(1 for r in rows if r[6] is None)
    lines += ["", f"Detected: {len(delays)} / {len(rows)}"
              + (f" | TTD min {min(delays) // 60}m{min(delays) % 60:02d}s, max {max(delays) // 60}m{max(delays) % 60:02d}s" if delays else "")
              + (f" | NOT FIRED: {missed}" if missed else "")]
    lines += ["", "Administrative operations covered by no rule (detection gaps):"] + (sorted(set(gaps)) or ["  none"])
    report = redact("\n".join(lines))
    print(report)

    out = f"evidence/detection-delays-{datetime.now(timezone.utc):%Y%m%dT%H%M%SZ}"
    os.makedirs(out)
    with open(f"{out}/report.txt", "w") as f:
        f.write(report + "\n")
    with open(f"{out}/rules.json", "w") as f:
        f.write(redact(json.dumps([{"name": r["name"], "scopes": r["scopes"], "condition": r["condition"]} for r in rules], indent=2)))
    with open(f"{out}/SHA256SUMS", "w") as f:
        for name in ("report.txt", "rules.json"):
            f.write(f"{hashlib.sha256(open(f'{out}/{name}', 'rb').read()).hexdigest()}  {name}\n")
    for name in os.listdir(out):
        os.chmod(f"{out}/{name}", 0o444)
    os.chmod(out, 0o555)
    print(f"\nEvidence sealed in {out}")
    sys.exit(3 if missed else 0)


if __name__ == "__main__":
    main()