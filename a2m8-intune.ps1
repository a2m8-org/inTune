#------------------------------------------------------------------------------
# SCRIPT: a2m8-intune.ps1
#------------------------------------------------------------------------------
#  PURPOSE: Apache-style enable/disable/push/pull for Intune PowerShell scripts
# ABSTRACT: Manages Intune PowerShell scripts via a2enmod-inspired conventions.
#           scripts-available/ = inventory of all known scripts
#           scripts-enabled/   = scripts currently active in Intune
#           manifest.json      = source of truth (IDs, displayNames, groupIds)
#           Eliminates manual portal steps for routine script management.
# REQUIRES: Connect-MgGraph with DeviceManagementConfiguration.ReadWrite.All,
#           DeviceManagementManagedDevices.ReadWrite.All, Group.Read.All
#  CREATED: 2026-05-10 BY: Joe Negron <Joe@LogicWizards.NYC>
#  COMPANY: LogicWizards.NYC <LogicWizards.NYC>
#  VERSION: 0.1.0
#  LICENSE: MIT
#    USAGE:
#     .\a2m8-intune.ps1 status
#     .\a2m8-intune.ps1 push                                  # push all enabled
#     .\a2m8-intune.ps1 push Bootstrap-Chocolatey.ps1         # push specific
#     .\a2m8-intune.ps1 enable Install-Pester.ps1 -DisplayName "Install-Pester-Phoenix"
#     .\a2m8-intune.ps1 disable Install-Pester.ps1
#     .\a2m8-intune.ps1 rename Test-DeviceReadiness.ps1 -To "Test-DeviceReadiness-Phoenix"
#     .\a2m8-intune.ps1 pull                                  # sync from Intune
#------------------------------------------------------------------------------
<#
.SYNOPSIS
    Apache-style Intune script manager (a2enmod for Intune).
.DESCRIPTION
    Commands:
      status  — show all scripts, enabled/disabled state, Intune IDs
      push    — PATCH content to Intune for enabled scripts (all or named)
      enable  — copy to scripts-enabled/, create/assign in Intune, update manifest
      disable — remove from scripts-enabled/, remove Intune assignment
      rename  — PATCH displayName in Intune + update manifest (no content change)
      pull    — download all Intune scripts to scripts-available/, update manifest
.EXAMPLE
    .\a2m8-intune.ps1 push Bootstrap-Chocolatey.ps1 Test-DeviceReadiness.ps1
    .\a2m8-intune.ps1 rename Test-DeviceReadiness.ps1 -To "Test-DeviceReadiness-Phoenix"
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)]
    [ValidateSet('status', 'push', 'pull', 'enable', 'disable', 'rename')]
    [string]$Command,

    [Parameter(Position = 1, ValueFromRemainingArguments = $true)]
    [string[]]$ScriptNames,

    [string]$To,           # rename: new Intune displayName
    [string]$DisplayName,  # enable: Intune displayName to register
    [string]$GroupId,      # override default group from manifest
    [string]$Description   # enable: description in Intune
)

$ErrorActionPreference = 'Stop'
$here         = $PSScriptRoot
$manifestPath = Join-Path $here 'manifest.json'
$availableDir = Join-Path $here 'scripts-available'
$enabledDir   = Join-Path $here 'scripts-enabled'
$apiBase      = 'https://graph.microsoft.com/beta/deviceManagement/deviceManagementScripts'

# Ensure dirs exist
@($availableDir, $enabledDir) | ForEach-Object {
    if (-not (Test-Path $_)) { New-Item -ItemType Directory -Path $_ -Force | Out-Null }
}

# ── Helpers ───────────────────────────────────────────────────────────────────

function Get-Manifest {
    if (-not (Test-Path $manifestPath)) { throw "manifest.json not found: $manifestPath" }
    Get-Content $manifestPath -Raw | ConvertFrom-Json
}

function Save-Manifest($m) {
    $m | ConvertTo-Json -Depth 10 | Set-Content $manifestPath -Encoding UTF8
}

