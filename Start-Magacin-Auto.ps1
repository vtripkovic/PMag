$ErrorActionPreference = 'Stop'

$server = Join-Path $PSScriptRoot 'Start-Magacin.ps1'
$autoStarter = Join-Path $PSScriptRoot 'Start-Magacin-Auto.ps1'
$startup = [Environment]::GetFolderPath('Startup')
$linkPath = Join-Path $startup 'Magacin.lnk'
$shell = New-Object -ComObject WScript.Shell
$link = $shell.CreateShortcut($linkPath)
$link.TargetPath = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'
$link.Arguments = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $autoStarter + '"'
$link.WorkingDirectory = $PSScriptRoot
$link.Description = 'Pokreće Magacin lokalni server i otvara aplikaciju'
$link.Save()

$listening = Get-NetTCPConnection -State Listen -LocalPort 8765 -ErrorAction SilentlyContinue

if (-not $listening) {
    Start-Process -WindowStyle Hidden -FilePath 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' -ArgumentList @(
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        "`"$server`""
    )

    for ($attempt = 0; $attempt -lt 20; $attempt++) {
        Start-Sleep -Milliseconds 500
        $listening = Get-NetTCPConnection -State Listen -LocalPort 8765 -ErrorAction SilentlyContinue
        if ($listening) { break }
    }
}

if ($listening) {
    Start-Process 'https://localhost:8765'
}
