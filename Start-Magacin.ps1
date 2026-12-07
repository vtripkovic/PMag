$ErrorActionPreference = 'Stop'
$server = Join-Path $PSScriptRoot 'server.ps1'
if (-not (Test-Path -LiteralPath $server -PathType Leaf)) {
    throw "Nedostaje server.ps1 u folderu $PSScriptRoot."
}

& $server
