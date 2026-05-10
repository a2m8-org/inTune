# scripts-enabled

Scripts copied here are considered **active in Intune**.

The `enable` command copies from `scripts-available/` to here and pushes content to your Intune tenant.  
The `disable` command removes from here and removes the Intune assignment.

These are **not committed** to the repository — they are org-specific.

Use `manifest.json` (from `manifest.example.json`) to track what's enabled and its Intune IDs.