function Assert-Auth {
    $ctx = Get-MgContext
    if (-not $ctx) {
        throw "Not connected. Run:`n  Connect-MgGraph -TenantId <id> -Scopes DeviceManagementConfiguration.ReadWrite.All,DeviceManagementManagedDevices.ReadWrite.All,Group.Read.All"
    }
    return $ctx
}

function Invoke-ScriptPush($localFile, $entry) {
    $raw     = Get-Content $localFile -Raw -Encoding UTF8
    $raw     = $raw -replace "^\xEF\xBB\xBF", ""  # strip BOM
    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($raw))

    $payload = @{
        displayName           = $entry.displayName
        description           = $entry.description
        runAsAccount          = 'system'
        enforceSignatureCheck = $false
        runAs32Bit            = $false
        scriptContent         = $encoded
    }

    if ($entry.intuneId) {
        Invoke-MgGraphRequest -Method PATCH `
            -Uri "$apiBase/$($entry.intuneId)" `
            -Body ($payload | ConvertTo-Json -Depth 5) `
            -ContentType 'application/json' | Out-Null
        Write-Host "  ↑ PATCH '$($entry.displayName)'" -ForegroundColor Yellow
        $id = $entry.intuneId
    } else {
        $result = Invoke-MgGraphRequest -Method POST `
            -Uri $apiBase `
            -Body ($payload | ConvertTo-Json -Depth 5) `
            -ContentType 'application/json'
        $id = $result.id
        Write-Host "  + POST '$($entry.displayName)' → $id" -ForegroundColor Green
    }

    # Verify content persisted (Intune silently drops large payloads sometimes)
    Start-Sleep -Seconds 2
    $verify = Invoke-MgGraphRequest -Method GET -Uri "$apiBase/$id"
    if (-not $verify.scriptContent -or $verify.scriptContent.Length -lt 50) {
        Write-Host "  ✗ UPLOAD FAILED: content not persisted in Intune" -ForegroundColor Red
        return $null
    }
    Write-Host "  ✓ Verified ($($verify.scriptContent.Length) chars in Intune)" -ForegroundColor Green
    return $id
}

function Invoke-ScriptAssign($scriptId, $groupId) {
    $existing = (Invoke-MgGraphRequest -Method GET -Uri "$apiBase/$scriptId/groupAssignments" |
        Select-Object -ExpandProperty value) | Where-Object { $_.targetGroupId -eq $groupId }
    if ($existing) { Write-Host "  ✓ Already assigned to $groupId" -ForegroundColor DarkGray; return }

    $body = @{
        '@odata.type' = '#microsoft.graph.deviceManagementScriptGroupAssignment'
        id            = ''
        targetGroupId = $groupId
    } | ConvertTo-Json -Depth 5

    try {
        Invoke-MgGraphRequest -Method POST `
            -Uri "$apiBase/$scriptId/groupAssignments" `
            -Body $body -ContentType 'application/json' | Out-Null
        Write-Host "  ✓ Assigned to $groupId" -ForegroundColor Green
    } catch {
        Write-Host "  ⚠ Assignment failed (fix in portal): $_" -ForegroundColor Yellow
    }
}

# ── Commands ──────────────────────────────────────────────────────────────────

