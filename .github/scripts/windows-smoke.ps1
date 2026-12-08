# Windows smoke test for the claude.exe shim, the PATH edit, profile handling and install/update/uninstall, with a fake
# claude.cmd. It edits the runner user's PATH, cmd AutoRun and PowerShell profiles (and puts them back): CI runners only.
#   windows-smoke.ps1 -Anchor <path to anchor.exe> [-RequireGitBash] [-InstallScript <path to install.ps1>]
param([Parameter(Mandatory)][string]$Anchor, [string]$InstallScript, [switch]$RequireGitBash)
$ErrorActionPreference = 'Stop'
$Anchor = (Resolve-Path $Anchor).Path
if ($InstallScript) { $InstallScript = (Resolve-Path $InstallScript).Path }
$script:failed = 0
function Check($ok, $msg) { if ($ok) { Write-Host "ok   $msg" } else { Write-Host "FAIL $msg"; $script:failed++ } }

# A folder with spaces and a non-ASCII letter, for everything we create.
$tempRoot = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { $env:TEMP }
$work = Join-Path $tempRoot ('claude anchor ci h' + [char]0xF6 + 'me')
if (Test-Path $work) { Remove-Item -Recurse -Force $work }
New-Item -ItemType Directory -Force $work | Out-Null
$ahome = Join-Path $work 'anchor home'
$shimDir = Join-Path $ahome 'shim'
$proj = Join-Path $work 'proj dir'
$other = Join-Path $work 'other dir'
$app = Join-Path $work 'app data'
$npm = Join-Path $app 'npm'
$wdir = Join-Path $ahome 'accounts\work'
New-Item -ItemType Directory -Force $proj, $other, $npm, $wdir | Out-Null
$env:CLAUDE_ANCHOR_HOME = $ahome
$env:CLAUDE_ANCHOR_NO_LAUNCH = '1'
$env:APPDATA = $app     # where the resolver looks for npm's claude.cmd
Remove-Item Env:CLAUDE_CONFIG_DIR, Env:CLAUDE_ANCHOR_OFF -ErrorAction SilentlyContinue

