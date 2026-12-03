#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding(SupportsShouldProcess=$true,ConfirmImpact='High')]
param([switch]$RebootNow,[string]$DriverPath,[int]$PollTimeoutSeconds=90)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$Root='C:\Techloq-OneReboot';$TaskName='Techloq-OneReboot-Cleanup';$PolicyName='EndpointLabManager Techloq One-Reboot Removal'
$PolicyXml=Join-Path $Root 'TpdBlock.xml';$TempXml=Join-Path $Root 'TpdBlock-Temp.xml';$AllowCopy=Join-Path $Root 'AllowAll.xml';$Child=Join-Path $Root 'PostBootCleanup.ps1';$StateFile=Join-Path $Root 'State.json'
$Log=Join-Path $Root 'Setup.log';New-Item -ItemType Directory $Root -Force|Out-Null
$Utf8NoBom=New-Object System.Text.UTF8Encoding($false)
function Write-Utf8([string]$FilePath,[string]$Text){if([string]::IsNullOrWhiteSpace($FilePath)){throw 'Write-Utf8 received an empty path.'};$full=[IO.Path]::GetFullPath($FilePath);[IO.File]::WriteAllText($full,$Text,$Utf8NoBom)}
function L([string]$m,[string]$level='INFO'){$x='[{0}] [{1}] {2}' -f (Get-Date -Format s),$level,$m;[IO.File]::AppendAllText([IO.Path]::GetFullPath($Log),$x+[Environment]::NewLine,$Utf8NoBom);Write-Output $x}
function Find-Driver{if($DriverPath-and(Test-Path -LiteralPath $DriverPath)){return(Resolve-Path $DriverPath).Path};$q=sc.exe qc tpd 2>$null|Out-String;if($q-match'BINARY_PATH_NAME\s*:\s*(.+)'){$p=[Environment]::ExpandEnvironmentVariables($Matches[1].Trim().Trim('"'));if($p-match'^\\SystemRoot\\'){$p=Join-Path $env:SystemRoot $p.Substring(12)};if(Test-Path -LiteralPath $p){return(Resolve-Path $p).Path}};$p="$env:windir\System32\drivers\tpd.sys";if(Test-Path $p){return $p};throw 'tpd.sys was not found.'}
function PolicyId([string]$p){[xml]$x=Get-Content $p;$n=New-Object Xml.XmlNamespaceManager($x.NameTable);$n.AddNamespace('s','urn:schemas-microsoft-com:sipolicy');$v=$x.SelectSingleNode('//s:PolicyID',$n);if(!$v){throw'PolicyID missing'};$v.InnerText.Trim('{}')}
if(Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue){throw "Task '$TaskName' already exists. Inspect C:\Techloq-OneReboot before retrying."}
$driver=Find-Driver;$hash=(Get-FileHash $driver -Algorithm SHA256).Hash;L "Driver=$driver SHA256=$hash"
$allow="$env:windir\schemas\CodeIntegrity\ExamplePolicies\AllowAll.xml";if(!(Test-Path $allow)){throw "Missing $allow"};Copy-Item $allow $AllowCopy -Force
$rules=New-CIPolicyRule -Level Hash -DriverFilePath $driver -Deny;New-CIPolicy -FilePath $TempXml -Rules $rules -MultiplePolicyFormat|Out-Null;Merge-CIPolicy -PolicyPaths $AllowCopy,$TempXml -OutputFilePath $PolicyXml|Out-Null
Set-CIPolicyIdInfo -FilePath $PolicyXml -PolicyName $PolicyName -ResetPolicyID|Out-Null;Set-RuleOption $PolicyXml -Option 3 -Delete -ErrorAction SilentlyContinue|Out-Null;Set-RuleOption $PolicyXml -Option 6|Out-Null;Set-RuleOption $PolicyXml -Option 16|Out-Null;Set-RuleOption $PolicyXml -Option 17|Out-Null
$id=PolicyId $PolicyXml;$cip=Join-Path $Root ("{$id}.cip");ConvertFrom-CIPolicy $PolicyXml $cip|Out-Null
$stateJson=@{SchemaVersion=2;Stage='PolicyPrepared';PolicyId=$id;Driver=$driver;DriverHash=$hash;InstalledAt=(Get-Date).ToString('o');PollTimeoutSeconds=$PollTimeoutSeconds;RecoveryRequired=$false}|ConvertTo-Json;Write-Utf8 -FilePath (Join-Path -Path $Root -ChildPath 'State.json') -Text $stateJson
$canonicalCleanup=Join-Path $PSScriptRoot 'Techloq-PostBoot-Cleanup-Recovery.ps1'
$canonicalCommon=Join-Path $PSScriptRoot 'Techloq-Uninstall-Common.ps1'
if(-not(Test-Path -LiteralPath $canonicalCleanup -PathType Leaf)){throw "Canonical cleanup script is missing: $canonicalCleanup"}
if(-not(Test-Path -LiteralPath $canonicalCommon -PathType Leaf)){throw "Shared common module is missing: $canonicalCommon"}
$cleanupScriptFile=Join-Path $Root 'PostBootCleanup.ps1'
$commonScriptFile=Join-Path $Root 'Techloq-Uninstall-Common.ps1'
Copy-Item -LiteralPath $canonicalCleanup -Destination $cleanupScriptFile -Force
Copy-Item -LiteralPath $canonicalCommon -Destination $commonScriptFile -Force
$cleanupHash=(Get-FileHash -LiteralPath $cleanupScriptFile -Algorithm SHA256).Hash
$commonHash=(Get-FileHash -LiteralPath $commonScriptFile -Algorithm SHA256).Hash
$t=$null;$e=$null;[void][Management.Automation.Language.Parser]::ParseFile($cleanupScriptFile,[ref]$t,[ref]$e);if($e.Count){throw "Canonical staged cleanup parse error: $($e.Message-join'; ')"}
L "Staged canonical cleanup script. SHA256=$cleanupHash" 'OK'
L "Staged shared common module. SHA256=$commonHash" 'OK'
$state=Get-Content $StateFile -Raw|ConvertFrom-Json;$state.Stage='CleanupStaged';$state|Add-Member -NotePropertyName CleanupScriptHash -NotePropertyValue $cleanupHash -Force;$state|Add-Member -NotePropertyName CommonScriptHash -NotePropertyValue $commonHash -Force;$state|ConvertTo-Json -Depth 6|Set-Content $StateFile -Encoding UTF8
$deployStarted=Get-Date
$deployProcess=Start-Process -FilePath "$env:windir\System32\CiTool.exe" -ArgumentList @('-up',$cip) -PassThru -WindowStyle Hidden
$deployConfirmed=$false;$deployDeadline=(Get-Date).AddSeconds(60)
do{
 Start-Sleep -Seconds 1
 $event=@(Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-CodeIntegrity/Operational';Id=3099;StartTime=$deployStarted.AddSeconds(-2)} -ErrorAction SilentlyContinue|Where-Object{$_.Message -match [regex]::Escape($id) -and $_.Message -match 'Status\s+0x0\b'}|Select-Object -First 1)
 if($event.Count -gt 0){$deployConfirmed=$true;break}
 $deployProcess.Refresh()
 if($deployProcess.HasExited -and $deployProcess.ExitCode-ne 0){throw "CiTool deployment process failed with exit code $($deployProcess.ExitCode)."}
}while((Get-Date)-lt$deployDeadline)
if(-not$deployConfirmed){$state=Get-Content $StateFile -Raw|ConvertFrom-Json;$state.Stage='DeploymentUnconfirmedRecoveryRequired';$state|Add-Member -NotePropertyName RecoveryRequired -NotePropertyValue $true -Force;$state|ConvertTo-Json -Depth 6|Set-Content $StateFile -Encoding UTF8;throw 'Exact policy activation was not confirmed by Code Integrity event 3099 / Status 0x0 within 60 seconds. Task was not registered and reboot was not requested.'}
L "Windows confirmed exact policy {$id}: event 3099 / Status 0x0." 'OK'
$a=New-ScheduledTaskAction -Execute 'PowerShell.exe' -Argument "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$cleanupScriptFile`" -Mode ScheduledPostBoot";$tr=New-ScheduledTaskTrigger -AtStartup;$pr=New-ScheduledTaskPrincipal -UserId SYSTEM -LogonType ServiceAccount -RunLevel Highest;$taskTimeout=New-TimeSpan -Minutes 20;$se=New-ScheduledTaskSettingsSet -ExecutionTimeLimit $taskTimeout -StartWhenAvailable
try{
 Register-ScheduledTask -TaskName $TaskName -Action $a -Trigger $tr -Principal $pr -Settings $se -Force|Out-Null
 $registered=Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop
 if(!$registered-or$registered.Principal.UserId-ne'SYSTEM'){throw "Scheduled task verification failed for '$TaskName'."}
}
catch{
 L ('Scheduled-task registration/verification failed after policy deployment: '+$_.Exception.Message) 'ERROR'
 Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
 $rb=& "$env:windir\System32\CiTool.exe" -rp $id 2>&1;$rbExit=$LASTEXITCODE;$rb|ForEach-Object{L ('Rollback: '+[string]$_)}
 if($rbExit -ne 0){L "ROLLBACK FAILED for policy {$id}. State and working files were preserved. Run exact-policy recovery before rebooting." 'ERROR';throw}
 $rollbackState=Get-Content $StateFile -Raw|ConvertFrom-Json;$rollbackState.Stage='RecoveryRequired';$rollbackState|Add-Member -NotePropertyName RecoveryRequired -NotePropertyValue $true -Force;$rollbackState|Add-Member -NotePropertyName RollbackCommandExitCode -NotePropertyValue $rbExit -Force;$rollbackState|ConvertTo-Json -Depth 6|Set-Content $StateFile -Encoding UTF8;L "Policy rollback command returned exit $rbExit after task setup failure. State was preserved for inventory verification." 'WARN';throw
}
$state=Get-Content $StateFile -Raw|ConvertFrom-Json;$state.Stage='RebootRequired';$state|ConvertTo-Json -Depth 6|Set-Content $StateFile -Encoding UTF8
L "Policy {$id} and verified SYSTEM cleanup task installed." 'OK'
if($RebootNow){Restart-Computer -Force}else{Write-Host 'Reboot once when ready.' -ForegroundColor Yellow}
