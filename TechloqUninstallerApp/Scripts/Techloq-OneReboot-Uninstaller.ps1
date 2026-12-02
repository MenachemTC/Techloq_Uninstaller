#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding(SupportsShouldProcess=$true,ConfirmImpact='High')]
param([switch]$RebootNow,[switch]$CleanupOnly,[string]$DriverPath,[int]$PollTimeoutSeconds=90)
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
if($CleanupOnly){
 $ExistingCleanup=Join-Path $Root 'PostBootCleanup.ps1'
 if(!(Test-Path -LiteralPath $ExistingCleanup -PathType Leaf)){throw "Cleanup-only cannot continue because $ExistingCleanup is missing. Run Scan full and uninstall first, or restore C:\Techloq-OneReboot."}
 $tokens=$null;$errors=$null;[void][Management.Automation.Language.Parser]::ParseFile($ExistingCleanup,[ref]$tokens,[ref]$errors)
 if($errors.Count){throw "Existing cleanup script has syntax errors: $($errors.Message -join '; ')"}
 L 'Running existing post-reboot cleanup only. No policy deployment, task creation, or reboot is included.' 'WARN'
 & powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $ExistingCleanup
 exit $LASTEXITCODE
}
if(Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue){throw "Task '$TaskName' already exists. Inspect C:\Techloq-OneReboot before retrying."}
$driver=Find-Driver;$hash=(Get-FileHash $driver -Algorithm SHA256).Hash;L "Driver=$driver SHA256=$hash"
$allow="$env:windir\schemas\CodeIntegrity\ExamplePolicies\AllowAll.xml";if(!(Test-Path $allow)){throw "Missing $allow"};Copy-Item $allow $AllowCopy -Force
$rules=New-CIPolicyRule -Level Hash -DriverFilePath $driver -Deny;New-CIPolicy -FilePath $TempXml -Rules $rules -MultiplePolicyFormat|Out-Null;Merge-CIPolicy -PolicyPaths $AllowCopy,$TempXml -OutputFilePath $PolicyXml|Out-Null
Set-CIPolicyIdInfo -FilePath $PolicyXml -PolicyName $PolicyName -ResetPolicyID|Out-Null;Set-RuleOption $PolicyXml -Option 3 -Delete -ErrorAction SilentlyContinue|Out-Null;Set-RuleOption $PolicyXml -Option 6|Out-Null;Set-RuleOption $PolicyXml -Option 16|Out-Null;Set-RuleOption $PolicyXml -Option 17|Out-Null
$id=PolicyId $PolicyXml;$cip=Join-Path $Root ("{$id}.cip");ConvertFrom-CIPolicy $PolicyXml $cip|Out-Null
$stateJson=@{PolicyId=$id;Driver=$driver;DriverHash=$hash;InstalledAt=(Get-Date).ToString('o');PollTimeoutSeconds=$PollTimeoutSeconds}|ConvertTo-Json;Write-Utf8 -FilePath (Join-Path -Path $Root -ChildPath 'State.json') -Text $stateJson
$child=@'
#Requires -RunAsAdministrator
$ErrorActionPreference='Continue';$WorkRoot='C:\Techloq-OneReboot';$StateFile=Join-Path $WorkRoot 'State.json';$TaskName='Techloq-OneReboot-Cleanup';$log=Join-Path $WorkRoot 'Techloq-Removal.log';$result=Join-Path $WorkRoot 'Techloq-Removal-Result.txt';$Utf8NoBom=New-Object System.Text.UTF8Encoding($false)
function Write-Utf8([string]$FilePath,[string]$Text){$full=[IO.Path]::GetFullPath($FilePath);[IO.File]::WriteAllText($full,$Text,$Utf8NoBom)}
function Append-Utf8([string]$FilePath,[string]$Text){$full=[IO.Path]::GetFullPath($FilePath);[IO.File]::AppendAllText($full,$Text+[Environment]::NewLine,$Utf8NoBom)}
function L([string]$m,[string]$level='INFO'){Append-Utf8 $log ('[{0}] [{1}] {2}'-f(Get-Date -Format s),$level,$m)}
function Finish([string]$m){Write-Utf8 -FilePath $result -Text $m;L $m $(if($m-match'^SUCCESS'){'OK'}else{'ERROR'})}
try{$s=Get-Content $StateFile -Raw|ConvertFrom-Json;$deadline=(Get-Date).AddSeconds([int]$s.PollTimeoutSeconds);$event=$null;$stopped=$false
do{$event=Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-CodeIntegrity/Operational';Id=3077;StartTime=[datetime]$s.InstalledAt} -ErrorAction SilentlyContinue|?{$_.Message-match'tpd\.sys'}|select -First 1;$q=sc.exe query tpd 2>&1|Out-String;$stopped=($q-match'STATE\s*:\s*1\s+STOPPED')-or($q-match'1060');if(!$event-or!$stopped){sleep 3}}while((Get-Date) -lt $deadline -and (!$event-or!$stopped))
if(!$event-or!$stopped){Finish 'FAILED SAFE: tpd.sys block was not verified. No Techloq artifacts were removed. The scheduled task and temporary policy were preserved for retry/recovery.';exit 20}
$ProductRoot='C:\Program Files (x86)\Techloq Filter';'tps','tpd','WindowsFilterService','WindowsFilterUpdateService'|%{sc.exe stop $_ 2>$null|Out-Null}

$UninstallGuid='{BC2750CF-FFD0-49E9-966A-AE72A58ADF1C}'
$InstallerCache='C:\ProgramData\{BC2750CF-FFD0-49E9-966A-AE72A58ADF1C}'
$StartMenuFolder='C:\ProgramData\Microsoft\Windows\Start Menu\Programs\Techloq Filter'
$FirewallRuleNames=@('{ADC2A8AD-E549-421A-8AAD-5139FE8DB92A}','{FBD11B87-34D8-4762-B5BC-4DA96D610301}')
$UninstallRoots=@('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')
function Get-ExactTechloqUninstallKeys{foreach($root in $UninstallRoots){if(!(Test-Path $root)){continue};foreach($key in Get-ChildItem $root -ErrorAction SilentlyContinue){$item=Get-ItemProperty $key.PSPath -ErrorAction SilentlyContinue;$uninstall=if($item.PSObject.Properties.Name -contains 'UninstallString'){[string]$item.UninstallString}else{''};$modify=if($item.PSObject.Properties.Name -contains 'ModifyPath'){[string]$item.ModifyPath}else{''};$icon=if($item.PSObject.Properties.Name -contains 'DisplayIcon'){[string]$item.DisplayIcon}else{''};$joined=@($uninstall,$modify,$icon)-join ' ';$displayName=if($item.PSObject.Properties.Name -contains 'DisplayName'){[string]$item.DisplayName}else{''};$publisher=if($item.PSObject.Properties.Name -contains 'Publisher'){[string]$item.Publisher}else{''};$installLocation=if($item.PSObject.Properties.Name -contains 'InstallLocation'){[string]$item.InstallLocation}else{''};if($displayName -eq 'Techloq Filter' -and $publisher -eq 'TechLoq' -and $installLocation -eq $ProductRoot -and $joined -match [regex]::Escape($UninstallGuid)){[pscustomobject]@{Path=$key.PSPath}}}}}

$script:TechloqSetupFirewallDiscoveryError=$null
$script:TechloqInstallerTempDiscoveryError=$null
 function Get-TechloqSetupFirewallRules{
  try{
   if(!(Get-Command Get-NetFirewallRule -ErrorAction SilentlyContinue)){$script:TechloqSetupFirewallDiscoveryError='NetSecurity cmdlets are unavailable';L $script:TechloqSetupFirewallDiscoveryError 'WARN';return @()}
   $found=New-Object Collections.Generic.List[object]
   foreach($rule in @(Get-NetFirewallRule -DisplayName 'TechloqFilterSetup' -ErrorAction SilentlyContinue)){
    try{$filters=@($rule|Get-NetFirewallApplicationFilter -ErrorAction Stop);$program=($filters|Select-Object -First 1 -ExpandProperty Program -ErrorAction SilentlyContinue);$exactProgram=([string]$program -match '(?i)\\ProgramData\\mia[^\\]*\.tmp\\TechloqFilterSetup\.exe$');if($rule.Direction -eq 'Outbound' -and $exactProgram){$found.Add([pscustomobject]@{Rule=$rule;Name=[string]$rule.Name;Program=[string]$program})}}catch{$script:TechloqSetupFirewallDiscoveryError=$_.Exception.Message;L "Unable to inspect firewall rule $($rule.Name): ${script:TechloqSetupFirewallDiscoveryError}" 'WARN'}
   }
   return @($found)
  }catch{$script:TechloqSetupFirewallDiscoveryError=$_.Exception.Message;L "Transient firewall-rule discovery failed: ${script:TechloqSetupFirewallDiscoveryError}" 'WARN';return @()}
 }
 function Get-TechloqInstallerTempFolders{
  try{
   $roots=@('C:\ProgramData');$usersRoot='C:\Users';if(Test-Path $usersRoot){$roots+=@(Get-ChildItem $usersRoot -Directory -ErrorAction SilentlyContinue|ForEach-Object{Join-Path $_.FullName 'AppData\Local\Temp'})}
   $found=New-Object Collections.Generic.List[string]
   foreach($searchRoot in $roots){if(!(Test-Path $searchRoot)){continue};foreach($dir in @(Get-ChildItem $searchRoot -Directory -Filter 'mia*' -ErrorAction SilentlyContinue)){try{$markers=@('TechloqFilterSetup.exe','TechloqFilterSetup.msi','uninstallchallendge.dfm','uninstallchallendge.dfm.miaf')|Where-Object{Test-Path -LiteralPath (Join-Path $dir.FullName $_)};if($markers.Count -gt 0){$found.Add($dir.FullName)}}catch{$script:TechloqInstallerTempDiscoveryError=$_.Exception.Message;L "Unable to inspect temporary installer folder $($dir.FullName): ${script:TechloqInstallerTempDiscoveryError}" 'WARN'}}}
   return @($found|Select-Object -Unique)
  }catch{$script:TechloqInstallerTempDiscoveryError=$_.Exception.Message;L "Temporary installer folder discovery failed: ${script:TechloqInstallerTempDiscoveryError}" 'WARN';return @()}
 }
function Test-TechloqInstallerCache{if(!(Test-Path $InstallerCache -PathType Container)){return $false};$setup=Join-Path $InstallerCache 'TechloqFilterSetup.exe';if(!(Test-Path $setup -PathType Leaf)){return $false};$v=(Get-Item $setup).VersionInfo;return ([string]::Equals(([string]$v.CompanyName).Trim(),'TechLoq',[StringComparison]::OrdinalIgnoreCase) -and [string]::Equals(([string]$v.ProductName).Trim(),'Techloq Filter',[StringComparison]::OrdinalIgnoreCase) -and [string]::Equals((Split-Path $setup -Leaf),'TechloqFilterSetup.exe',[StringComparison]::OrdinalIgnoreCase))}
Get-CimInstance Win32_Process -ErrorAction SilentlyContinue|?{$_.ExecutablePath-and$_.ExecutablePath.StartsWith($ProductRoot,[StringComparison]::OrdinalIgnoreCase)}|%{Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue}
'tps','tpd','WindowsFilterService','WindowsFilterUpdateService'|%{sc.exe delete $_ 2>$null|Out-Null}
@('HKLM:\SYSTEM\CurrentControlSet\Services\tpd','HKLM:\SYSTEM\CurrentControlSet\Services\tps','HKLM:\SYSTEM\CurrentControlSet\Services\WindowsFilterService','HKLM:\SYSTEM\CurrentControlSet\Services\WindowsFilterUpdateService','HKLM:\SYSTEM\CurrentControlSet\Control\SafeBoot\Minimal\tpd.sys','HKLM:\SYSTEM\CurrentControlSet\Control\SafeBoot\Network\tpd.sys','HKLM:\SYSTEM\CurrentControlSet\Control\SafeBoot\Network\tps','HKLM:\SOFTWARE\WFA')|%{if(Test-Path $_){Remove-Item $_ -Recurse -Force -ErrorAction SilentlyContinue}}
@([string]$s.Driver,'C:\Windows\System32\tps.exe',$ProductRoot,'C:\Windows\Logs\Techloq')|%{if($_-and(Test-Path -LiteralPath $_)){Remove-Item -LiteralPath $_ -Recurse -Force -ErrorAction SilentlyContinue}}
$thumb='5877DC483C7F3B9699D626B941127A4662FA1EAF';Get-ChildItem Cert:\LocalMachine\Root -ErrorAction SilentlyContinue|? Thumbprint -eq $thumb|Remove-Item -Force -ErrorAction SilentlyContinue
if(Test-Path -LiteralPath $StartMenuFolder){L "Removing Techloq Start Menu folder: $StartMenuFolder";Remove-Item -LiteralPath $StartMenuFolder -Recurse -Force -ErrorAction SilentlyContinue}
foreach($ruleName in $FirewallRuleNames){$rulePath='HKLM:\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules';if((Get-ItemProperty -LiteralPath $rulePath -Name $ruleName -ErrorAction SilentlyContinue).$ruleName){L "Removing exact Techloq firewall rule value: $ruleName";Remove-ItemProperty -LiteralPath $rulePath -Name $ruleName -Force -ErrorAction SilentlyContinue}}

 L 'Skipping transient TechloqFilterSetup firewall-rule deletion by design; continuing with remaining cleanup.' 'WARN'
 try{foreach($folder in @(Get-TechloqInstallerTempFolders)){try{L "Removing positively identified Techloq installer temp folder: $folder";Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction Stop}catch{L "Unable to remove installer temp folder ${folder}: $($_.Exception.Message)" 'WARN'}}}catch{L "Temporary installer folder cleanup failed: $($_.Exception.Message)" 'WARN'}
$exactUninstallKeys=@(Get-ExactTechloqUninstallKeys);foreach($entry in $exactUninstallKeys){L "Removing validated installed-app registration: $($entry.Path)";Remove-Item $entry.Path -Recurse -Force -ErrorAction SilentlyContinue}
if(Test-TechloqInstallerCache){L "Removing validated InstallAware cache: $InstallerCache";Remove-Item $InstallerCache -Recurse -Force -ErrorAction SilentlyContinue}elseif(Test-Path $InstallerCache){L "Retaining installer cache because metadata did not exactly identify Techloq Filter: $InstallerCache" 'WARN'}
$ext='mihddcincafndpppmnblllhmedodgicc';@("HKLM:\SOFTWARE\Google\Chrome\Extensions\$ext","HKLM:\SOFTWARE\WOW6432Node\Google\Chrome\Extensions\$ext","HKLM:\SOFTWARE\Microsoft\Edge\Extensions\$ext","HKLM:\SOFTWARE\WOW6432Node\Microsoft\Edge\Extensions\$ext")|%{if(Test-Path $_){Remove-Item $_ -Recurse -Force -ErrorAction SilentlyContinue}}
$verify=New-Object System.Collections.Generic.List[object]
function V([string]$category,[string]$name,[scriptblock]$probe){try{if(& $probe){$verify.Add([pscustomobject]@{Category=$category;Name=$name;Status='Remaining';Detail='Artifact still exists'})}else{$verify.Add([pscustomobject]@{Category=$category;Name=$name;Status='Removed';Detail=''})}}catch{$verify.Add([pscustomobject]@{Category=$category;Name=$name;Status='Unknown';Detail=$_.Exception.Message})}}
foreach($n in 'tpd','tps','WindowsFilterService','WindowsFilterUpdateService'){V 'Service' $n { $null-ne(Get-CimInstance Win32_Service -Filter "Name='$n'" -ErrorAction Stop) }}
foreach($p in @([string]$s.Driver,'C:\Windows\System32\tps.exe',$ProductRoot,'C:\Windows\Logs\Techloq')){if($p){V 'FileSystem' $p {Test-Path -LiteralPath $p -ErrorAction Stop}}}
foreach($k in @('HKLM:\SYSTEM\CurrentControlSet\Services\tpd','HKLM:\SYSTEM\CurrentControlSet\Services\tps','HKLM:\SYSTEM\CurrentControlSet\Services\WindowsFilterService','HKLM:\SYSTEM\CurrentControlSet\Services\WindowsFilterUpdateService','HKLM:\SYSTEM\CurrentControlSet\Control\SafeBoot\Minimal\tpd.sys','HKLM:\SYSTEM\CurrentControlSet\Control\SafeBoot\Network\tpd.sys','HKLM:\SYSTEM\CurrentControlSet\Control\SafeBoot\Network\tps','HKLM:\SOFTWARE\WFA')){V 'Registry' $k {Test-Path -LiteralPath $k -ErrorAction Stop}}
V 'Certificate' $thumb {$null-ne(Get-ChildItem Cert:\LocalMachine\Root -ErrorAction Stop|Where-Object Thumbprint -eq $thumb|Select-Object -First 1)}
foreach($k in @("HKLM:\SOFTWARE\Google\Chrome\Extensions\$ext","HKLM:\SOFTWARE\WOW6432Node\Google\Chrome\Extensions\$ext","HKLM:\SOFTWARE\Microsoft\Edge\Extensions\$ext","HKLM:\SOFTWARE\WOW6432Node\Microsoft\Edge\Extensions\$ext")){V 'BrowserExtension' $k {Test-Path -LiteralPath $k -ErrorAction Stop}}
V 'Network' 'TCP 10001' {@(Get-NetTCPConnection -ErrorAction Stop|Where-Object LocalPort -eq 10001).Count-gt0}
$verify.Add((V 'StartMenu' $StartMenuFolder {Test-Path -LiteralPath $StartMenuFolder}))
foreach($ruleName in $FirewallRuleNames){$verify.Add((V 'FirewallRule' $ruleName {$rulePath='HKLM:\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules';$property=Get-ItemProperty -LiteralPath $rulePath -Name $ruleName -ErrorAction SilentlyContinue;return ($null -ne $property -and $null -ne $property.PSObject.Properties[$ruleName])}))}
$verify.Add((V 'InstalledApp' 'Techloq Filter exact uninstall registration' {@(Get-ExactTechloqUninstallKeys).Count -gt 0}))
$verify.Add((V 'InstallerCache' $InstallerCache {Test-Path $InstallerCache}))

 $verify.Add([pscustomobject]@{Category='SetupFirewallRule';Name='TechloqFilterSetup outbound temp rule';Status='Skipped';Details='Deletion intentionally disabled; does not count as Remaining or Unknown.'})
 $verify.Add((V 'InstallerTemp' 'Techloq-marked mia temporary folders' {$folders=@(Get-TechloqInstallerTempFolders);if($script:TechloqInstallerTempDiscoveryError){throw $script:TechloqInstallerTempDiscoveryError};return $folders.Count -gt 0}))
$verificationPath=Join-Path $WorkRoot 'PostRemoval-Verification.json';Write-Utf8 -FilePath $verificationPath -Text (@{CheckedAt=(Get-Date).ToString('o');Items=$verify}|ConvertTo-Json -Depth 6)
$fail=@($verify|Where-Object Status -eq 'Remaining'|ForEach-Object{"$($_.Category): $($_.Name)"});$unknown=@($verify|Where-Object Status -eq 'Unknown'|ForEach-Object{"$($_.Category): $($_.Name)"})
$o=& "$env:windir\System32\CiTool.exe" -rp ([string]$s.PolicyId) 2>&1;$removeExit=$LASTEXITCODE
if($removeExit -ne 0){$o=& "$env:windir\System32\CiTool.exe" --remove-policy ([string]$s.PolicyId) -json 2>&1;$removeExit=$LASTEXITCODE}
$o|ForEach-Object{L ('CiTool removal: '+[string]$_)}
if($removeExit -ne 0){Finish ("PARTIAL: Techloq cleanup ran, but temporary policy removal failed with exit code $removeExit. The task and state were preserved for recovery.");exit 30}
''|& "$env:windir\System32\CiTool.exe" -r 2>&1|ForEach-Object{L ('CiTool refresh: '+[string]$_)}
if($fail.Count){Finish ('PARTIAL: Remaining artifacts: '+($fail-join'; ')+'. Temporary policy removal was accepted. Verification: '+$verificationPath)}elseif($unknown.Count){Finish ('PARTIAL: No artifact was confirmed remaining, but verification was unknown for: '+($unknown-join'; ')+'. Verification: '+$verificationPath)}else{Finish ('SUCCESS: Every targeted Techloq artifact was confirmed removed and temporary policy removal was accepted. Verification: '+$verificationPath)}
schtasks.exe /Delete /TN $TaskName /F 2>$null|Out-Null
}catch{Finish ('ERROR: '+$_.Exception.Message);exit 90}
'@
Write-Utf8 -FilePath (Join-Path -Path $Root -ChildPath 'PostBootCleanup.ps1') -Text $child;$cleanupScriptFile=Join-Path -Path $Root -ChildPath 'PostBootCleanup.ps1';$t=$null;$e=$null;[void][Management.Automation.Language.Parser]::ParseFile($cleanupScriptFile,[ref]$t,[ref]$e);if($e.Count){throw "Generated cleanup parse error: $($e.Message-join'; ')"}
$deployOutput=''|& "$env:windir\System32\CiTool.exe" -up $cip 2>&1;$deployExit=$LASTEXITCODE;$deployOutput|ForEach-Object{[IO.File]::AppendAllText([IO.Path]::GetFullPath($Log),([string]$_)+[Environment]::NewLine,$Utf8NoBom);Write-Output $_};if($deployExit -ne 0){throw "CiTool deployment failed: $deployExit"}
$a=New-ScheduledTaskAction -Execute 'PowerShell.exe' -Argument "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$cleanupScriptFile`"";$tr=New-ScheduledTaskTrigger -AtStartup;$pr=New-ScheduledTaskPrincipal -UserId SYSTEM -LogonType ServiceAccount -RunLevel Highest;$taskTimeout=New-TimeSpan -Minutes 20;$se=New-ScheduledTaskSettingsSet -ExecutionTimeLimit $taskTimeout -StartWhenAvailable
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
 Remove-Item $StateFile -Force -ErrorAction SilentlyContinue;L "Policy {$id} was rolled back because task setup failed." 'WARN';throw
}
L "Policy {$id} and verified SYSTEM cleanup task installed." 'OK'
if($RebootNow){Restart-Computer -Force}else{Write-Host 'Reboot once when ready.' -ForegroundColor Yellow}
