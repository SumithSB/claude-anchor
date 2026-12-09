# Anchor (formerly Claude Anchor) uninstaller for Windows (PowerShell 5.1+).
#   irm https://raw.githubusercontent.com/SumithSB/claude-anchor/main/uninstall.ps1 | iex
function Uninstall-ClaudeAnchor {
  $ErrorActionPreference = 'Stop'
  function Step($m) { Write-Host "==> $m" }
  $ahome = if ($env:CLAUDE_ANCHOR_HOME) { $env:CLAUDE_ANCHOR_HOME } else { Join-Path $HOME '.claude-anchor' }

  Step 'Quitting Anchor'
  $old = @(Get-Process claude-anchor -ErrorAction SilentlyContinue)
  if ($old.Count -gt 0) { $old | Stop-Process -Force -ErrorAction SilentlyContinue; $old | Wait-Process -Timeout 20 -ErrorAction SilentlyContinue }

  $anchor = Join-Path $ahome 'bin\anchor.exe'
  if (Test-Path $anchor) {
    # Removes the claude.exe shim and its PATH entry (only ours), the old cmd.exe AutoRun macro, our PowerShell profile line and the editor setting.
    Step 'Removing the claude shim, the shell hooks and editor integration'
    & $anchor uninstall
  }

  Step 'Removing the app'
  # 'Anchor' from 0.8, 'Claude Anchor' before.
  $keys = @(Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue |
    Where-Object { @('Anchor', 'Claude Anchor') -contains (Get-ItemProperty $_.PSPath).DisplayName })
  if ($keys.Count -eq 0) { Write-Host 'No installed app found.' }
  foreach ($key in $keys) {
    $exe = ((Get-ItemProperty $key.PSPath).UninstallString).Trim('"')
    if (Test-Path $exe) { Start-Process -FilePath $exe -ArgumentList '/S' -Wait }
    else { Write-Warning "Uninstaller not found at $exe" }
  }
  # Login-item entries, in case the uninstaller left them
  foreach ($n in @('Anchor', 'Claude Anchor')) { Remove-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name $n -ErrorAction SilentlyContinue }

  if (Test-Path $ahome) { Step "Kept $ahome (settings, routes, usage history, accounts); delete it to remove them" }
  Write-Host 'Done. ~\.claude was not touched.'
}

try { Uninstall-ClaudeAnchor } catch { Write-Error "error: $($_.Exception.Message)" }
