# a2m8-intune

> Apache-style Intune PowerShell script manager — `a2enmod` for Microsoft Intune.

Manage your Intune PowerShell script fleet from the command line. No portal. No manual upload-rename-assign loops. Just:

```powershell
.\a2m8-intune.ps1 enable Bootstrap-Chocolatey.ps1 -DisplayName "Bootstrap-Chocolatey-Corp"
.\a2m8-intune.ps1 push
.\a2m8-intune.ps1 status
```

Built by [LogicWizards.NYC](https://logicwizards.nyc) — born from real-world Intune pain.

---

## How it works

Borrows the mental model from Apache's `a2enmod` / `a2ensite`:

```
scripts-available/    ← inventory of all scripts (source of truth on disk)
scripts-enabled/      ← what's active in Intune (copies of available scripts)
manifest.json         ← Intune IDs, displayNames, group assignments
a2m8-intune.ps1       ← the CLI
```

`enable` = copy to `scripts-enabled/` + push to Intune + assign to group  
`disable` = remove from `scripts-enabled/` + remove Intune assignment  
`push` = PATCH content to Intune for all enabled scripts (idempotent)  
`pull` = download all Intune scripts into `scripts-available/`  
`rename` = PATCH displayName in Intune + update manifest (no re-upload)  
`status` = show all scripts, enable state, Intune IDs at a glance

---

## Requirements

- PowerShell 7+ (`pwsh`)
- [Microsoft.Graph PowerShell SDK](https://learn.microsoft.com/en-us/powershell/microsoftgraph/installation)
- An active `Connect-MgGraph` session with scopes:
  - `DeviceManagementConfiguration.ReadWrite.All`
  - `DeviceManagementManagedDevices.ReadWrite.All`
  - `Group.Read.All`

```powershell
Connect-MgGraph -TenantId "<your-tenant-id>" `
    -Scopes "DeviceManagementConfiguration.ReadWrite.All","DeviceManagementManagedDevices.ReadWrite.All","Group.Read.All"
```

---

## Quickstart

```powershell
# Clone
git clone https://github.com/a2m8-org/inTune
cd inTune

# Configure manifest.json with your tenant ID and default group ID
# Then add a script:
cp /path/to/MyScript.ps1 scripts-available/

# Enable + push to Intune in one step:
.\a2m8-intune.ps1 enable MyScript.ps1 `
    -DisplayName "MyScript-Corp" `
    -GroupId "<aad-group-object-id>"

# Check fleet state:
.\a2m8-intune.ps1 status

# Push content updates for all enabled scripts:
.\a2m8-intune.ps1 push

# Rename a script in Intune (no re-upload needed):
.\a2m8-intune.ps1 rename MyScript.ps1 -To "MyScript-Corp-v2"

# Sync everything from Intune to disk:
.\a2m8-intune.ps1 pull
```

---

## Commands

| Command | Args | Description |
|---|---|---|
| `status` | — | Show all scripts: enabled/disabled, Intune ID, displayName |
| `push` | `[script1 script2 ...]` | Push content to Intune. All enabled if no args. |
| `enable` | `<script.ps1>` | Copy to enabled/, push to Intune, assign to group |
| `disable` | `<script.ps1>` | Remove from enabled/, remove Intune assignment |
| `rename` | `<script.ps1> -To <name>` | PATCH displayName in Intune + update manifest |
| `pull` | — | Download all Intune scripts into scripts-available/ |

### Options

| Flag | Description |
|---|---|
| `-DisplayName` | Intune display name (used by `enable`) |
| `-GroupId` | AAD group object ID override (defaults to `manifest.json defaultGroup`) |
| `-Description` | Script description in Intune (used by `enable`) |
| `-To` | New display name (used by `rename`) |

---

## manifest.json

Central state file. Tracks the mapping between local filename ↔ Intune ID ↔ displayName ↔ group assignment.

```json
{
  "tenant": "<your-tenant-id>",
  "defaultGroup": "<aad-group-object-id>",
  "scripts": {
    "Bootstrap-Chocolatey.ps1": {
      "intuneId": "32cfd39a-...",
      "displayName": "Bootstrap-Chocolatey-Corp",
      "description": "Fleet provisioning script",
      "groupId": "<group-id>",
      "enabled": true
    }
  }
}
```

Commit this file. It's your fleet's source of truth. The `intuneId` values let `push` do PATCH (update in place) instead of POST (create duplicate).

---

## Known Intune quirks handled

| Quirk | How a2m8-intune handles it |
|---|---|
| `scriptContent` silently dropped on POST | Verify round-trip after every upload; exit 1 if content missing |
| Bulk `/assign` returns HTTP 400 | Uses per-record `/groupAssignments` endpoint instead |
| Script won't re-run after PATCH | `status` shows last known state; use `Sync` on device to force re-run |
| BOM in UTF-8 files causes Intune decode errors | Strips BOM before encoding |

---

## Roadmap

### v0.2.0 — Targeting
- `--assign <username\|devicename\|groupname>` — resolve target by name, look up AAD object ID, assign without needing to know GUIDs
- `--unassign <username\|devicename\|groupname>` — remove specific assignment by name
- `--target-device <name>` on `push` — push to a single device's group (useful for canary deploys)

### v0.3.0 — Visibility
- `status --verbose` — show last run result per device (pulls `/deviceRunStates`)
- `status --device <name>` — show all script results for a specific device
- `logs <script.ps1> --device <name>` — print Intune `resultMessage` output inline

> **Preview available:** [`Get-ScriptStatus-ByDevice.ps1`](https://github.com/a2m8-org/inTune) ships a standalone version of `status --device` today. Accepts a device name, resolves it to an Intune device ID, queries all manifest scripts for that device's run state, parses `[OK]`/`[!!]` bullets from `resultMessage`, and prints a "What We Learned" summary. One-liner feedback loop — no portal hunting. UAT-validated 2026-05-10 against a live Intune tenant.

### v0.4.0 — Safety
- `diff <script.ps1>` — show diff between local file and what's currently in Intune before pushing
- `--dry-run` flag on `push` / `enable` / `disable` — preview what would change, no writes
- Upload content hash stored in manifest for drift detection

### v0.5.0 — Lifecycle
- `archive <script.ps1>` — disable + move to `scripts-archive/` with timestamp
- `version <script.ps1>` — copy to `scripts-available/MyScript-v1.0.ps1`, push as new Intune entry
- `history <script.ps1>` — show previous displayNames and push dates from manifest git log

### v1.0.0 — CI/CD ready
- Pester test suite covering all commands (mock Graph API for unit tests, live tenant for integration)
- GitHub Actions workflow: `on: push` to `scripts-enabled/` → auto-push to Intune
- `manifest.json` schema validation on every operation
- Multi-tenant support (`--tenant <alias>` maps to named config blocks in manifest)

---

## Contributing

This project is MIT licensed and welcomes PRs. See [CONTRIBUTING.md](CONTRIBUTING.md) (coming soon).

Built for the real world — every quirk in "Known Intune quirks handled" above was hit in production.
