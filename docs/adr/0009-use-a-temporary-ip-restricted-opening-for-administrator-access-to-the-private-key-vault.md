# Use a temporary, IP-restricted opening for administrator access to the private Key Vault

- Status: accepted
- Date: 2026-10-15

## Context and problem statement

Since L3, the Key Vault `kv-tc-d-gwc-001de4d93ee` has public network access disabled and a firewall denying all traffic by default. Its data plane is reachable only through the private endpoint `pep-lp-tc-d-gwc-kv-001`, used by the Web App. Terraform manages the vault through Azure Resource Manager only, which was verified before closing the vault.

Secrets are created and rotated outside Terraform by an administrator, with a just-in-time `Key Vault Secrets Officer` assignment (ADR-0005): if Terraform created secret values, they would be stored in the state. Administrators work from workstations on the Internet, which can no longer reach the vault's data plane.

These operations are rare: creating or rotating a secret a few times per year. Lumina Pay has a five-person IT team without a system administrator, a constrained budget, and DORA requirements for least privilege and traceability of privileged access.

The problem is to decide how an administrator reaches the data plane of the private Key Vault for these rare operations.

## Decision Drivers

**Eliminatory**
- No permanent public exposure of the vault's data plane (milestone M1)
- Every privileged access must be traceable: who, when, why

**Trade-off**
- Duration and breadth of any exposure
- Recurring cost compared to the frequency of the operation
- Operational effort: no new machine or network component to patch and secure
- Dependence on human discipline
- Simplicity of the procedure for a small team

## Considered Options

- Temporary opening of the public endpoint restricted to the administrator's IP address, with just-in-time role assignment and automatic closing
- Azure Bastion with a jump virtual machine in the virtual network
- Point-to-site VPN gateway connecting administrator workstations to the virtual network
- Cloud Shell injected into the virtual network
- Granting the CI pipeline write access to the vault's data plane and managing secrets through Terraform

## Decision outcome

Chosen option: temporary opening of the public endpoint restricted to the administrator's IP address, with just-in-time role assignment and automatic closing.

The script `scripts/kv-admin-session.sh`, documented in `docs/runbooks/key-vault-secrets.md`, performs the whole session:

1. Pre-flight checks: the vault must be closed and no standing `Key Vault Secrets Officer` assignment may exist; a reason is mandatory.
2. Opening: public access enabled with the firewall still denying by default, a single IP rule for the administrator's current public IPv4 address, and a just-in-time `Key Vault Secrets Officer` assignment scoped to the vault, whose description records the reason.
3. A time-boxed administrator shell, closed automatically after 30 minutes.
4. Closing, registered with a `trap` before anything is opened and therefore executed on normal exit, error, interruption or timeout: public access disabled, IP rules removed, role assignment deleted, final state verified.

Bastion with a jump virtual machine was rejected because it adds a virtual machine to patch and secure, which the team cannot operate, and a recurring cost disproportionate to a few operations per year.

The point-to-site VPN was rejected because the gateway is billed continuously and adds certificate or Entra ID client configuration on every administrator workstation, for an operation performed a few times per year.

Cloud Shell injected into the virtual network was rejected because it requires additional permanent resources (storage account, relay, dedicated subnet) and an uncommon configuration for little benefit over the chosen option.

Managing secrets through Terraform was eliminated because secret values would be stored in the Terraform state and the CI identity would need write access to the vault's data plane, contrary to ADR-0005.

## Consequences

**Positive**

- No recurring cost and no new component to operate
- Two independent locks during the session: network access is restricted to one IP address, and reading or writing secrets still requires an Entra ID identity holding the just-in-time role
- Closing does not depend on the administrator's memory: it runs automatically on every exit path, and the session is time-boxed
- Every session is traceable in the Activity Log: vault update, network rule, role assignment and its reason

**Negative**

- The public endpoint is reachable from one IP address for the duration of the session; any other user behind the same network address translation (shared office or public Wi-Fi) is in the same IP range
- The detected IP may be wrong behind some proxies or VPNs; the script then fails safely, but the administrator must use another network
- If the workstation crashes or loses power, the `trap` cannot run; the vault remains open until a manual closing or the next `terraform apply`, which restores the closed configuration
- The procedure relies on administrators using the script rather than opening the vault manually; this is a convention, not a technical control

## More Information

- Compensating controls:
  - Any opening appears as a drift in `terraform plan`, and the next apply closes the vault and removes IP rules.
  - An Activity Log alert on `Microsoft.KeyVault/vaults/write` and on role assignments at the vault scope will notify the team of every opening (L6).
  - The Azure Policy "Key Vault should disable public network access" in audit mode will report a vault left open (L6).
  - Vault diagnostic logs will show every data plane operation during a session (L4).
- This decision should be revisited if the operation becomes frequent, if several administrators need concurrent access, or if a private connectivity solution (VPN, ExpressRoute, Bastion) is deployed for other reasons.
- ADR-0005 defines the just-in-time access model and explains why secrets are created outside Terraform.
- ADR-0007 narrowed the L3 private endpoint scope to the Key Vault.
