#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [ValidateSet('ManualCleanup','ScheduledPostBoot')]
    [string]$Mode = 'ManualCleanup'
)
$commonPath=Join-Path $PSScriptRoot 'Techloq-Uninstall-Common.ps1'
if(-not(Test-Path -LiteralPath $commonPath -PathType Leaf)){throw "Shared common module missing: $commonPath"}
. $commonPath
$ErrorActionPreference='Continue'
$WorkRoot=$script:TechloqConfig.WorkRoot
$StateFile=$script:StateFile
$TaskName=$script:TechloqConfig.TaskName
$Log=$script:CleanupLog
$Result=$script:ResultFile
$Verification=$script:VerificationFile
$Utf8NoBom=New-Object Text.UTF8Encoding($false)
New-Item -ItemType Directory -Path $WorkRoot -Force|Out-Null
function Write-Utf8([string]$Path,[string]$Text){[IO.File]::WriteAllText([IO.Path]::GetFullPath($Path),$Text,$Utf8NoBom)}
function Log([string]$Message,[string]$Level='INFO'){$line='[{0}] [{1}] {2}' -f (Get-Date -Format s),$Level,$Message;[IO.File]::AppendAllText([IO.Path]::GetFullPath($Log),$line+[Environment]::NewLine,$Utf8NoBom);Write-Output $line}
function Verify([string]$Category,[string]$Name,[scriptblock]$Test){$status='Unknown';$details='';try{$exists=&$Test;$status=if($exists){'Remaining'}else{'Removed'}}catch{$details=$_.Exception.Message};[pscustomobject]@{Category=$Category;Name=$Name;Status=$status;Details=$details}}
function Get-TpdServiceState {
    $text=(sc.exe query tpd 2>&1|Out-String)
    [pscustomobject]@{
        Text=$text.Trim()
        Absent=($text -match 'FAILED\s+1060' -or $text -match 'does not exist')
        Stopped=($text -match 'STATE\s*:\s*1\s+STOPPED')
        Running=($text -match 'STATE\s*:\s*4\s+RUNNING')
    }
}
function Test-PostBootBlockGate {
    param([object]$State)
    $timeout=[int](Get-TqPropertyValue $State 'PollTimeoutSeconds' 90)
    $installed=[datetime](Get-TqPropertyValue $State 'InstalledAt' (Get-Date).AddDays(-1))
    $deadline=(Get-Date).AddSeconds([Math]::Max(15,$timeout))
    do{
        $service=Get-TpdServiceState
        $event=@(Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-CodeIntegrity/Operational';Id=3077;StartTime=$installed} -ErrorAction SilentlyContinue|Where-Object{$_.Message -match 'tpd\.sys|\\tpd\.sys|\btpd\b'}|Select-Object -First 1)
        if($event.Count -gt 0 -and ($service.Absent -or $service.Stopped)){
            Log "POST-BOOT GATE PASSED: event 3077 found and tpd is stopped/absent. Service=$($service.Text)" 'OK'
            return $true
        }
        Log "Waiting for post-boot gate: 3077=$($event.Count -gt 0); tpdStoppedOrAbsent=$($service.Absent -or $service.Stopped)." 'INFO'
        Start-Sleep -Seconds 5
    }while((Get-Date)-lt$deadline)
    Log "FAILED SAFE: post-boot gate was not satisfied within $timeout seconds. Policy, task, and State.json are preserved." 'ERROR'
    Set-TqState @{Stage='FailedSafe';RecoveryRequired=$true;LastError='Post-boot block gate failed';TpdService=$service.Text;Event3077Found=($event.Count-gt 0)}
    Write-Utf8 $Result 'FAILED SAFE: Required Code Integrity event 3077 plus stopped/absent tpd were not both verified. No product cleanup ran. Policy, task, and State.json were preserved.'
    return $false
}
function Invoke-CiToolWithTimeout {
    param([string[]]$Arguments,[int]$TimeoutSeconds=45)
    $stdout=Join-Path $WorkRoot ('citool-'+[guid]::NewGuid().ToString('N')+'.out')
    $stderr=Join-Path $WorkRoot ('citool-'+[guid]::NewGuid().ToString('N')+'.err')
    try{
        $process=Start-Process -FilePath (Join-Path $env:windir 'System32\CiTool.exe') -ArgumentList $Arguments -PassThru -WindowStyle Hidden -RedirectStandardOutput $stdout -RedirectStandardError $stderr
        if(-not$process.WaitForExit($TimeoutSeconds*1000)){return [pscustomobject]@{Completed=$false;ExitCode=$null;Output='CiTool timed out; process was not killed.'}}
        $output=@();if(Test-Path $stdout){$output+=Get-Content $stdout};if(Test-Path $stderr){$output+=Get-Content $stderr}
        [pscustomobject]@{Completed=$true;ExitCode=$process.ExitCode;Output=($output-join [Environment]::NewLine)}
    }finally{Remove-Item $stdout,$stderr -Force -ErrorAction SilentlyContinue}
}
function Test-ExactPolicyPresence {
    param([string]$PolicyId,[int]$TimeoutSeconds=20)
    $inventory=Invoke-CiToolWithTimeout -Arguments @('-lp') -TimeoutSeconds $TimeoutSeconds
    if(-not$inventory.Completed -or $inventory.ExitCode-ne 0){return [pscustomobject]@{Known=$false;Present=$null;Output=$inventory.Output}}
    [pscustomobject]@{Known=$true;Present=($inventory.Output -match [regex]::Escape($PolicyId.Trim('{}')));Output=$inventory.Output}
}
try{
    Log "Cleanup started. Mode=$Mode."
    $state=Get-TqState
    if($Mode -eq 'ScheduledPostBoot'){
        if(-not$state){throw 'Scheduled post-boot cleanup requires State.json.'}
        $expectedCleanup=[string](Get-TqPropertyValue $state 'CleanupScriptHash')
        $expectedCommon=[string](Get-TqPropertyValue $state 'CommonScriptHash')
        if(-not$expectedCleanup -or -not$expectedCommon){throw 'Scheduled cleanup state is missing staged script hashes.'}
        $actual=(Get-FileHash -LiteralPath $PSCommandPath -Algorithm SHA256).Hash
        $actualCommon=(Get-FileHash -LiteralPath $commonPath -Algorithm SHA256).Hash
        if($actual-ne$expectedCleanup){throw "Staged cleanup hash mismatch. Expected $expectedCleanup actual $actual."}
        if($actualCommon-ne$expectedCommon){throw "Staged common module hash mismatch. Expected $expectedCommon actual $actualCommon."}
        Set-TqState @{Stage='BlockVerificationPending';RecoveryRequired=$true}
        if(-not(Test-PostBootBlockGate -State $state)){exit 20}
        Set-TqState @{Stage='BlockVerified';RecoveryRequired=$true}
    }else{
        Log 'MANUAL CLEANUP: no block-gate claim, no policy removal, and no scheduled-task removal will be performed.' 'WARN'
    }

    Log 'STAGE: stopping known Techloq services.'
    foreach($service in $script:TechloqConfig.Services){try{sc.exe stop $service 2>$null|Out-Null}catch{Log "Stop request failed for ${service}: $($_.Exception.Message)" 'WARN'}}
    Log 'STAGE COMPLETE: service stop requests.'
    Get-CimInstance Win32_Process -ErrorAction SilentlyContinue|Where-Object{$_.ExecutablePath -and $_.ExecutablePath.StartsWith($script:TechloqConfig.ProductRoot,[StringComparison]::OrdinalIgnoreCase)}|ForEach-Object{try{Stop-Process -Id $_.ProcessId -Force -ErrorAction Stop}catch{Log "Unable to stop process $($_.ProcessId): $($_.Exception.Message)" 'WARN'}}
    Log 'STAGE: deleting known Techloq service registrations.'
    foreach($service in $script:TechloqConfig.Services){try{sc.exe delete $service 2>$null|Out-Null}catch{Log "Delete request failed for ${service}: $($_.Exception.Message)" 'WARN'}}
    Log 'STAGE COMPLETE: service delete requests.'

    Log 'STAGE: removing exact known files and folders.'
    $driver=if($state-and(Get-TqPropertyValue $state 'Driver')){[string](Get-TqPropertyValue $state 'Driver')}else{$script:TechloqConfig.DriverPath}
    foreach($path in @($driver,$script:TechloqConfig.TpsPath,$script:TechloqConfig.ProductRoot,$script:TechloqConfig.LogFolder)){try{if($path-and(Test-Path -LiteralPath $path)){Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction Stop}}catch{Log "Unable to remove ${path}: $($_.Exception.Message)" 'WARN'}}
    Log 'STAGE COMPLETE: exact files and folders.'

    Log 'STAGE: removing exact known registry keys.'
    foreach($key in @('HKLM:\SOFTWARE\WFA','HKLM:\SYSTEM\CurrentControlSet\Services\tpd','HKLM:\SYSTEM\CurrentControlSet\Services\tps','HKLM:\SYSTEM\CurrentControlSet\Services\WindowsFilterService','HKLM:\SYSTEM\CurrentControlSet\Services\WindowsFilterUpdateService','HKLM:\SYSTEM\CurrentControlSet\Control\SafeBoot\Minimal\tpd.sys','HKLM:\SYSTEM\CurrentControlSet\Control\SafeBoot\Network\tpd.sys','HKLM:\SYSTEM\CurrentControlSet\Control\SafeBoot\Network\tps')){try{if(Test-Path $key){Remove-Item $key -Recurse -Force -ErrorAction Stop}}catch{Log "Unable to remove registry key ${key}: $($_.Exception.Message)" 'WARN'}}
    Log 'STAGE COMPLETE: exact registry keys.'

    Log 'STAGE: checking exact installed-app registrations.'
    foreach($entry in @(Get-TqExactUninstallKeys)){try{Log "Removing validated registration: $($entry.Path)";Remove-Item $entry.Path -Recurse -Force -ErrorAction Stop}catch{Log "Unable to remove validated registration: $($_.Exception.Message)" 'WARN'}}
    Log 'STAGE COMPLETE: exact installed-app registrations.'

    Log 'STAGE: cache, Start Menu, known firewall registry values.'
    try{if(Test-Path $script:TechloqConfig.InstallerCache){Log 'Installer cache retained because metadata revalidation is not available in this recovery mode.' 'WARN'}}catch{Log "Installer cache check failed: $($_.Exception.Message)" 'WARN'}
    try{if(Test-Path $script:TechloqConfig.StartMenuFolder){Remove-Item $script:TechloqConfig.StartMenuFolder -Recurse -Force -ErrorAction Stop}}catch{Log "Start Menu cleanup failed: $($_.Exception.Message)" 'WARN'}
    $rulePath='HKLM:\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules'
    foreach($ruleName in $script:TechloqConfig.FirewallRuleNames){try{$obj=Get-ItemProperty $rulePath -ErrorAction SilentlyContinue;$prop=if($obj){$obj.PSObject.Properties[$ruleName]}else{$null};if($prop){Remove-ItemProperty $rulePath -Name $ruleName -Force -ErrorAction Stop}else{Log "Exact firewall registry value already absent: $ruleName" 'OK'}}catch{Log "Firewall registry value ${ruleName} failed: $($_.Exception.Message)" 'WARN'}}
    Log 'Skipping transient TechloqFilterSetup firewall-rule deletion by design.' 'WARN'
    Log 'Skipping broad mia* installer-temp enumeration by design.' 'WARN'
    Log 'STAGE COMPLETE: cache, Start Menu, and firewall registry values.'

    Log 'STAGE: certificate and browser-extension cleanup.'
    foreach($store in @('Root','CA')){try{$certificatePath="Cert:\LocalMachine\${store}\$($script:TechloqConfig.CertificateThumbprint)";if(Test-Path -LiteralPath $certificatePath){Log "Removing exact Techloq certificate from ${store}.";Remove-Item -LiteralPath $certificatePath -Force -ErrorAction Stop}else{Log "Exact Techloq certificate already absent from ${store}." 'OK'}}catch{Log "Certificate cleanup failed in ${store}: $($_.Exception.Message)" 'WARN'}}
    foreach($key in @("HKLM:\SOFTWARE\Google\Chrome\Extensions\$($script:TechloqConfig.ExtensionId)","HKLM:\SOFTWARE\WOW6432Node\Google\Chrome\Extensions\$($script:TechloqConfig.ExtensionId)","HKLM:\SOFTWARE\Microsoft\Edge\Extensions\$($script:TechloqConfig.ExtensionId)","HKLM:\SOFTWARE\WOW6432Node\Microsoft\Edge\Extensions\$($script:TechloqConfig.ExtensionId)")){try{if(Test-Path $key){Remove-Item $key -Recurse -Force -ErrorAction Stop}}catch{Log "Extension cleanup failed for ${key}: $($_.Exception.Message)" 'WARN'}}
    Log 'STAGE COMPLETE: certificate and browser-extension cleanup.'

    if($Mode -eq 'ScheduledPostBoot'){
        Log 'STAGE: removing exact temporary policy.'
        $policyId=[string](Get-TqPropertyValue $state 'PolicyId')
        $before=Test-ExactPolicyPresence -PolicyId $policyId -TimeoutSeconds 20
        if($before.Known -and -not$before.Present){Set-TqState @{PolicyRemoved=$true;PolicyRemovalVerifiedByInventory=$true};Log 'Exact policy already absent from CiTool inventory.' 'OK'}else{
            $policyResult=Invoke-CiToolWithTimeout -Arguments @('-rp',$policyId) -TimeoutSeconds 45
            $after=Test-ExactPolicyPresence -PolicyId $policyId -TimeoutSeconds 20
            if($after.Known -and -not$after.Present){Set-TqState @{PolicyRemoved=$true;PolicyRemovalVerifiedByInventory=$true};Log 'Exact policy absence verified in CiTool inventory.' 'OK'}else{Set-TqState @{Stage='CleanupPartial';RecoveryRequired=$true;PolicyRemovalFailed=$true;PolicyRemovalCommandExitCode=$policyResult.ExitCode};Log "Exact policy absence not verified. InventoryKnown=$($after.Known)" 'ERROR'}
        }
    }else{Log 'MANUAL CLEANUP: exact policy and cleanup task intentionally preserved.' 'WARN'}

    Log 'STAGE: final verification.'
    if(Test-Path $Verification){Copy-Item $Verification (Join-Path $WorkRoot ('PostRemoval-Verification.previous.'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'.json')) -Force -ErrorAction SilentlyContinue}
    $items=New-Object Collections.Generic.List[object]
    foreach($service in $script:TechloqConfig.Services){[void]$items.Add((Verify 'Service' $service {$stateNow=Get-TpdServiceState;$text=if($service-eq'tpd'){$stateNow.Text}else{(sc.exe query $service 2>&1|Out-String)};return ($text -notmatch 'FAILED\s+1060' -and $text -notmatch 'does not exist')}))}
    foreach($path in @($driver,$script:TechloqConfig.TpsPath,$script:TechloqConfig.ProductRoot,$script:TechloqConfig.LogFolder)){[void]$items.Add((Verify 'FileSystem' $path {Test-Path -LiteralPath $path}))}
    [void]$items.Add((Verify 'InstalledApp' 'Exact Techloq registration' {@(Get-TqExactUninstallKeys).Count-gt 0}))
    foreach($key in @('HKLM:\SOFTWARE\WFA','HKLM:\SYSTEM\CurrentControlSet\Services\tpd','HKLM:\SYSTEM\CurrentControlSet\Services\tps','HKLM:\SYSTEM\CurrentControlSet\Services\WindowsFilterService','HKLM:\SYSTEM\CurrentControlSet\Services\WindowsFilterUpdateService','HKLM:\SYSTEM\CurrentControlSet\Control\SafeBoot\Minimal\tpd.sys','HKLM:\SYSTEM\CurrentControlSet\Control\SafeBoot\Network\tpd.sys','HKLM:\SYSTEM\CurrentControlSet\Control\SafeBoot\Network\tps')){[void]$items.Add((Verify 'Registry' $key {Test-Path $key}))}
    [void]$items.Add((Verify 'StartMenu' $script:TechloqConfig.StartMenuFolder {Test-Path -LiteralPath $script:TechloqConfig.StartMenuFolder}))
    foreach($store in @('Root','CA')){$certificatePath="Cert:\LocalMachine\${store}\$($script:TechloqConfig.CertificateThumbprint)";[void]$items.Add((Verify 'Certificate' $certificatePath {Test-Path -LiteralPath $certificatePath}))}
    foreach($key in @("HKLM:\SOFTWARE\Google\Chrome\Extensions\$($script:TechloqConfig.ExtensionId)","HKLM:\SOFTWARE\WOW6432Node\Google\Chrome\Extensions\$($script:TechloqConfig.ExtensionId)","HKLM:\SOFTWARE\Microsoft\Edge\Extensions\$($script:TechloqConfig.ExtensionId)","HKLM:\SOFTWARE\WOW6432Node\Microsoft\Edge\Extensions\$($script:TechloqConfig.ExtensionId)")){[void]$items.Add((Verify 'BrowserExtension' $key {Test-Path $key}))}
    $verifyRulePath='HKLM:\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules'
    foreach($ruleName in $script:TechloqConfig.FirewallRuleNames){[void]$items.Add((Verify 'FirewallRegistryValue' $ruleName {$obj=Get-ItemProperty $verifyRulePath -ErrorAction SilentlyContinue;return ($null-ne$obj -and $null-ne$obj.PSObject.Properties[$ruleName])}))}
    [void]$items.Add((New-TqResult 'InstallerCache' $script:TechloqConfig.InstallerCache 'Retained' 'Retained by design unless exact setup metadata is safely revalidated.'))
    [void]$items.Add((New-TqResult 'SetupFirewallRule' 'TechloqFilterSetup' 'Skipped' 'Deletion intentionally disabled.'))
    [void]$items.Add((New-TqResult 'InstallerTemp' 'mia* folders' 'Skipped' 'Broad enumeration intentionally disabled.'))
    $remaining=@($items|Where-Object Status -eq 'Remaining').Count;$unknown=@($items|Where-Object Status -eq 'Unknown').Count
    [ordered]@{CheckedAt=(Get-Date).ToString('o');Mode=$Mode;Remaining=$remaining;Unknown=$unknown;Items=$items}|ConvertTo-Json -Depth 7|Set-Content $Verification -Encoding UTF8
    if($remaining-eq 0-and$unknown-eq 0){
        if($Mode-eq'ScheduledPostBoot'){
            $latest=Get-TqState
            if([bool](Get-TqPropertyValue $latest 'PolicyRemoved' $false)){Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue;Set-TqState @{Stage='RemovalComplete';RecoveryRequired=$false};Write-Utf8 $Result 'SUCCESS: Cleanup verified and exact temporary policy removal completed.'}
            else{Set-TqState @{Stage='CleanupPartial';RecoveryRequired=$true};Write-Utf8 $Result 'PARTIAL: Product artifacts are removed, but exact temporary policy removal was not confirmed. Task and State.json were preserved.';exit 21}
        }else{Write-Utf8 $Result 'SUCCESS: Manual product cleanup verified. Policy, task, and State.json were intentionally preserved.'}
        Log (Get-Content $Result -Raw) 'OK';exit 0
    }
    Set-TqState @{Stage='CleanupPartial';RecoveryRequired=$true;Remaining=$remaining;Unknown=$unknown}
    Write-Utf8 $Result "PARTIAL: Remaining=$remaining Unknown=$unknown. Policy/task/state preserved."
    Log (Get-Content $Result -Raw) 'WARN';exit 21
}catch{
    $failure=$_;$where=if($failure.InvocationInfo){'Line '+$failure.InvocationInfo.ScriptLineNumber+': '+$failure.InvocationInfo.Line.Trim()}else{''}
    try{Set-TqState @{Stage='FailedSafe';RecoveryRequired=$true;LastError=$failure.Exception.Message;LastErrorLocation=$where}}catch{}
    Log ($failure.Exception.ToString()+' | '+$where) 'ERROR';Write-Utf8 $Result ('FAILED SAFE: '+$failure.Exception.Message+' | '+$where);exit 1
}