switch ($Command) {

    # --------------------------------------------------------------------------
    'status' {
        $m         = Get-Manifest
        $available = Get-ChildItem $availableDir -Filter *.ps1 -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
        $enabled   = Get-ChildItem $enabledDir   -Filter *.ps1 -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name

        Write-Host ""
        Write-Host "a2m8-intune  |  tenant: $($m.tenant)" -ForegroundColor Cyan
        Write-Host ("{0,-38} {1,-9} {2,-42} {3}" -f "Script", "State", "Intune DisplayName", "ID") -ForegroundColor White
        Write-Host ("-" * 115)

        foreach ($name in ($m.scripts.PSObject.Properties.Name | Sort-Object)) {
            $entry  = $m.scripts.$name
            $state  = if ($entry.enabled) { "enabled" } else { "disabled" }
            $color  = if ($entry.enabled) { "Green" } else { "DarkGray" }
            $idStr  = if ($entry.intuneId) { $entry.intuneId.Substring(0,8) + "..." } else { "(not pushed)" }
            Write-Host ("{0,-38} {1,-9} {2,-42} {3}" -f $name, $state, $entry.displayName, $idStr) -ForegroundColor $color
        }

        $untracked = $available | Where-Object { -not $m.scripts.PSObject.Properties[$_] }
        if ($untracked) {
            Write-Host "`nUntracked in scripts-available/ (not in manifest):" -ForegroundColor Yellow
            $untracked | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }
        }
        Write-Host ""
    }

    # --------------------------------------------------------------------------
    'push' {
        $null = Assert-Auth
        $m       = Get-Manifest
        $targets = if ($ScriptNames) { $ScriptNames } else {
            $m.scripts.PSObject.Properties.Name | Where-Object { $m.scripts.$_.enabled }
        }

        Write-Host "`nPushing $($targets.Count) script(s)..." -ForegroundColor Cyan
        $changed = $false

        foreach ($name in $targets) {
            Write-Host "`n[$name]" -ForegroundColor White
            $entry = $m.scripts.$name
            if (-not $entry) { Write-Host "  Not in manifest — skipping" -ForegroundColor Red; continue }

            # Prefer enabled/ copy, fall back to available/
            $localFile = Join-Path $enabledDir $name
            if (-not (Test-Path $localFile)) { $localFile = Join-Path $availableDir $name }
            if (-not (Test-Path $localFile)) {
                Write-Host "  File not found in scripts-enabled/ or scripts-available/ — skipping" -ForegroundColor Red
                continue
            }

            $gId   = if ($GroupId) { $GroupId } elseif ($entry.groupId) { $entry.groupId } else { $m.defaultGroup }
            $newId = Invoke-ScriptPush $localFile $entry

            if ($newId -and -not $entry.intuneId) {
                $m.scripts.$name.intuneId = $newId
                $changed = $true
            }
            if ($newId) { Invoke-ScriptAssign $newId $gId }
        }

        if ($changed) { Save-Manifest $m; Write-Host "`nmanifest.json updated with new IDs." -ForegroundColor Gray }
        Write-Host "`nPush complete." -ForegroundColor Green
    }

    # --------------------------------------------------------------------------
    'rename' {
        if (-not $ScriptNames -or -not $To) {
            throw "Usage: a2m8-intune.ps1 rename <script.ps1> -To <NewDisplayName>"
        }
        $null  = Assert-Auth
        $m     = Get-Manifest
        $name  = $ScriptNames[0]
        $entry = $m.scripts.$name
        if (-not $entry)          { throw "Script '$name' not in manifest" }
        if (-not $entry.intuneId) { throw "'$name' has no intuneId — push it first" }

        $old = $entry.displayName
        Write-Host "Renaming '$old' → '$To' in Intune..." -ForegroundColor Cyan

        Invoke-MgGraphRequest -Method PATCH `
            -Uri "$apiBase/$($entry.intuneId)" `
            -Body (@{ displayName = $To } | ConvertTo-Json) `
            -ContentType 'application/json' | Out-Null

        $m.scripts.$name.displayName = $To
        Save-Manifest $m
        Write-Host "✓ Renamed in Intune + manifest updated" -ForegroundColor Green
    }

    # --------------------------------------------------------------------------
    'enable' {
        if (-not $ScriptNames) { throw "Usage: a2m8-intune.ps1 enable <script.ps1> [-DisplayName <name>]" }
        $null  = Assert-Auth
        $m     = Get-Manifest
        $name  = $ScriptNames[0]

        $srcFile = Join-Path $availableDir $name
        if (-not (Test-Path $srcFile)) { throw "Not in scripts-available/: $name  (add the file there first)" }

        Copy-Item $srcFile (Join-Path $enabledDir $name) -Force
        Write-Host "Copied to scripts-enabled/" -ForegroundColor Gray

        if (-not $m.scripts.$name) {
            $dn  = if ($DisplayName) { $DisplayName } else { [System.IO.Path]::GetFileNameWithoutExtension($name) }
            $gId = if ($GroupId) { $GroupId } else { $m.defaultGroup }
            $m.scripts | Add-Member -NotePropertyName $name -NotePropertyValue ([PSCustomObject]@{
                intuneId    = $null
                displayName = $dn
                description = if ($Description) { $Description } else { "" }
                groupId     = $gId
                enabled     = $true
            })
        } else {
            $m.scripts.$name.enabled = $true
        }

        $entry = $m.scripts.$name
        $gId   = if ($GroupId) { $GroupId } elseif ($entry.groupId) { $entry.groupId } else { $m.defaultGroup }
        $newId = Invoke-ScriptPush (Join-Path $enabledDir $name) $entry

        if ($newId) {
            $m.scripts.$name.intuneId = $newId
            Invoke-ScriptAssign $newId $gId
        }
        Save-Manifest $m
        Write-Host "`n✓ $name enabled" -ForegroundColor Green
    }

    # --------------------------------------------------------------------------
    'disable' {
        if (-not $ScriptNames) { throw "Usage: a2m8-intune.ps1 disable <script.ps1>" }
        $null  = Assert-Auth
        $m     = Get-Manifest
        $name  = $ScriptNames[0]
        $entry = $m.scripts.$name
        if (-not $entry) { throw "Script '$name' not in manifest" }

        $enabledFile = Join-Path $enabledDir $name
        if (Test-Path $enabledFile) { Remove-Item $enabledFile -Force }

        if ($entry.intuneId) {
            try {
                $assignments = Invoke-MgGraphRequest -Method GET `
                    -Uri "$apiBase/$($entry.intuneId)/groupAssignments" |
                    Select-Object -ExpandProperty value
                foreach ($a in $assignments) {
                    Invoke-MgGraphRequest -Method DELETE `
                        -Uri "$apiBase/$($entry.intuneId)/groupAssignments/$($a.id)" | Out-Null
                }
                Write-Host "✓ Removed Intune assignments" -ForegroundColor Green
            } catch {
                Write-Host "⚠ Could not remove assignments: $_" -ForegroundColor Yellow
            }
        }

        $m.scripts.$name.enabled = $false
        Save-Manifest $m
        Write-Host "✓ $name disabled (script remains in Intune, unassigned)" -ForegroundColor Green
    }

    # --------------------------------------------------------------------------
    'pull' {
        $null = Assert-Auth
        $m    = Get-Manifest
        Write-Host "`nPulling all scripts from Intune..." -ForegroundColor Cyan

        $allScripts = Invoke-MgGraphRequest -Method GET -Uri $apiBase | Select-Object -ExpandProperty value
        $changed    = $false

        foreach ($s in $allScripts) {
            $detail = Invoke-MgGraphRequest -Method GET -Uri "$apiBase/$($s.id)"
            if (-not $detail.scriptContent) { Write-Host "  (no content) $($s.displayName)" -ForegroundColor DarkGray; continue }

            $content  = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($detail.scriptContent))
            # Derive a clean filename from the displayName
            $filename = ($s.displayName -replace '[\\/:*?"<>|]', '-') + '.ps1'
            $filename = $filename -replace '\.ps1\.ps1$', '.ps1'  # avoid double extension
            Set-Content (Join-Path $availableDir $filename) -Value $content -Encoding UTF8
            Write-Host "  ↓ $($s.displayName) → $filename" -ForegroundColor Green

            # Update manifest with pulled ID if we recognize the displayName
            $match = $m.scripts.PSObject.Properties | Where-Object { $m.scripts.$($_.Name).displayName -eq $s.displayName }
            if ($match) {
                $m.scripts.$($match.Name).intuneId = $s.id
                $changed = $true
            }
        }

        if ($changed) { Save-Manifest $m }
        Write-Host "`nPull complete. Review scripts-available/ and use 'enable' to activate new scripts." -ForegroundColor Green
    }
}
