#requires -Version 5.1
<#
.SYNOPSIS
    Collect per-DC replication state and age evidence.
.DESCRIPTION
    Original read-only diagnostic. Reports contain sensitive directory metadata. Store securely.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Server,
    [ValidateRange(1,720)][int]$WarnAfterHours = 24,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$OutputPath
)

$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory -ErrorAction Stop
$run = Join-Path $OutputPath ('AD-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,8))
New-Item -ItemType Directory -Path $run -Force | Out-Null
$results = [ordered]@{}
function Invoke-Check {
    param([string]$Name,[scriptblock]$Check)
    try {
        $data = @(& $Check)
        $results[$Name] = [ordered]@{ Status = 'Collected'; Count = $data.Count; Data = $data; Error = $null }
    } catch {
        $results[$Name] = [ordered]@{ Status = 'Error'; Count = 0; Data = @(); Error = $_.Exception.Message }
        Write-Warning ('{0}: {1}' -f $Name,$_.Exception.Message)
    }
}
function Complete-Report {
    $report = [ordered]@{ GeneratedUtc = [datetime]::UtcNow.ToString('o'); Server = $Server; Checks = $results }
    $report | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath (Join-Path $run 'report.json') -Encoding UTF8
    $rows = foreach ($name in $results.Keys) {
        $item = $results[$name]
        if ($item.Count -gt 0) {
            $item.Data | Export-Csv -LiteralPath (Join-Path $run ($name + '.csv')) -NoTypeInformation -Encoding UTF8
        }
        [pscustomobject]@{ Check = $name; Status = $item.Status; Count = $item.Count; Error = $item.Error }
    }
    $rows | ConvertTo-Html -Title 'AD diagnostic evidence' -PreContent '<h1>AD diagnostic evidence</h1><p>Collected is not a health verdict. Review the JSON and CSV evidence.</p>' | Set-Content -LiteralPath (Join-Path $run 'summary.html') -Encoding UTF8
    Write-Host ('Reports saved to: ' + $run)
    if (@($results.Values | Where-Object { $_.Status -eq 'Error' }).Count -gt 0) { exit 2 }
}

$dcs = @(Get-ADDomainController -Filter * -Server $Server)
$cutoff = (Get-Date).AddHours(-$WarnAfterHours)
foreach ($dc in $dcs) {
    $name = $dc.HostName
    $suffix = $name -replace '[^a-zA-Z0-9.-]','_'
    Invoke-Check ('partners_' + $suffix) {
        Get-ADReplicationPartnerMetadata -Target $name -Scope Server -Partition * -PartnerType Inbound -Server $name | Select-Object Server,Partner,Partition,LastReplicationAttempt,LastReplicationSuccess,ConsecutiveReplicationFailures,LastReplicationResult,@{n='AgeFlag';e={-not $_.LastReplicationSuccess -or $_.LastReplicationSuccess -lt $cutoff}}
    }
    Invoke-Check ('failures_' + $suffix) {
        Get-ADReplicationFailure -Target $name -Scope Server -Server $name | Select-Object Server,Partner,FailureCount,FirstFailureTime,LastError
    }
    Invoke-Check ('queue_' + $suffix) {
        Get-ADReplicationQueueOperation -Server $name | Select-Object Server,Partner,Partition,OperationType,EnqueueTime,Priority
    }
}
Complete-Report
