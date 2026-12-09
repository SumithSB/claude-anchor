# Anchor (formerly Claude Anchor) installer for Windows (PowerShell 5.1+, x64 or Windows 11 on ARM).
#   irm https://raw.githubusercontent.com/SumithSB/claude-anchor/main/install.ps1 | iex
# Env: CLAUDE_ANCHOR_NO_SHELL=1 (skip the claude.exe shim, the PATH entry and the profile line), CLAUDE_ANCHOR_NO_LAUNCH=1
# CI only: CLAUDE_ANCHOR_TEST_ASSETS=<folder> installs the CLI from release files in that folder (checksums still verified)
# instead of the GitHub release, and skips the app.
# The installer is unsigned, so SmartScreen may warn when the app first runs.
# Keep this file ASCII: PowerShell 5.1 reads a download without a BOM as ANSI.

function Install-ClaudeAnchor {
  $ErrorActionPreference = 'Stop'
  $ProgressPreference = 'SilentlyContinue'
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  $repo = 'SumithSB/claude-anchor'
  function Step($m) { Write-Host "==> $m" }

  # 32-bit PowerShell on 64-bit Windows reports x86 here and the real architecture in the second variable.
  $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
  if ($arch -eq 'ARM64') {
    if ([Environment]::OSVersion.Version.Build -lt 22000) { throw 'Windows on ARM needs Windows 11 (it runs the x64 build through emulation).' }
  } elseif ($arch -ne 'AMD64') { throw "Only 64-bit Windows has a prebuilt release; found $arch." }

  $log = Join-Path $env:TEMP 'claude-anchor-install.log'
  $logging = $false
  try { Start-Transcript -Path $log -Force | Out-Null; $logging = $true } catch { }
  $tmp = Join-Path ([IO.Path]::GetTempPath()) ("claude-anchor-" + [Guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $tmp | Out-Null
  $local = $env:CLAUDE_ANCHOR_TEST_ASSETS
  try {
    if (-not $local) {
      Step 'Looking for the latest release'
      $rel = Invoke-RestMethod "https://api.github.com/repos/$repo/releases/latest"
    }

    # Download an asset matching $pattern plus its .sha256 and verify it. Returns the local path.
    function Get-Asset($pattern) {
      $f = $null
      if ($local) {
        $src = Get-ChildItem $local | Where-Object { $_.Name -match $pattern } | Select-Object -First 1
        if (-not $src) { throw "No file matching $pattern in $local." }
        Step "Using $($src.Name)"
        $f = Join-Path $tmp $src.Name
        Copy-Item $src.FullName $f
        $sf = Join-Path $tmp ($src.Name + '.sha256')
        Copy-Item ($src.FullName + '.sha256') $sf
      } else {
        $a = $rel.assets | Where-Object { $_.name -match $pattern -and $_.name -notmatch '\.sha256$' } | Select-Object -First 1
        $s = $rel.assets | Where-Object { $_.name -match ($pattern.TrimEnd('$') + '\.sha256$') } | Select-Object -First 1
        if (-not $a -or -not $s) { throw "The latest release has no asset matching $pattern (or its .sha256)." }
        Step "Downloading $($a.name)"
        $f = Join-Path $tmp $a.name
        Invoke-WebRequest -UseBasicParsing -Uri $a.browser_download_url -OutFile $f
        $sf = Join-Path $tmp $s.name
        Invoke-WebRequest -UseBasicParsing -Uri $s.browser_download_url -OutFile $sf
      }
      $want = ((Get-Content -Raw $sf).Trim() -split '\s+')[0]
      # .NET, not Get-FileHash / Expand-Archive: those are script modules, which a Restricted policy can block.
      $sha = [Security.Cryptography.SHA256]::Create(); $fs = [IO.File]::OpenRead($f)
      try { $got = [BitConverter]::ToString($sha.ComputeHash($fs)) -replace '-', '' } finally { $fs.Dispose(); $sha.Dispose() }
      if ($want -ne $got) { throw "Checksum mismatch for $(Split-Path $f -Leaf). Retry later." }
      $f
    }

    if (-not $local) { $setup = Get-Asset '-setup\.exe$' }
    $zip = Get-Asset 'windows-x86_64\.zip$'

    if (-not $local) {
      Step 'Installing the app (per-user, silent)'
      $old = @(Get-Process claude-anchor -ErrorAction SilentlyContinue)
      if ($old.Count -gt 0) {
        $old | Stop-Process -Force -ErrorAction SilentlyContinue
        $old | Wait-Process -Timeout 20 -ErrorAction SilentlyContinue
        if (Get-Process claude-anchor -ErrorAction SilentlyContinue) { throw 'The running Anchor would not quit. Quit it from the tray, then run this again.' }
      }
      # 0.8 renamed the app: remove the 'Claude Anchor' install so the two don't sit side by side, and carry over start at login.
      $run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
      $hadLogin = $null -ne (Get-ItemProperty $run -Name 'Claude Anchor' -ErrorAction SilentlyContinue)
      $oldKey = Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue |
        Where-Object { (Get-ItemProperty $_.PSPath).DisplayName -eq 'Claude Anchor' } | Select-Object -First 1
      if ($oldKey) {
        $un = ((Get-ItemProperty $oldKey.PSPath).UninstallString).Trim('"')
        if (Test-Path $un) { Step 'Removing Claude Anchor (renamed to Anchor; settings are kept)'; Start-Process -FilePath $un -ArgumentList '/S' -Wait }
      }
      Remove-ItemProperty $run -Name 'Claude Anchor' -ErrorAction SilentlyContinue
      $p = Start-Process -FilePath $setup -ArgumentList '/S' -Wait -PassThru
      if ($p.ExitCode -ne 0) { throw "The installer exited with code $($p.ExitCode)." }
    }

    Step 'Installing the anchor CLI'
    $dir = Join-Path $tmp 'cli'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, $dir)
    $anchor = Join-Path $dir 'anchor.exe'
    $ahome = if ($env:CLAUDE_ANCHOR_HOME) { $env:CLAUDE_ANCHOR_HOME } else { Join-Path $HOME '.claude-anchor' }
    $shim = Join-Path $ahome 'shim'
    if ($env:CLAUDE_ANCHOR_NO_SHELL -eq '1') {
      Step 'Skipping the claude shim, PATH entry and profile line (CLAUDE_ANCHOR_NO_SHELL=1)'
      New-Item -ItemType Directory -Force (Join-Path $ahome 'bin') | Out-Null
      Copy-Item $anchor (Join-Path $ahome 'bin\anchor.exe') -Force
      Copy-Item $anchor (Join-Path $ahome 'bin\claude-wrapper.exe') -Force
    } else {
      # Capture both streams so a failure says why (PowerShell 5.1 can hide native stderr under iex).
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $out = & $anchor install 2>&1 | ForEach-Object { "$_" }
      $code = $LASTEXITCODE; $ErrorActionPreference = $prev
      $out | ForEach-Object { Write-Host "  $_" }
      if ($code -eq -1073741515) { throw 'anchor.exe could not start: a system DLL is missing (0xC0000135). Install the Microsoft Visual C++ Redistributable (x64) from https://aka.ms/vs/17/release/vc_redist.x64.exe, then run this again.' }
      if ($code -ne 0) { throw "anchor install failed (exit $code): $($out -join ' ')" }
    }

    $exe = Join-Path $env:LOCALAPPDATA 'Anchor\claude-anchor.exe'
    if (-not (Test-Path $exe)) { $exe = Join-Path $env:LOCALAPPDATA 'Claude Anchor\claude-anchor.exe' }   # releases before 0.8
    if (-not $local -and $hadLogin -and (Test-Path $exe)) { Set-ItemProperty $run -Name 'Anchor' -Value "`"$exe`"" }
    if ($local) { }
    elseif ($env:CLAUDE_ANCHOR_NO_LAUNCH -eq '1') { Step 'Skipping launch (CLAUDE_ANCHOR_NO_LAUNCH=1)' }
    elseif (Test-Path $exe) { Step 'Launching Anchor'; Start-Process $exe }

    Write-Host ''
    Write-Host 'Installed:'
    if (-not $local) { Write-Host "  App: $exe" }
    Write-Host "  CLI: $(Join-Path $ahome 'bin\anchor.exe')"
    if ($env:CLAUDE_ANCHOR_NO_SHELL -ne '1') { Write-Host "  Routing: a claude.exe in $shim, first on your user PATH (works in PowerShell, cmd and Git Bash)" }
    Write-Host 'Next: click the anchor in the system tray, then Accounts -> Add account. Open a new terminal for `claude` to be routed.'

    # This session's PATH is stale: read it back from the registry, then check what `claude` now means.
    $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    $found = @(Get-Command claude -All -CommandType Application -ErrorAction SilentlyContinue)
    $inShim = { param($c) $c.Source.StartsWith($shim + '\', [StringComparison]::OrdinalIgnoreCase) }
    $real = $found | Where-Object { -not (& $inShim $_) } | Select-Object -First 1
    if ($env:CLAUDE_ANCHOR_NO_SHELL -ne '1' -and $found.Count -gt 0 -and -not (& $inShim $found[0])) {
      Write-Warning "'claude' still resolves to $($found[0].Source), which comes before Claude Anchor's shim on the PATH (probably the system PATH, which is searched before your user PATH). Remove or move it, or 'claude' won't be routed."
    }
    if (-not $real) {
      Write-Warning 'Claude Code CLI not found. Install it with: irm https://claude.ai/install.ps1 | iex'
    }
  } catch {
    if ($logging) { Write-Host "The install log is at $log" }
    throw
  } finally {
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    if ($logging) { try { Stop-Transcript | Out-Null } catch { } }
  }
}

try { Install-ClaudeAnchor } catch { Write-Error "error: $($_.Exception.Message)" }
