# SPDX-License-Identifier: Apache-2.0
<#
.SYNOPSIS
  Installs the liso CLI on Windows from a GitHub release of Liso-Vault/liso, after checking it.

.DESCRIPTION
  1. If cosign is on PATH, verifies the Sigstore signature of SHA256SUMS against this
     repository's release workflow for exactly that tag (keyless; identity
     https://github.com/Liso-Vault/liso/.github/workflows/release-cli.yml@refs/tags/cli-v<version>,
     issuer https://token.actions.githubusercontent.com).
  2. Checks the archive's SHA-256 against SHA256SUMS.
  3. Checks that the archive holds only paths under its own top folder.
  4. Checks the Authenticode signature of liso.exe and every DLL (Valid, or NotSigned for an
     UNSIGNED release, which prints a warning; anything else stops the install).
  Without cosign only steps 2-4 run: that catches a corrupted download, not a forged one.
  It talks only to GitHub. No telemetry, no administrator rights; it changes only -InstallDir
  and, unless -NoPath, the user PATH.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File install.ps1 -Version 0.1.0
#>
[CmdletBinding()]
param(
  [string]$Version = $env:LISO_VERSION,
  [string]$InstallDir = $(if ($env:LISO_INSTALL_DIR) { $env:LISO_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA 'Programs\liso' }),
  [switch]$RequireCosign,
  [switch]$NoCosign,
  [switch]$VerifyOnly,
  [switch]$NoPath,
  [switch]$Yes,
  # A mirror of the release files (https only); the signature identity check is unchanged.
  [string]$BaseUrl = $env:LISO_BASE_URL
)

Set-StrictMode -Version 3
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$Repo = 'Liso-Vault/liso'
$Workflow = 'release-cli.yml'
$OidcIssuer = 'https://token.actions.githubusercontent.com'
$Target = 'windows-x64'

function Say([string]$Message) { Write-Host "liso-install: $Message" }
function Fail([string]$Message) { throw "liso-install: error: $Message" }

if ($RequireCosign -and $NoCosign) { Fail '-RequireCosign and -NoCosign exclude each other' }
if ($env:LISO_REQUIRE_COSIGN -eq '1') { $RequireCosign = $true }

