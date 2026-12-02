#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param()
$commonPath=Join-Path $PSScriptRoot 'Techloq-Uninstall-Common.ps1'
if(-not(Test-Path -LiteralPath $commonPath -PathType Leaf)){throw "Shared common module missing: $commonPath"}
. $commonPath
$ErrorActionPreference='Continue'
$WorkRoot='C:\Techloq-OneReboot'
$StateFile=Join-Path $WorkRoot 'State.json'
$TaskName='Techloq-OneReboot-Cleanup'
$Log=Join-Path $WorkRoot 'Techloq-Removal.log'
$Result=Join-Path $WorkRoot 'Techloq-Removal-Result.txt'
$Verification=Join-Path $WorkRoot 'PostRemoval-Verification.json'
$Utf8NoBom=New-Object Text.UTF8Encoding($false)
New-Item -ItemType Directory -Path $WorkRoot -Force|Out-Null
function Write-Utf8([string]$Path,[string]$Text){[IO.File]::WriteAllText([IO.Path]::GetFullPath($Path),$Text,$Utf8NoBom)}
function Log([string]$Message,[string]$Level='INFO'){$line='[{0}] [{1}] {2}' -f (Get-Date -Format s),$Level,$Message;[IO.File]::AppendAllText([IO.Path]::GetFullPath($Log),$line+[Environment]::NewLine,$Utf8NoBom);Write-Output $line}
function Verify([string]$Category,[string]$Name,[scriptblock]$Test){$status='Unknown';$details='';try{$exists=&$Test;$status=if($exists){'Remaining'}else{'Removed'}}catch{$details=$_.Exception.Message};[pscustomobject]@{Category=$Category;Name=$Name;Status=$status;Details=$details}}
try{
 Log 'Manual live post-reboot cleanup recovery started. No reboot, policy deployment, or scheduled-task creation is included.' 'WARN'
 $stateBefore=Get-TqState
 if($stateBefore){
  $expectedCleanup=[string](Get-TqPropertyValue $stateBefore 'CleanupScriptHash')
  $expectedCommon=[string](Get-TqPropertyValue $stateBefore 'CommonScriptHash')
  if($expectedCleanup){$actual=(Get-FileHash -LiteralPath $PSCommandPath -Algorithm SHA256).Hash;if($actual-ne$expectedCleanup){throw "Cleanup script hash mismatch. Expected $expectedCleanup actual $actual."}}
  if($expectedCommon){$actualCommon=(Get-FileHash -LiteralPath $commonPath -Algorithm SHA256).Hash;if($actualCommon-ne$expectedCommon){throw "Common module hash mismatch. Expected $expectedCommon actual $actualCommon."}}
  Set-TqState @{Stage='BlockVerificationPending';RecoveryRequired=$true}
 }
 $state=if(Test-Path $StateFile){try{Get-Content $StateFile -Raw|ConvertFrom-Json}catch{$null}}else{$null}
 $driver=if($state -and $state.Driver){[string]$state.Driver}else{'C:\Windows\System32\drivers\tpd.sys'}
 $product='C:\Program Files (x86)\Techloq Filter'
 $UninstallGuid='{BC2750CF-FFD0-49E9-966A-AE72A58ADF1C}'
 $InstallerCache='C:\ProgramData\{BC2750CF-FFD0-49E9-966A-AE72A58ADF1C}'
 $StartMenuFolder='C:\ProgramData\Microsoft\Windows\Start Menu\Programs\Techloq Filter'
 $FirewallRuleNames=@('{ADC2A8AD-E549-421A-8AAD-5139FE8DB92A}','{FBD11B87-34D8-4762-B5BC-4DA96D610301}')
 $UninstallRoots=@('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')
 function Get-ExactTechloqUninstallKeys { @(Get-TqExactUninstallKeys) }

$script:TechloqSetupFirewallDiscoveryError=$null
$script:TechloqInstallerTempDiscoveryError=$null
 function Get-TechloqSetupFirewallRules{
  try{
   if(!(Get-Command Get-NetFirewallRule -ErrorAction SilentlyContinue)){$script:TechloqSetupFirewallDiscoveryError='NetSecurity cmdlets are unavailable';Log $script:TechloqSetupFirewallDiscoveryError 'WARN';return @()}
   $found=New-Object Collections.Generic.List[object]
   foreach($rule in @(Get-NetFirewallRule -DisplayName 'TechloqFilterSetup' -ErrorAction SilentlyContinue)){
    try{$filters=@($rule|Get-NetFirewallApplicationFilter -ErrorAction Stop);$program=($filters|Select-Object -First 1 -ExpandProperty Program -ErrorAction SilentlyContinue);$exactProgram=([string]$program -match '(?i)\\ProgramData\\mia[^\\]*\.tmp\\TechloqFilterSetup\.exe$');if($rule.Direction -eq 'Outbound' -and $exactProgram){$found.Add([pscustomobject]@{Rule=$rule;Name=[string]$rule.Name;Program=[string]$program})}}catch{$script:TechloqSetupFirewallDiscoveryError=$_.Exception.Message;Log "Unable to inspect firewall rule $($rule.Name): ${script:TechloqSetupFirewallDiscoveryError}" 'WARN'}
   }
   return @($found)
  }catch{$script:TechloqSetupFirewallDiscoveryError=$_.Exception.Message;Log "Transient firewall-rule discovery failed: ${script:TechloqSetupFirewallDiscoveryError}" 'WARN';return @()}
 }
 function Get-TechloqInstallerTempFolders{
  try{
   $roots=@('C:\ProgramData');$usersRoot='C:\Users';if(Test-Path $usersRoot){$roots+=@(Get-ChildItem $usersRoot -Directory -ErrorAction SilentlyContinue|ForEach-Object{Join-Path $_.FullName 'AppData\Local\Temp'})}
   $found=New-Object Collections.Generic.List[string]
   foreach($searchRoot in $roots){if(!(Test-Path $searchRoot)){continue};foreach($dir in @(Get-ChildItem $searchRoot -Directory -Filter 'mia*' -ErrorAction SilentlyContinue)){try{$markers=@('TechloqFilterSetup.exe','TechloqFilterSetup.msi','uninstallchallendge.dfm','uninstallchallendge.dfm.miaf')|Where-Object{Test-Path -LiteralPath (Join-Path $dir.FullName $_)};if($markers.Count -gt 0){$found.Add($dir.FullName)}}catch{$script:TechloqInstallerTempDiscoveryError=$_.Exception.Message;Log "Unable to inspect temporary installer folder $($dir.FullName): ${script:TechloqInstallerTempDiscoveryError}" 'WARN'}}}
   return @($found|Select-Object -Unique)
  }catch{$script:TechloqInstallerTempDiscoveryError=$_.Exception.Message;Log "Temporary installer folder discovery failed: ${script:TechloqInstallerTempDiscoveryError}" 'WARN';return @()}
 }
 function Test-TechloqInstallerCache{if(!(Test-Path $InstallerCache -PathType Container)){return $false};$setup=Join-Path $InstallerCache 'TechloqFilterSetup.exe';if(!(Test-Path $setup -PathType Leaf)){return $false};$v=(Get-Item $setup).VersionInfo;return ([string]::Equals(([string]$v.CompanyName).Trim(),'TechLoq',[StringComparison]::OrdinalIgnoreCase) -and [string]::Equals(([string]$v.ProductName).Trim(),'Techloq Filter',[StringComparison]::OrdinalIgnoreCase) -and [string]::Equals((Split-Path $setup -Leaf),'TechloqFilterSetup.exe',[StringComparison]::OrdinalIgnoreCase))}

 Log 'STAGE: stopping known Techloq services.'
 'tps','tpd','WindowsFilterService','WindowsFilterUpdateService'|ForEach-Object{sc.exe stop $_ 2>$null|Out-Null}
 Log 'STAGE COMPLETE: service stop requests.'
 Get-CimInstance Win32_Process -ErrorAction SilentlyContinue|Where-Object{$_.ExecutablePath -and $_.ExecutablePath.StartsWith($product,[StringComparison]::OrdinalIgnoreCase)}|ForEach-Object{Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue}
 Log 'STAGE: deleting known Techloq service registrations.'
 'tps','tpd','WindowsFilterService','WindowsFilterUpdateService'|ForEach-Object{sc.exe delete $_ 2>$null|Out-Null}
 Log 'STAGE COMPLETE: service delete requests.'
 Log 'STAGE: removing exact known files and folders.'
 foreach($path in @($driver,'C:\Windows\System32\tps.exe',$product,'C:\Windows\Logs\Techloq')){if($path -and (Test-Path -LiteralPath $path)){Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue}}
 Log 'STAGE COMPLETE: exact files and folders.'
 Log 'STAGE: removing exact known registry keys.'
 foreach($key in @('HKLM:\SOFTWARE\WFA','HKLM:\SYSTEM\CurrentControlSet\Services\tpd','HKLM:\SYSTEM\CurrentControlSet\Services\tps','HKLM:\SYSTEM\CurrentControlSet\Services\WindowsFilterService','HKLM:\SYSTEM\CurrentControlSet\Services\WindowsFilterUpdateService')){if(Test-Path $key){Remove-Item $key -Recurse -Force -ErrorAction SilentlyContinue}}

 Log 'STAGE COMPLETE: exact registry keys.'
 Log 'STAGE: checking exact installed-app registrations.'
 $exactUninstallKeys=@(Get-ExactTechloqUninstallKeys);foreach($entry in $exactUninstallKeys){Log "Removing validated installed-app registration: $($entry.Path)";Remove-Item $entry.Path -Recurse -Force -ErrorAction SilentlyContinue}
 Log 'STAGE COMPLETE: exact installed-app registrations.'
 if(Test-TechloqInstallerCache){Log "Removing validated InstallAware cache: $InstallerCache";Remove-Item $InstallerCache -Recurse -Force -ErrorAction SilentlyContinue}elseif(Test-Path $InstallerCache){Log "Retaining installer cache because metadata did not exactly identify Techloq Filter: $InstallerCache" 'WARN'}

 if(Test-Path -LiteralPath $StartMenuFolder){Log "Removing Techloq Start Menu folder: $StartMenuFolder";Remove-Item -LiteralPath $StartMenuFolder -Recurse -Force -ErrorAction SilentlyContinue}
 Log 'STAGE: checking exact known firewall registry values.'
 foreach($ruleName in $FirewallRuleNames){
  try{
   $rulePath='HKLM:\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules'
   $propertyObject=Get-ItemProperty -LiteralPath $rulePath -ErrorAction SilentlyContinue
   $valueProperty=if($null -ne $propertyObject){$propertyObject.PSObject.Properties[$ruleName]}else{$null}
   if($null -ne $valueProperty){Log "Removing exact Techloq firewall rule value: $ruleName";Remove-ItemProperty -LiteralPath $rulePath -Name $ruleName -Force -ErrorAction Stop}
   else{Log "Exact firewall registry value already absent: $ruleName" 'OK'}
  }catch{Log "Unable to process exact firewall registry value ${ruleName}: $($_.Exception.Message)" 'WARN'}
 }
 Log 'STAGE COMPLETE: exact firewall registry values.'

 Log 'Skipping transient TechloqFilterSetup firewall-rule deletion by design; continuing with remaining cleanup.' 'WARN'
 Log 'Skipping broad mia* installer-temp enumeration by design; cleanup will continue with exact artifacts.' 'WARN'
 Log 'STAGE: certificate and browser-extension cleanup.'
 $thumb='5877DC483C7F3B9699D626B941127A4662FA1EAF';Get-ChildItem Cert:\LocalMachine\Root,Cert:\LocalMachine\CA -ErrorAction SilentlyContinue|Where-Object Thumbprint -eq $thumb|Remove-Item -Force -ErrorAction SilentlyContinue
 $ext='mihddcincafndpppmnblllhmedodgicc';foreach($key in @("HKLM:\SOFTWARE\Google\Chrome\Extensions\$ext","HKLM:\SOFTWARE\WOW6432Node\Google\Chrome\Extensions\$ext","HKLM:\SOFTWARE\Microsoft\Edge\Extensions\$ext","HKLM:\SOFTWARE\WOW6432Node\Microsoft\Edge\Extensions\$ext")){if(Test-Path $key){Remove-Item $key -Recurse -Force -ErrorAction SilentlyContinue}}
 if($state -and $state.PolicyId){$output=& "$env:windir\System32\CiTool.exe" -rp ([string]$state.PolicyId) 2>&1;$exit=$LASTEXITCODE;if($exit -ne 0){$output=& "$env:windir\System32\CiTool.exe" --remove-policy ([string]$state.PolicyId) -json 2>&1;$exit=$LASTEXITCODE};if($exit -ne 0){Log "Exact policy removal failed exit=$exit. State retained. $($output|Out-String)" 'ERROR';Set-TqState @{Stage='CleanupPartial';RecoveryRequired=$true;PolicyRemovalFailed=$true}}else{Log 'Exact saved policy removed.' 'OK';Set-TqState @{PolicyRemoved=$true}}}else{Log 'No State.json/PolicyId remains; exact policy removal was skipped.' 'WARN'}
 Log 'STAGE: final verification of all checked artifacts.'
 if(Test-Path -LiteralPath $Verification){Copy-Item -LiteralPath $Verification -Destination (Join-Path $WorkRoot ('PostRemoval-Verification.previous.'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'.json')) -Force -ErrorAction SilentlyContinue}
 $items=New-Object Collections.Generic.List[object]
 foreach($service in 'tps','tpd','WindowsFilterService','WindowsFilterUpdateService'){[void]$items.Add((Verify 'Service' $service {$serviceOutput=(sc.exe query $service 2>&1|Out-String);return ($serviceOutput -notmatch 'FAILED\s+1060' -and $serviceOutput -notmatch 'does not exist')}))}
 foreach($path in @($driver,'C:\Windows\System32\tps.exe',$product,'C:\Windows\Logs\Techloq')){[void]$items.Add((Verify 'FileSystem' $path {Test-Path -LiteralPath $path}))}
 foreach($key in @('HKLM:\SOFTWARE\WFA','HKLM:\SYSTEM\CurrentControlSet\Services\tpd','HKLM:\SYSTEM\CurrentControlSet\Services\tps','HKLM:\SYSTEM\CurrentControlSet\Services\WindowsFilterService','HKLM:\SYSTEM\CurrentControlSet\Services\WindowsFilterUpdateService')){[void]$items.Add((Verify 'Registry' $key {Test-Path $key}))}
 [void]$items.Add((Verify 'Certificate' $thumb {(Get-ChildItem Cert:\LocalMachine\Root,Cert:\LocalMachine\CA -ErrorAction Stop|Where-Object Thumbprint -eq $thumb).Count -gt 0}))


 [void]$items.Add((Verify 'StartMenu' $StartMenuFolder {Test-Path -LiteralPath $StartMenuFolder}))
 foreach($ruleName in $FirewallRuleNames){[void]$items.Add((Verify 'FirewallRule' $ruleName {$rulePath='HKLM:\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules';$property=Get-ItemProperty -LiteralPath $rulePath -ErrorAction SilentlyContinue;return ($null -ne $property -and $null -ne $property.PSObject.Properties[$ruleName])}))}
 [void]$items.Add((Verify 'InstalledApp' 'Techloq Filter exact uninstall registration' {@(Get-ExactTechloqUninstallKeys).Count -gt 0}))
 [void]$items.Add((Verify 'InstallerCache' $InstallerCache {Test-Path $InstallerCache}))

 [void]$items.Add([pscustomobject]@{Category='SetupFirewallRule';Name='TechloqFilterSetup outbound temp rule';Status='Skipped';Details='Deletion intentionally disabled; does not count as Remaining or Unknown.'})
 [void]$items.Add([pscustomobject]@{Category='InstallerTemp';Name='Techloq-marked mia temporary folders';Status='Skipped';Details='Broad temp-directory enumeration intentionally disabled; does not count as Remaining or Unknown.'})
 $remaining=@($items|Where-Object Status -eq 'Remaining').Count;$unknown=@($items|Where-Object Status -eq 'Unknown').Count
 [ordered]@{CheckedAt=(Get-Date).ToString('o');Mode='ManualLiveCleanup';Remaining=$remaining;Unknown=$unknown;Items=$items}|ConvertTo-Json -Depth 7|ForEach-Object{Write-Utf8 $Verification $_}
 if($remaining -eq 0 -and $unknown -eq 0){Set-TqState @{Stage='RemovalComplete';RecoveryRequired=$false};$message='SUCCESS: Manual live cleanup completed; no checked artifacts remain.';schtasks.exe /Delete /TN $TaskName /F 2>$null|Out-Null;Remove-Item $StateFile -Force -ErrorAction SilentlyContinue}else{Set-TqState @{Stage='CleanupPartial';RecoveryRequired=$true;Remaining=$remaining;Unknown=$unknown};$message="PARTIAL: Remaining=$remaining Unknown=$unknown. Review PostRemoval-Verification.json."}
 Write-Utf8 $Result $message;Log $message $(if($message -match'^SUCCESS'){'OK'}else{'WARN'});exit $(if($remaining -eq 0 -and $unknown -eq 0){0}else{21})
}catch{$failure=$_;$where=if($failure.InvocationInfo){'Line '+$failure.InvocationInfo.ScriptLineNumber+': '+$failure.InvocationInfo.Line.Trim()}else{''};try{Set-TqState @{Stage='FailedSafe';RecoveryRequired=$true;LastError=$failure.Exception.Message;LastErrorLocation=$where}}catch{};Log ($failure.Exception.ToString()+' | '+$where) 'ERROR';Write-Utf8 $Result ('FAILED SAFE: '+$failure.Exception.Message+' | '+$where);exit 1}
