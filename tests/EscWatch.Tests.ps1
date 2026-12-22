# Tests the triple-Esc counting logic in scripts\Watch-EscapeRecovery.ps1. It compiles the script's
# inline C# together with tests\EscWatch.Tests.cs and runs the test cases there. Listens to no
# keyboard, changes no display settings and needs no administrator rights:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\EscWatch.Tests.ps1
# It also runs in PowerShell 7, including on Linux: pwsh -NoProfile -File tests/EscWatch.Tests.ps1
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$listener = Join-Path (Join-Path $repo 'scripts') 'Watch-EscapeRecovery.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ('vdd-escwatch-' + [guid]::NewGuid().ToString('N'))

# Read the inline C# from the listener's Add-Type call without running the listener.
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($listener, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors -and $parseErrors.Count -gt 0) { throw "scripts\Watch-EscapeRecovery.ps1 has syntax errors: $($parseErrors[0].Message)" }
$addTypes = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Add-Type' }, $true)
$sources = @($addTypes | ForEach-Object { $_.CommandElements } |
    Where-Object { $_ -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $_.StringConstantType -eq 'SingleQuotedHereString' })
if ($sources.Count -ne 1) { throw "Expected one inline C# block in scripts\Watch-EscapeRecovery.ps1, found $($sources.Count)" }

try {
    # Two files, because each has its own using directives. Both go into one assembly.
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    $source = Join-Path $root 'EscWatch.cs'
    [IO.File]::WriteAllText($source, $sources[0].Value)
    Add-Type -Path $source, (Join-Path $PSScriptRoot 'EscWatch.Tests.cs')
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
$failed = [EscWatchTests]::Run()
if ($failed) { Write-Host "$failed failed"; exit 1 }
Write-Host 'All passed'
