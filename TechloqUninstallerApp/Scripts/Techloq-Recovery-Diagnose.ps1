#Requires -Version 5.1
#Requires -RunAsAdministrator
param([switch]$RemovePolicyAndTask)
. (Join-Path $PSScriptRoot 'Techloq-Uninstall-Common.ps1')
$ErrorActionPreference='Stop'
function Invoke-BoundedCiTool {
    param([string[]]$Arguments,[int]$TimeoutSeconds=30)
    $stdout=Join-Path $env:TEMP ('tq-ci-'+[guid]::NewGuid().ToString('N')+'.out')
    $stderr=Join-Path $env:TEMP ('tq-ci-'+[guid]::NewGuid().ToString('N')+'.err')
    try{
        $process=Start-Process -FilePath (Join-Path $env:windir 'System32\CiTool.exe') -ArgumentList $Arguments -PassThru -WindowStyle Hidden -RedirectStandardOutput $stdout -RedirectStandardError $stderr
        if(-not$process.WaitForExit($TimeoutSeconds*1000)){return [pscustomobject]@{Completed=$false;ExitCode=$null;Output='CiTool timed out; process was not killed.'}}
        $output=@();if(Test-Path $stdout){$output+=Get-Content $stdout};if(Test-Path $stderr){$output+=Get-Content $stderr}
        [pscustomobject]@{Completed=$true;ExitCode=$process.ExitCode;Output=($output-join [Environment]::NewLine)}
    }finally{Remove-Item $stdout,$stderr -Force -ErrorAction SilentlyContinue}
}
$state=Get-TqState
$task=Get-ScheduledTask -TaskName $script:TechloqConfig.TaskName -ErrorAction SilentlyContinue
$policyId=if($state){[string](Get-TqPropertyValue $state 'PolicyId')}else{''}
$inventoryResult=if($policyId){Invoke-BoundedCiTool -Arguments @('-lp') -TimeoutSeconds 20}else{$null}
$policyPresent=if($inventoryResult-and$inventoryResult.Completed){$inventoryResult.Output -match [regex]::Escape($policyId.Trim('{}'))}else{$null}
$tpd=(sc.exe query tpd 2>&1|Out-String).Trim()
$events=@(Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-CodeIntegrity/Operational';Id=3077;StartTime=(Get-Date).AddDays(-7)} -ErrorAction SilentlyContinue|Where-Object Message -match 'tpd')
[pscustomobject]@{
    State=if($state){Get-TqPropertyValue $state 'Stage' 'LegacyState'}else{'NoState'}
    PolicyId=$policyId
    PolicyInventoryCompleted=if($inventoryResult){$inventoryResult.Completed}else{$false}
    PolicyPresent=$policyPresent
    ScheduledTaskPresent=($null-ne$task)
    ScheduledTaskState=if($task){[string]$task.State}else{''}
    TpdServiceOutput=$tpd
    RecentTpdBlockEvents3077=$events.Count
    ResultFilePresent=(Test-Path $script:ResultFile)
    VerificationFilePresent=(Test-Path $script:VerificationFile)
}|Format-List
if($RemovePolicyAndTask){
    Write-Warning 'Explicit recovery requested: remove only the exact saved policy and cleanup task. No Techloq product cleanup will run.'
    if($policyId){
        $remove=Invoke-BoundedCiTool -Arguments @('-rp',$policyId) -TimeoutSeconds 45
        Write-Output $remove.Output
        if(-not$remove.Completed -or $remove.ExitCode-ne 0){Set-TqState @{Stage='RecoveryRequired';RecoveryRequired=$true;PolicyRemovalFailed=$true};throw 'Exact policy removal was not confirmed. Task and State.json were preserved.'}
        Write-Output '[OK] Exact saved policy removal command completed.'
    }
    if($task){Unregister-ScheduledTask -TaskName $script:TechloqConfig.TaskName -Confirm:$false -ErrorAction Stop;Write-Output '[OK] Cleanup task removed.'}
    Set-TqState @{Stage='RecoveryPolicyAndTaskRemoved';RecoveryRequired=$false;PolicyRemoved=$true}
}
