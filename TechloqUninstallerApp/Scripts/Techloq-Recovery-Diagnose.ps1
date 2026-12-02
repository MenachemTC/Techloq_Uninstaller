#Requires -Version 5.1
#Requires -RunAsAdministrator
param([switch]$RemovePolicyAndTask)
. (Join-Path $PSScriptRoot 'Techloq-Uninstall-Common.ps1')
$ErrorActionPreference='Stop'
$state=Get-TqState
$task=Get-ScheduledTask -TaskName $script:TechloqConfig.TaskName -ErrorAction SilentlyContinue
$inventory='';$policyPresent=$false
if($state -and (Get-TqPropertyValue $state 'PolicyId')){
    $inventory=(& "$env:windir\System32\CiTool.exe" -lp 2>&1|Out-String)
    $policyPresent=$inventory -match [regex]::Escape(([string]$state.PolicyId).Trim('{}'))
}
$tpd=(sc.exe query tpd 2>&1|Out-String).Trim()
$events=@(Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-CodeIntegrity/Operational';Id=3077;StartTime=(Get-Date).AddDays(-7)} -ErrorAction SilentlyContinue|Where-Object Message -match 'tpd')
[pscustomobject]@{
    State=if($state){Get-TqPropertyValue $state 'Stage' 'LegacyState'}else{'NoState'}
    PolicyId=if($state){Get-TqPropertyValue $state 'PolicyId'}else{$null}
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
    if($task){Unregister-ScheduledTask -TaskName $script:TechloqConfig.TaskName -Confirm:$false -ErrorAction Stop;Write-Output '[OK] Cleanup task removed.'}
    if($policyPresent){
        $output=& "$env:windir\System32\CiTool.exe" -rp ([string]$state.PolicyId) 2>&1;$exit=$LASTEXITCODE;$output|ForEach-Object{Write-Output "[CiTool] $_"}
        if($exit-ne 0){throw "Exact policy removal failed with exit code $exit. State was preserved."}
        Write-Output '[OK] Exact saved policy removed.'
    }
    Set-TqState @{Stage='RecoveryPolicyAndTaskRemoved';RecoveryRequired=$false}
}
