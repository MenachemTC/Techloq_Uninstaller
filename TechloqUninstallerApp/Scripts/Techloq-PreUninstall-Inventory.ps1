#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param([string]$OutputPath = 'C:\ProgramData\EndpointLabManager\Techloq-PreUninstall-Inventory.json')
Set-StrictMode -Version Latest
$commonPath=Join-Path $PSScriptRoot 'Techloq-Uninstall-Common.ps1'
if(-not(Test-Path -LiteralPath $commonPath -PathType Leaf)){throw "Shared common module missing: $commonPath"}
. $commonPath
$ErrorActionPreference='Continue'
$items=New-Object System.Collections.Generic.List[object]
function Add-Result([string]$Category,[string]$Name,[string]$Status,[string]$Details,[string]$ErrorType=''){
 $items.Add([pscustomobject]@{Category=$Category;Name=$Name;Status=$Status;Details=$Details;ErrorType=$ErrorType})
 Write-Output ("[INVENTORY] {0}|{1}|{2}|{3}" -f $Category,$Name,$Status,($Details-replace'[\r\n|]',' '))
}
function Probe([string]$Category,[string]$Name,[scriptblock]$Action){
 try{&$Action}catch{
  $kind=if($_.Exception -is [UnauthorizedAccessException]-or$_.FullyQualifiedErrorId-match'Unauthorized|Security|AccessDenied'){'AccessDenied'}else{'ProbeError'}
  # Screening is best-effort. Inaccessible is UNKNOWN, never ABSENT, and never blocks the post-reboot SYSTEM workflow.
  Add-Result $Category $Name 'Unknown' $_.Exception.Message $kind
 }
}
$services='tpd','tps','WindowsFilterService','WindowsFilterUpdateService'
foreach($n in $services){Probe 'Service' $n { $s=Get-CimInstance Win32_Service -Filter "Name='$n'" -ErrorAction Stop;if($s){Add-Result 'Service' $n 'Found' ("State={0}; StartMode={1}; Path={2}"-f$s.State,$s.StartMode,$s.PathName)}else{Add-Result 'Service' $n 'NotFound' ''} }}
Probe 'Driver' 'tpd.sys' {
 $paths=New-Object System.Collections.Generic.List[string];$q=sc.exe qc tpd 2>&1|Out-String;if($q-match'BINARY_PATH_NAME\s*:\s*(.+)'){$p=[Environment]::ExpandEnvironmentVariables($Matches[1].Trim().Trim('"'));if($p-match'^\\SystemRoot\\'){$p=Join-Path $env:SystemRoot $p.Substring(12)};$paths.Add($p)};$paths.Add("$env:windir\System32\drivers\tpd.sys")
 $p=$paths|Select-Object -Unique|Where-Object{Test-Path -LiteralPath $_ -PathType Leaf -ErrorAction Stop}|Select-Object -First 1
 if($p){$h=Get-FileHash -LiteralPath $p -Algorithm SHA256 -ErrorAction Stop;Add-Result 'Driver' 'tpd.sys' 'Found' ("Path={0}; SHA256={1}"-f$p,$h.Hash)}else{Add-Result 'Driver' 'tpd.sys' 'NotFound' ''}
}
foreach($p in @('C:\Program Files (x86)\Techloq Filter','C:\Windows\System32\tps.exe','C:\Windows\Logs\Techloq')){Probe 'FileSystem' $p {if(Test-Path -LiteralPath $p -ErrorAction Stop){Add-Result 'FileSystem' $p 'Found' 'Path exists'}else{Add-Result 'FileSystem' $p 'NotFound' ''}}}
$keys=@('HKLM:\SOFTWARE\WFA','HKLM:\SYSTEM\CurrentControlSet\Services\tpd','HKLM:\SYSTEM\CurrentControlSet\Services\tps','HKLM:\SYSTEM\CurrentControlSet\Services\WindowsFilterService','HKLM:\SYSTEM\CurrentControlSet\Services\WindowsFilterUpdateService')
foreach($k in $keys){Probe 'Registry' $k {if(Test-Path -LiteralPath $k -ErrorAction Stop){Add-Result 'Registry' $k 'Found' 'Key exists'}else{Add-Result 'Registry' $k 'NotFound' ''}}}
Probe 'Certificate' 'Techloq certificate exact thumbprint' {$found=@();foreach($store in @('Root','CA')){$certificatePath="Cert:\LocalMachine\${store}\$thumb";if(Test-Path -LiteralPath $certificatePath){$found+=$certificatePath}};if($found.Count){Add-Result 'Certificate' 'Techloq certificate exact thumbprint' 'Found' ($found-join '; ')}else{Add-Result 'Certificate' 'Techloq certificate exact thumbprint' 'NotFound' ''}}
$ext='mihddcincafndpppmnblllhmedodgicc';foreach($k in @("HKLM:\SOFTWARE\Google\Chrome\Extensions\$ext","HKLM:\SOFTWARE\WOW6432Node\Google\Chrome\Extensions\$ext","HKLM:\SOFTWARE\Microsoft\Edge\Extensions\$ext","HKLM:\SOFTWARE\WOW6432Node\Microsoft\Edge\Extensions\$ext")){Probe 'BrowserExtension' $k {if(Test-Path -LiteralPath $k -ErrorAction Stop){Add-Result 'BrowserExtension' $k 'Found' 'Registration exists'}else{Add-Result 'BrowserExtension' $k 'NotFound' ''}}}
$startMenuFolder='C:\ProgramData\Microsoft\Windows\Start Menu\Programs\Techloq Filter';Probe 'StartMenu' $startMenuFolder {if(Test-Path -LiteralPath $startMenuFolder){Add-Result 'StartMenu' $startMenuFolder 'Found' 'Techloq Filter shortcut folder'}else{Add-Result 'StartMenu' $startMenuFolder 'NotFound' ''}}
$firewallRulePath='HKLM:\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules';foreach($ruleName in @('{ADC2A8AD-E549-421A-8AAD-5139FE8DB92A}','{FBD11B87-34D8-4762-B5BC-4DA96D610301}')){Probe 'FirewallRule' $ruleName {$property=Get-ItemProperty -LiteralPath $firewallRulePath -ErrorAction SilentlyContinue;$valueProperty=if($null-ne$property){$property.PSObject.Properties[$ruleName]}else{$null};if($null-ne$valueProperty){Add-Result 'FirewallRule' $ruleName 'Found' ([string]$valueProperty.Value)}else{Add-Result 'FirewallRule' $ruleName 'NotFound' ''}}}
Add-Result 'SetupFirewallRule' 'TechloqFilterSetup' 'Skipped' 'Transient setup firewall-rule cleanup is intentionally disabled; the rule may be installer-owned or stale.'
Probe 'InstallerTemp' 'Techloq-marked mia temporary folders' {try{$hits=@();$roots=@('C:\ProgramData');if(Test-Path 'C:\Users'){$roots+=@(Get-ChildItem 'C:\Users' -Directory -ErrorAction SilentlyContinue|ForEach-Object{Join-Path $_.FullName 'AppData\Local\Temp'})};foreach($searchRoot in $roots){if(!(Test-Path $searchRoot)){continue};foreach($dir in @(Get-ChildItem $searchRoot -Directory -Filter 'mia*' -ErrorAction SilentlyContinue)){if(@('TechloqFilterSetup.exe','TechloqFilterSetup.msi','uninstallchallendge.dfm','uninstallchallendge.dfm.miaf')|Where-Object{Test-Path (Join-Path $dir.FullName $_)}){$hits+=$dir.FullName}}};if($hits.Count){Add-Result 'InstallerTemp' 'Techloq-marked mia temporary folders' 'Found' (($hits|Select-Object -Unique)-join '; ')}else{Add-Result 'InstallerTemp' 'Techloq-marked mia temporary folders' 'NotFound' ''}}catch{Add-Result 'InstallerTemp' 'Techloq-marked mia temporary folders' 'Unknown' $_.Exception.Message}}
$uninstallGuid='{BC2750CF-FFD0-49E9-966A-AE72A58ADF1C}';$installerCache='C:\ProgramData\{BC2750CF-FFD0-49E9-966A-AE72A58ADF1C}'
Probe 'InstalledApp' 'Techloq Filter exact uninstall registration' {$matches=@(Get-TqExactUninstallKeys);if($matches.Count){Add-Result 'InstalledApp' 'Techloq Filter exact uninstall registration' 'Found' (($matches.Path)-join '; ')}else{Add-Result 'InstalledApp' 'Techloq Filter exact uninstall registration' 'NotFound' ''}}
Probe 'InstallerCache' $installerCache {if(Test-Path (Join-Path $installerCache 'TechloqFilterSetup.exe') -PathType Leaf){$v=(Get-Item (Join-Path $installerCache 'TechloqFilterSetup.exe')).VersionInfo;Add-Result 'InstallerCache' $installerCache 'Found' ("Company={0}; Product={1}; Version={2}"-f$v.CompanyName,$v.ProductName,$v.FileVersion)}elseif(Test-Path $installerCache){Add-Result 'InstallerCache' $installerCache 'Unknown' 'Folder exists but setup executable is absent'}else{Add-Result 'InstallerCache' $installerCache 'NotFound' ''}}
Add-Result 'InstallerDetection' 'Techloq setup state' 'Informational' 'If all known local artifacts are absent but setup still reports installed/registered, vendor-side device or account registration is possible. Procmon showed repeated outbound setup firewall preparation.'
Probe 'Network' 'TCP 10001' {$c=@(Get-NetTCPConnection -ErrorAction Stop|Where-Object LocalPort -eq 10001);if($c.Count){Add-Result 'Network' 'TCP 10001' 'Found' ("Listeners/connections={0}"-f$c.Count)}else{Add-Result 'Network' 'TCP 10001' 'NotFound' ''}}
$summary=[pscustomobject]@{SchemaVersion=1;CheckedAt=(Get-Date).ToString('o');ComputerName=$env:COMPUTERNAME;BestEffort=$true;NonBlocking=$true;Found=@($items|Where-Object Status -eq Found).Count;Unknown=@($items|Where-Object Status -eq Unknown).Count;NotFound=@($items|Where-Object Status -eq NotFound).Count;Items=$items}
try{$dir=Split-Path -Parent $OutputPath;New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop|Out-Null;$tmp="$OutputPath.tmp";$summary|ConvertTo-Json -Depth 6|Set-Content -LiteralPath $tmp -Encoding UTF8 -ErrorAction Stop;Move-Item $tmp $OutputPath -Force -ErrorAction Stop;Write-Output "[APP:INVENTORY_PATH]$OutputPath"}catch{Write-Output "[WARN] Could not save inventory JSON: $($_.Exception.Message)"}
Write-Output ("[OK] Best-effort inventory finished: Found={0}; Unknown={1}; NotFound={2}. Unknown/access-denied items do not block uninstall."-f$summary.Found,$summary.Unknown,$summary.NotFound)
exit 0
