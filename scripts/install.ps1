[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$Version = "latest",
    [switch]$GitHubMirror,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$GitHubMirrorArguments
)

$ErrorActionPreference = "Stop"
$repository = "accloud-proj/x-cmd"
$InstallDir = Join-Path $env:LOCALAPPDATA "x-cmd"
$builtInGitHubMirror = "https://github.uzfdafw.cc"
if ($GitHubMirrorArguments.Count -gt 1 -or ($GitHubMirrorArguments.Count -eq 1 -and -not $GitHubMirror)) {
    throw "Usage: install.ps1 [-Version VERSION] [-GitHubMirror [URL]]"
}
if ($GitHubMirror) {
    $GitHubMirrorUrl = if ($GitHubMirrorArguments.Count -eq 1) { $GitHubMirrorArguments[0] } else { $builtInGitHubMirror }
    if ($GitHubMirrorUrl -notmatch '^https?://') { $GitHubMirrorUrl = "https://$GitHubMirrorUrl" }
    $GitHubMirrorUrl = $GitHubMirrorUrl.TrimEnd('/')
}
else {
    $GitHubMirrorUrl = ""
}
$architecture = switch ([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()) {
    "X64" { "amd64" }
    "Arm64" { "arm64" }
    "X86" { "386" }
    default { throw "Unsupported architecture: $_" }
}
$asset = "x-cmd_windows_$architecture.zip"

if ($Version -eq "latest") {
    $releasePath = "latest/download"
}
else {
    if (-not $Version.StartsWith("v")) { $Version = "v$Version" }
    $releasePath = "download/$Version"
}
$checksumFile = [System.IO.Path]::GetFileNameWithoutExtension($asset) + "_sum.txt"

function Get-GitHubUrl([string]$FileName) {
    $target = "https://github.com/$repository/releases/$releasePath/$FileName"
    if ($GitHubMirrorUrl) { return "$GitHubMirrorUrl/$target" }
    return $target
}

function Invoke-GitHubDownload([string]$FileName, [string]$Destination) {
    try {
        Invoke-WebRequest -Uri (Get-GitHubUrl $FileName) -OutFile $Destination
    }
    catch {
        if ($GitHubMirrorUrl) { throw }
        $script:GitHubMirrorUrl = $builtInGitHubMirror
        Write-Warning "GitHub is unavailable. Switching to the built-in mirror."
        Invoke-WebRequest -Uri (Get-GitHubUrl $FileName) -OutFile $Destination
    }
}

function Add-PathProfile {
    $profilePath = $PROFILE.CurrentUserAllHosts
    $profileDirectory = Split-Path -Parent $profilePath
    New-Item -ItemType Directory -Path $profileDirectory -Force | Out-Null
    if ((Test-Path -LiteralPath $profilePath) -and (Select-String -LiteralPath $profilePath -Pattern '^# x-cmd PATH$' -Quiet)) {
        return
    }
    $pathLine = 'if (($env:Path -split '';'') -notcontains "$env:LOCALAPPDATA\x-cmd") { $env:Path = "$env:LOCALAPPDATA\x-cmd;$env:Path" }'
    Add-Content -LiteralPath $profilePath -Value "`n# x-cmd PATH`n$pathLine"
    Write-Host "Updated PATH configuration: $profilePath"
}

$temporaryDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ("x-cmd-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $temporaryDirectory | Out-Null
try {
    $archive = Join-Path $temporaryDirectory $asset
    $checksum = Join-Path $temporaryDirectory $checksumFile
    Write-Host "Downloading $asset..."
    Invoke-GitHubDownload $asset $archive
    Invoke-GitHubDownload $checksumFile $checksum

    $checksumLine = Get-Content $checksum | Where-Object { $_ -match "\s\*?$([regex]::Escape($asset))$" } | Select-Object -First 1
    if (-not $checksumLine) { throw "No checksum found for $asset" }
    $expected = ($checksumLine -split "\s+")[0].ToLowerInvariant()
    $actual = (Get-FileHash -Algorithm SHA256 $archive).Hash.ToLowerInvariant()
    if ($expected -ne $actual) { throw "Checksum verification failed for $asset" }

    Expand-Archive -Path $archive -DestinationPath $temporaryDirectory -Force
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    $installedPath = Join-Path $InstallDir "x-cmd.exe"
    Copy-Item (Join-Path $temporaryDirectory "x-cmd.exe") $installedPath -Force
    if ($GitHubMirrorUrl) {
        & $installedPath config set --github-mirror $GitHubMirrorUrl
        if ($LASTEXITCODE -ne 0) { throw "Failed to save GitHub routing settings" }
    }
    Write-Host "Installed executable: $installedPath"
    Add-PathProfile
    Write-Host "Restart PowerShell or reload its profile to use x-cmd."
}
finally {
    Remove-Item $temporaryDirectory -Recurse -Force -ErrorAction SilentlyContinue
}