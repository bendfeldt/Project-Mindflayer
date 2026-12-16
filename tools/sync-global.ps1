#requires -Version 7.4

[CmdletBinding()]
param()

Write-Output 'Refresh the global toolkit from the latest release with an explicit tool list:'
Write-Output '  & ([scriptblock]::Create((Invoke-RestMethod ''https://github.com/bendfeldt/Project-Mindflayer/releases/latest/download/bootstrap.ps1''))) -Global -Tools <tools>'
Write-Output 'Files you edited are kept; add -Force to back them up and replace them.'