# ---- helpers
function Run($file, $argline, $cwd) {
  $psi = New-Object Diagnostics.ProcessStartInfo $file, $argline
  $psi.WorkingDirectory = if ($cwd) { $cwd } else { $work }
  $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false
  [void]$psi.Environment.Remove('PSModulePath')   # PowerShell 7's modules break Windows PowerShell 5.1
  $p = [Diagnostics.Process]::Start($psi)
  $so = $p.StandardOutput.ReadToEndAsync(); $se = $p.StandardError.ReadToEndAsync()
  if (-not $p.WaitForExit(120000)) { $p.Kill() }
  $p.WaitForExit()
  New-Object psobject -Property @{ Code = $p.ExitCode; Out = ($so.Result + $se.Result) }
}
function Env-Key { [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true) }
function Get-UserPath { $k = Env-Key; try { New-Object psobject -Property @{ Raw = $k.GetValue('Path', $null, 'DoNotExpandEnvironmentNames'); Kind = [string]$k.GetValueKind('Path') } } finally { $k.Close() } }
function Set-UserPath($raw) { $k = Env-Key; try { $k.SetValue('Path', $raw, [Microsoft.Win32.RegistryValueKind]::ExpandString) } finally { $k.Close() } }
function Sync-Path { $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User') }
function Set-Policy($p) { & powershell.exe -NoProfile -Command "Set-ExecutionPolicy $p -Scope CurrentUser -Force" | Out-Null }
function Get-Policy { (& powershell.exe -NoProfile -Command 'Get-ExecutionPolicy').Trim() }
function Anchor-Run($exe, [string[]]$a) {
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'   # Windows PowerShell 5.1 turns native stderr into errors
  $o = & $exe $a 2>&1 | ForEach-Object { "$_" }
  $code = $LASTEXITCODE; $ErrorActionPreference = $prev
  New-Object psobject -Property @{ Code = $code; Out = ($o -join "`n") }
}
function Variant($n) {
  # A changed copy of anchor.exe (trailing bytes are harmless in a PE), so "install" has something new to place.
  $f = Join-Path $work "anchor-v$n.exe"
  Copy-Item $Anchor $f -Force
  $fs = New-Object IO.FileStream($f, [IO.FileMode]::Append); $b = New-Object byte[] $n; $fs.Write($b, 0, $n); $fs.Close()
  $f
}

# ---- state to put back at the end
$docs = [Environment]::GetFolderPath('MyDocuments')
$profile51 = Join-Path $docs 'WindowsPowerShell\Microsoft.PowerShell_profile.ps1'
$profile7 = Join-Path $docs 'PowerShell\Microsoft.PowerShell_profile.ps1'
$savedProfiles = @{}
foreach ($f in $profile51, $profile7) { $savedProfiles[$f] = if (Test-Path $f) { [IO.File]::ReadAllBytes($f) } else { $null } }
$arKey = 'HKCU:\Software\Microsoft\Command Processor'
New-Item -Force $arKey | Out-Null
$savedAutoRun = (Get-ItemProperty $arKey).AutoRun
$savedPath = Get-UserPath
$savedPolicy = (& powershell.exe -NoProfile -Command 'Get-ExecutionPolicy -Scope CurrentUser').Trim()

try {
  # ---- fixtures: a fake npm install of claude (cmd shim, extensionless script, blocked ps1), accounts, a folder rule
  [IO.File]::WriteAllText((Join-Path $npm 'claude.cmd'), "@echo off`r`nif `"%~1`"==`"sleep`" ping -n 60 127.0.0.1 >nul`r`necho CFG=%CLAUDE_CONFIG_DIR%`r`necho A1=[%~1] A2=[%~2]`r`n")
  [IO.File]::WriteAllText((Join-Path $npm 'claude'), "#!/bin/sh`necho extensionless`n")
  [IO.File]::WriteAllText((Join-Path $npm 'claude.ps1'), "Write-Output BLOCKED-PS1`r`n")
  $userHome = [Environment]::GetFolderPath('UserProfile')
  $cfg = @{ accounts = @(
      @{ id = 'primary'; name = 'Personal'; flag = 'a'; dir = (Join-Path $userHome '.claude'); pending = $false },
      @{ id = 'work'; name = 'Work'; flag = 'b'; dir = $wdir; pending = $false }) }
  [IO.File]::WriteAllText((Join-Path $ahome 'config.json'), ($cfg | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding $false))
  $r = Anchor-Run $Anchor @('rule', 'add', $proj, 'work')
  Check ($r.Code -eq 0) "rule add ($($r.Out))"

  # ---- the state a user upgrading from 0.7.0 has: a PATH with %VARS%, the old AutoRun macro beside foreign content, a UTF-16 profile
  $segment = 'doskey claude="%USERPROFILE%\.claude-anchor\bin\anchor.exe" exec -- claude $* 2>nul'
  Set-ItemProperty $arKey AutoRun "echo pre >nul & $segment"
  $basePath = '%USERPROFILE%\ci-bin;' + $(if ($savedPath.Raw) { $savedPath.Raw } else { 'C:\Windows' })
  Set-UserPath $basePath
  New-Item -ItemType Directory -Force (Split-Path $profile51) | Out-Null
  [IO.File]::WriteAllBytes($profile51, [Text.Encoding]::Unicode.GetPreamble() + [Text.Encoding]::Unicode.GetBytes("Write-Host utf16-profile`r`n"))
  $utf16 = [IO.File]::ReadAllBytes($profile51)
  Remove-Item $profile7 -ErrorAction SilentlyContinue
  Set-Policy 'Restricted'
  Check ((Get-Policy) -eq 'Restricted') 'Windows PowerShell policy is Restricted'

  # ---- install through install.ps1 in Windows PowerShell 5.1, the way irm | iex runs it, from local release files
  $assets = Join-Path $work 'assets'
  New-Item -ItemType Directory -Force $assets | Out-Null
  $stage = Join-Path $work 'stage'
  New-Item -ItemType Directory -Force $stage | Out-Null
  Copy-Item $Anchor (Join-Path $stage 'anchor.exe') -Force
  $zip = Join-Path $assets 'claude-anchor-0.0.0-windows-x86_64.zip'
  Compress-Archive -Path (Join-Path $stage 'anchor.exe') -DestinationPath $zip -Force
  $hash = (Get-FileHash -Algorithm SHA256 $zip).Hash
  [IO.File]::WriteAllText("$zip.sha256", "$hash  claude-anchor-0.0.0-windows-x86_64.zip`n")
  if ($InstallScript) {
    $bad = Join-Path $work 'bad-assets'
    Copy-Item $assets $bad -Recurse -Force
    [IO.File]::WriteAllText((Join-Path $bad 'claude-anchor-0.0.0-windows-x86_64.zip.sha256'), ('0' * 64) + "  x`n")
    $env:CLAUDE_ANCHOR_TEST_ASSETS = $bad
    $r = Run 'powershell.exe' "-NoProfile -NonInteractive -Command `"Get-Content -Raw '$InstallScript' | Invoke-Expression`""
    Check ($r.Out -match 'Checksum mismatch') 'install.ps1 refuses a bad checksum'
    Check ((Get-UserPath).Raw -eq $basePath) 'a refused install leaves PATH alone'
    $env:CLAUDE_ANCHOR_TEST_ASSETS = $assets
    $r = Run 'powershell.exe' "-NoProfile -NonInteractive -Command `"Get-Content -Raw '$InstallScript' | Invoke-Expression`""
    Write-Host $r.Out
    Check ($r.Code -eq 0 -and $r.Out -notmatch 'error:') 'install.ps1 runs in Windows PowerShell 5.1'
    Check (Test-Path (Join-Path $env:TEMP 'claude-anchor-install.log')) 'install.ps1 wrote its log'
    Remove-Item Env:CLAUDE_ANCHOR_TEST_ASSETS
  } else {
    $r = Anchor-Run $Anchor 'install'
    Write-Host $r.Out
    Check ($r.Code -eq 0) 'anchor install'
  }

  # ---- what install did
  $now = Get-UserPath
  Check (Test-Path (Join-Path $shimDir 'claude.exe')) 'shim claude.exe installed'
  Check ($now.Raw -eq "$shimDir;$basePath") 'shim folder first on the user PATH, rest untouched (%VARS% kept)'
  Check ($now.Kind -eq 'ExpandString') 'PATH keeps its registry type'
  Check ((Get-ItemProperty $arKey).AutoRun -eq 'echo pre >nul') 'old AutoRun macro removed, foreign command kept'
  Check ([Convert]::ToBase64String([IO.File]::ReadAllBytes($profile51)) -eq [Convert]::ToBase64String($utf16)) 'UTF-16 profile untouched'
  Check (-not (Test-Path $profile7) -or -not ((Get-Content -Raw $profile7) -match 'claude-anchor')) 'no profile line under Restricted policy (PowerShell 7)'
  $r = Anchor-Run $Anchor 'install'
  Check ($r.Code -eq 0 -and (Get-UserPath).Raw -eq $now.Raw) 'install again changes nothing'

  # ---- `claude` reaches the routed account from every shell, with a spaced folder and a spaced argument
  Sync-Path
  $want = "CFG=$wdir"
  $ps = "claude 'a b' c"
  $r = Run 'powershell.exe' "-NoProfile -NonInteractive -Command `"$ps`"" $proj
  Check ($r.Out -match [regex]::Escape($want) -and $r.Out -match [regex]::Escape('A1=[a b] A2=[c]') -and $r.Out -notmatch 'BLOCKED') "Windows PowerShell 5.1, Restricted policy ($($r.Out.Trim()))"
  $r = Run 'powershell.exe' "-NonInteractive -Command `"$ps`"" $proj
  Check ($r.Out -match [regex]::Escape($want) -and $r.Out -notmatch 'disabled on this system|cannot be loaded') "Windows PowerShell 5.1 with its profile: no script errors ($($r.Out.Trim()))"
  $r = Run 'cmd.exe' '/d /c claude "a b" c' $proj
  Check ($r.Out -match [regex]::Escape($want) -and $r.Out -match [regex]::Escape('A1=[a b] A2=[c]')) "cmd.exe ($($r.Out.Trim()))"
  $bash = Join-Path $env:ProgramFiles 'Git\bin\bash.exe'
  if (Test-Path $bash) {
    $r = Run $bash "-c `"claude 'a b' c`"" $proj
    Check ($r.Out -match [regex]::Escape($want) -and $r.Out -match [regex]::Escape('A1=[a b] A2=[c]')) "Git Bash ($($r.Out.Trim()))"
  } else { Check (-not $RequireGitBash) 'Git Bash is installed' }
  $r = Run 'cmd.exe' '/d /c claude x y' $other
  Check ($r.Out -match 'CFG=\r?\n' -and $r.Out -match 'A1=\[x\]') "a folder with no rule uses the primary account ($($r.Out.Trim()))"

  # ---- the old npm leftovers can't be picked: extensionless script and claude.ps1 never run
  $r = Anchor-Run $Anchor @('exec', '--', 'claude', 'z')
  Check ($r.Out -match 'A1=\[z\]' -and $r.Out -notmatch 'BLOCKED|extensionless') 'the resolver runs claude.cmd, not the ps1 or the extensionless script'

  # ---- profile line only where the policy allows scripts; a profile holding only our line is deleted again
  Remove-Item $profile51 -Force
  Set-Policy 'RemoteSigned'
  $r = Anchor-Run $Anchor 'install'
  Check ((Test-Path $profile51) -and ((Get-Content -Raw $profile51) -match '# claude-anchor')) 'RemoteSigned: the profile line is added'
  $r = Run 'powershell.exe' "-NonInteractive -Command `"$ps`"" $proj
  Check ($r.Out -match [regex]::Escape($want)) "RemoteSigned: claude still routed with the profile function ($($r.Out.Trim()))"
  [IO.File]::WriteAllBytes($profile51, $utf16)
  $r = Anchor-Run $Anchor 'install'
  Check ($r.Code -eq 0 -and $r.Out -match 'Left .* alone') 'a UTF-16 profile is a note, not a failure'
  Check ([Convert]::ToBase64String([IO.File]::ReadAllBytes($profile51)) -eq [Convert]::ToBase64String($utf16)) 'RemoteSigned: UTF-16 profile still untouched'
  Remove-Item $profile51 -Force
  $null = Anchor-Run $Anchor 'install'
  Set-Policy 'AllSigned'
  $r = Anchor-Run $Anchor 'install'
  Check (-not (Test-Path $profile51)) 'AllSigned: our line is removed and the profile that only held it is deleted'

  # ---- loops and impostors
  $realCmd = Get-Content -Raw (Join-Path $npm 'claude.cmd')
  [IO.File]::WriteAllText((Join-Path $npm 'claude.cmd'), "@echo off`r`nclaude %*`r`n")
  $r = Run 'cmd.exe' '/d /c claude x' $proj
  Check ($r.Code -ne 0 -and $r.Out -match 'started itself') "a claude that calls claude stops with a message ($($r.Out.Trim()))"
  [IO.File]::WriteAllText((Join-Path $npm 'claude.cmd'), $realCmd)
  $oursDir = Join-Path $work 'ours'
  New-Item -ItemType Directory -Force $oursDir | Out-Null
  Copy-Item $Anchor (Join-Path $oursDir 'claude.exe')
  $savedEnvPath = $env:Path; $env:Path = $oursDir; $env:APPDATA = Join-Path $work 'empty'
  $r = Anchor-Run $Anchor @('exec', '--', 'claude', 'x')
  $env:Path = $savedEnvPath; $env:APPDATA = $app
  Check ($r.Code -eq 127 -and $r.Out -match "isn't installed") 'a byte-identical copy of anchor.exe is not taken for claude'

  # ---- updating twice while a session runs through the shim
  $sess = Start-Process -FilePath cmd.exe -ArgumentList '/d /c claude sleep' -WorkingDirectory $proj -PassThru -WindowStyle Hidden
  Start-Sleep -Seconds 4
  $running = @(Get-Process claude -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq (Join-Path $shimDir 'claude.exe') })
  Check ($running.Count -gt 0) 'a session is running through the shim'
  $v1 = Variant 7; $v2 = Variant 13
  $r = Anchor-Run $v1 'install'
  Check ($r.Code -eq 0) "update 1 while a session runs ($($r.Out))"
  $r = Anchor-Run $v2 'install'
  Check ($r.Code -eq 0) "update 2 while a session runs ($($r.Out))"
  Check ((Get-FileHash (Join-Path $shimDir 'claude.exe')).Hash -eq (Get-FileHash $v2).Hash) 'the shim is the newest build'
  & taskkill /PID $sess.Id /T /F | Out-Null
  Start-Sleep -Seconds 2
  $r = Anchor-Run $v2 'install'
  Check (@(Get-ChildItem $shimDir -Filter '*.old*' -ErrorAction SilentlyContinue).Count -eq 0) 'earlier .old copies are cleaned up once nothing runs them'

  # ---- uninstall puts everything back
  $r = Anchor-Run (Join-Path $ahome 'bin\anchor.exe') 'uninstall'
  Write-Host $r.Out
  Check ($r.Code -eq 0) 'anchor uninstall'
  $after = Get-UserPath
  Check ($after.Raw -eq $basePath -and $after.Kind -eq 'ExpandString') 'PATH is back exactly as it was'
  Check (-not (Test-Path (Join-Path $shimDir 'claude.exe'))) 'shim removed'
  Check ((Get-ItemProperty $arKey).AutoRun -eq 'echo pre >nul') 'foreign AutoRun content kept'
} finally {
  Set-Policy $savedPolicy
  Set-UserPath $(if ($savedPath.Raw) { $savedPath.Raw } else { '' })
  if ($null -eq $savedAutoRun) { Remove-ItemProperty $arKey AutoRun -ErrorAction SilentlyContinue } else { Set-ItemProperty $arKey AutoRun $savedAutoRun }
  foreach ($f in $savedProfiles.Keys) {
    if ($null -eq $savedProfiles[$f]) { Remove-Item $f -ErrorAction SilentlyContinue } else { [IO.File]::WriteAllBytes($f, $savedProfiles[$f]) }
  }
}
if ($script:failed -gt 0) { Write-Host "$($script:failed) check(s) failed"; exit 1 }
Write-Host 'all checks passed'
