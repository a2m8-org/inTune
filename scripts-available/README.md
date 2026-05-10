# scripts-available

Place your Intune PowerShell scripts here.

These are **not committed** to the repository — they contain org-specific logic and may reference tenant IDs or credentials.

Each script here can be enabled (pushed to Intune) via:

```powershell
.\a2m8-intune.ps1 enable MyScript.ps1 -DisplayName "MyScript-Corp"
```

Or pulled from your existing Intune tenant:

```powershell
.\a2m8-intune.ps1 pull
```
