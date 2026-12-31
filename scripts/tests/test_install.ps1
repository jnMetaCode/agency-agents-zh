# Regression tests for the Windows installer; no actual AI tools are invoked.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$scripts = Split-Path -Parent $PSScriptRoot
$installer = Join-Path $scripts 'install.ps1'
$root = Join-Path ([System.IO.Path]::GetTempPath()) ('agency-install-tests-' + [Guid]::NewGuid().ToString('N'))
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$envNames = @('USERPROFILE', 'LOCALAPPDATA', 'HERMES_HOME', 'DEERFLOW_SKILLS_DIR', 'PATH')
$oldEnv = @{}
foreach ($name in $envNames) { $oldEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }

function New-Fixture([string]$name) {
    $fixture = Join-Path $root $name
    foreach ($directory in @('scripts', 'integrations', 'home', 'local', 'project')) {
        New-Item -ItemType Directory -Path (Join-Path $fixture $directory) -Force | Out-Null
    }
    Copy-Item -LiteralPath $installer -Destination (Join-Path $fixture 'scripts\install.ps1')
    return $fixture
}

function Add-Converted([string]$fixture, [string]$relativePath) {
    $file = Join-Path (Join-Path $fixture 'integrations') $relativePath
    New-Item -ItemType Directory -Path (Split-Path -Parent $file) -Force | Out-Null
    Set-Content -LiteralPath $file -Value 'fixture' -Encoding ASCII
}

function Run-Installer([string]$fixture, [string]$tool) {
    $env:USERPROFILE = Join-Path $fixture 'home'
    $env:LOCALAPPDATA = Join-Path $fixture 'local'
    $env:HERMES_HOME = ''
    $env:DEERFLOW_SKILLS_DIR = ''
    $env:PATH = "$env:SystemRoot\System32"
    Push-Location (Join-Path $fixture 'project')
    try {
        # Capture diagnostics so the return value is the exit code alone.
        & $ps -NoProfile -File (Join-Path $fixture 'scripts\install.ps1') -Tool $tool | Out-Host
        return $LASTEXITCODE
    } finally { Pop-Location }
}

$script:failures = @()
function Assert-Equal($expected, $actual, [string]$message) {
    if ($expected -ne $actual) {
        $script:failures += "$message (expected $expected, got $actual)"
    }
}

try {
    $fixture = New-Fixture 'missing-single'
    Assert-Equal 1 (Run-Installer $fixture 'codex') 'Missing conversion must return failure'
    Assert-Equal $false (Test-Path (Join-Path $fixture 'project\.codex\agents')) 'No destination on missing input'

    $fixture = New-Fixture 'success-single'
    Copy-Item -LiteralPath (Join-Path $scripts 'convert.ps1') -Destination (Join-Path $fixture 'scripts\convert.ps1')
    New-Item -ItemType Directory -Path (Join-Path $fixture 'engineering') | Out-Null
    Set-Content -LiteralPath (Join-Path $fixture 'engineering\sample.md') -Value @('---', 'name: sample', 'description: fixture', '---', 'Test agent') -Encoding ASCII
    & $ps -NoProfile -File (Join-Path $fixture 'scripts\convert.ps1') -Tool codex | Out-Host
    Assert-Equal 0 $LASTEXITCODE 'Conversion must succeed'
    Assert-Equal 0 (Run-Installer $fixture 'codex') 'A valid conversion must succeed'
    Assert-Equal $true (Test-Path (Join-Path $fixture 'project\.codex\agents\sample.toml')) 'Converted agent copied'

    foreach ($case in @('missing-all', 'blocked-all')) {
        $fixture = New-Fixture $case
        New-Item -ItemType Directory -Path (Join-Path $fixture 'home\.cursor'), (Join-Path $fixture 'home\.zcode') | Out-Null
        Add-Converted $fixture 'zcode\sample.md'
        if ($case -eq 'blocked-all') {
            Add-Converted $fixture 'cursor\rules\sample.mdc'
            Set-Content -LiteralPath (Join-Path $fixture 'project\.cursor') -Value 'not a directory'
        }
        Assert-Equal 1 (Run-Installer $fixture 'all') "$case must report a failed tool"
        Assert-Equal $true (Test-Path (Join-Path $fixture 'home\.zcode\agents\sample.md')) "$case must not stop later tools"
    }
    $fixture = New-Fixture 'hermes-profile'
    New-Item -ItemType Directory -Path (Join-Path $fixture 'home\.hermes\profiles\work'), (Join-Path $fixture 'home\.zcode') -Force | Out-Null
    Add-Converted $fixture 'hermes\engineering\sample\SKILL.md'
    Add-Converted $fixture 'zcode\sample.md'
    Assert-Equal 1 (Run-Installer $fixture 'all') 'Existing Hermes profile failure still returns failure'
    Assert-Equal $false (Test-Path (Join-Path $fixture 'home\.hermes\skills')) 'Do not install at the wrong Hermes root'
    Assert-Equal $true (Test-Path (Join-Path $fixture 'home\.zcode\agents\sample.md')) 'Hermes failure must not stop later tools'
    if ($script:failures.Count -gt 0) { throw ($script:failures -join [Environment]::NewLine) }
    Write-Host 'PASS: five isolated Windows installer scenarios'
} finally {
    foreach ($name in $envNames) { [Environment]::SetEnvironmentVariable($name, $oldEnv[$name], 'Process') }
    if (Test-Path -LiteralPath $root) {
        $resolved = (Resolve-Path -LiteralPath $root).Path
        $expectedRoot = [System.IO.Path]::GetFullPath($root)
        $tempPrefix = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath()).TrimEnd('\') + '\'
        if ($resolved -eq $expectedRoot -and $resolved.StartsWith($tempPrefix, [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
}