# TLS 1.2+ for Windows PowerShell 5.1.
try {
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch { }

if ([Environment]::Is64BitOperatingSystem -eq $false) { Fail 'liso needs 64-bit Windows' }
$cpu = $env:PROCESSOR_ARCHITEW6432
if (-not $cpu) { $cpu = $env:PROCESSOR_ARCHITECTURE }
if ($cpu -eq 'ARM64') { Say 'warning: no native ARM64 build yet; installing x64 (runs under emulation)' }

function Get-Web([string]$Url, [string]$OutFile) {
  $params = @{ Uri = $Url; UseBasicParsing = $true; Headers = @{ 'User-Agent' = 'liso-install' } }
  if ($OutFile) { $params.OutFile = $OutFile }
  Invoke-WebRequest @params
}

if ($BaseUrl) {
  if ($BaseUrl -notmatch '^https://') { Fail 'BaseUrl / LISO_BASE_URL must be https://' }
  if (-not $Version) { Fail 'BaseUrl needs -Version' }
}

if ($Version) {
  $Version = $Version -replace '^(cli-v|v)', ''
} else {
  Say 'looking up the newest liso CLI release'
  $releases = Invoke-RestMethod -UseBasicParsing -Headers @{ 'User-Agent' = 'liso-install'; Accept = 'application/vnd.github+json' } `
    -Uri "https://api.github.com/repos/$Repo/releases?per_page=100"
  $latest = $releases | Where-Object { $_.tag_name -like 'cli-v*' -and -not $_.prerelease -and -not $_.draft } | Select-Object -First 1
  if (-not $latest) { Fail 'could not find a cli-v* release; pass -Version' }
  $Version = $latest.tag_name.Substring(5)
}
if ($Version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?$') { Fail "not a version: $Version" }

$Tag = "cli-v$Version"
$Name = "liso-$Version-$Target"
$Archive = "$Name.zip"
if (-not $BaseUrl) { $BaseUrl = "https://github.com/$Repo/releases/download/$Tag" }
$BaseUrl = $BaseUrl.TrimEnd('/')

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("liso-install-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
  Say "downloading liso $Version for $Target"
  $archivePath = Join-Path $tmp $Archive
  $sumsPath = Join-Path $tmp 'SHA256SUMS'
  Get-Web "$BaseUrl/$Archive" $archivePath
  Get-Web "$BaseUrl/SHA256SUMS" $sumsPath

  # 1. Sigstore signature of SHA256SUMS
  $identity = "https://github.com/$Repo/.github/workflows/$Workflow@refs/tags/$Tag"
  $cosign = Get-Command cosign -ErrorAction SilentlyContinue
  if (-not $NoCosign -and $cosign) {
    $bundlePath = Join-Path $tmp 'SHA256SUMS.sigstore.json'
    try { Get-Web "$BaseUrl/SHA256SUMS.sigstore.json" $bundlePath }
    catch { Fail 'this release has no SHA256SUMS.sigstore.json; refusing (use -NoCosign to accept checksum-only)' }
    $out = & $cosign.Source verify-blob --bundle $bundlePath --certificate-identity $identity `
      --certificate-oidc-issuer $OidcIssuer $sumsPath 2>&1
    if ($LASTEXITCODE -ne 0) {
      $out | ForEach-Object { Write-Host $_ }
      Fail "Sigstore signature of SHA256SUMS did NOT verify for $identity"
    }
    Say "signature ok: SHA256SUMS was signed by $identity"
  } elseif ($RequireCosign) {
    Fail 'cosign is not installed (https://docs.sigstore.dev/cosign/system_config/installation/)'
  } elseif ($NoCosign) {
    Say 'warning: -NoCosign: checking the SHA-256 only (integrity, not authenticity)'
  } else {
    Say 'warning: cosign is not installed: checking the SHA-256 only (integrity, not authenticity).'
    Say '         Install cosign, or verify by hand (dart/cli/README.md, "Verify a download").'
  }

  # 2. checksum
  $expected = $null
  foreach ($line in Get-Content -LiteralPath $sumsPath) {
    $parts = $line.Trim() -split '\s+', 2
    if ($parts.Count -eq 2 -and ($parts[1] -eq $Archive -or $parts[1] -eq "*$Archive")) { $expected = $parts[0].ToLowerInvariant(); break }
  }
  if (-not $expected -or $expected -notmatch '^[0-9a-f]{64}$') { Fail "$Archive is not listed in SHA256SUMS" }
  $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $archivePath).Hash.ToLowerInvariant()
  if ($actual -ne $expected) { Fail "SHA-256 mismatch for $Archive (expected $expected, got $actual)" }
  Say "checksum ok: $actual"

  # 3. unpack, refusing paths outside the top folder
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $zip = [IO.Compression.ZipFile]::OpenRead($archivePath)
  try {
    foreach ($entry in $zip.Entries) {
      $p = $entry.FullName -replace '\\', '/'
      if (-not ($p -eq "$Name/" -or $p.StartsWith("$Name/")) -or ("/$p/" -like '*/../*')) {
        Fail "unexpected path in archive: $($entry.FullName)"
      }
    }
  } finally { $zip.Dispose() }
  $extract = Join-Path $tmp 'x'
  [IO.Compression.ZipFile]::ExtractToDirectory($archivePath, $extract)
  $new = Join-Path $extract $Name
  $exe = Join-Path $new 'bin\liso.exe'
  if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { Fail 'archive has no bin\liso.exe' }

  # 4. Authenticode
  $unsigned = 0
  foreach ($f in Get-ChildItem -LiteralPath $new -Recurse -File | Where-Object { $_.Extension -in '.exe', '.dll' }) {
    $sig = Get-AuthenticodeSignature -LiteralPath $f.FullName
    switch ($sig.Status) {
      'Valid' { Say "Authenticode ok: $($f.Name): $($sig.SignerCertificate.Subject)" }
      'NotSigned' { $unsigned++ }
      default { Fail "$($f.Name): Authenticode status $($sig.Status) ($($sig.StatusMessage))" }
    }
  }
  if ($unsigned -gt 0) { Say "warning: $unsigned file(s) are not Authenticode signed (an UNSIGNED build)" }

  if ($VerifyOnly) {
    Say "verified $Archive; -VerifyOnly, not installing"
    return
  }

  # install: swap the folder, keep the old one until the new one is in place
  if (Test-Path -LiteralPath $InstallDir) {
    if (-not (Test-Path -LiteralPath (Join-Path $InstallDir 'bin\liso.exe'))) {
      Fail "$InstallDir exists and is not a liso install; choose another -InstallDir"
    }
    if (-not $Yes) {
      $answer = Read-Host "liso-install: replace the liso install in $InstallDir? [y/N]"
      if ($answer -notmatch '^(y|yes)$') { Fail 'cancelled' }
    }
  }
  $parent = Split-Path -Parent $InstallDir
  if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
  $old = "$InstallDir.old.$PID"
  if (Test-Path -LiteralPath $InstallDir) { Move-Item -LiteralPath $InstallDir -Destination $old }
  try {
    Move-Item -LiteralPath $new -Destination $InstallDir
  } catch {
    if (Test-Path -LiteralPath $old) { Move-Item -LiteralPath $old -Destination $InstallDir }
    Fail "could not move the new version into $InstallDir (is liso running?)"
  }
  if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Recurse -Force }

  $binDir = Join-Path $InstallDir 'bin'
  $installed = & (Join-Path $binDir 'liso.exe') --version
  if ($LASTEXITCODE -ne 0) { Fail 'installed, but liso --version failed' }
  Say "installed liso $installed in $InstallDir"

  if (-not $NoPath) {
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $entries = @()
    if ($userPath) { $entries = @($userPath -split ';' | Where-Object { $_ }) }
    if ($entries -notcontains $binDir) {
      [Environment]::SetEnvironmentVariable('Path', ((@($entries) + $binDir) -join ';'), 'User')
      Say "added $binDir to your user PATH; open a new terminal to use liso"
    }
  }
} finally {
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
