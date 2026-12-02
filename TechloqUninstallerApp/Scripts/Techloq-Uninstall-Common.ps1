Set-StrictMode -Version Latest
$script:TechloqConfig = [ordered]@{
    WorkRoot = 'C:\Techloq-OneReboot'
    TaskName = 'Techloq-OneReboot-Cleanup'
    ProductName = 'Techloq Filter'
    Publisher = 'TechLoq'
    ProductRoot = 'C:\Program Files (x86)\Techloq Filter'
    DriverPath = 'C:\Windows\System32\drivers\tpd.sys'
    TpsPath = 'C:\Windows\System32\tps.exe'
    LogFolder = 'C:\Windows\Logs\Techloq'
    Services = @('tps','tpd','WindowsFilterService','WindowsFilterUpdateService')
    InstallerGuid = '{BC2750CF-FFD0-49E9-966A-AE72A58ADF1C}'
    InstallerCache = 'C:\ProgramData\{BC2750CF-FFD0-49E9-966A-AE72A58ADF1C}'
    StartMenuFolder = 'C:\ProgramData\Microsoft\Windows\Start Menu\Programs\Techloq Filter'
    CertificateThumbprint = '5877DC483C7F3B9699D626B941127A4662FA1EAF'
    ExtensionId = 'mihddcincafndpppmnblllhmedodgicc'
    FirewallRuleNames = @('{ADC2A8AD-E549-421A-8AAD-5139FE8DB92A}','{FBD11B87-34D8-4762-B5BC-4DA96D610301}')
}
$script:StateFile = Join-Path $script:TechloqConfig.WorkRoot 'State.json'
$script:ResultFile = Join-Path $script:TechloqConfig.WorkRoot 'Techloq-Removal-Result.txt'
$script:VerificationFile = Join-Path $script:TechloqConfig.WorkRoot 'PostRemoval-Verification.json'
$script:CleanupLog = Join-Path $script:TechloqConfig.WorkRoot 'Techloq-Removal.log'

function Get-TqPropertyValue {
    param([object]$Object,[string]$Name,[object]$Default='')
    if($null -eq $Object){return $Default}
    $property=$Object.PSObject.Properties[$Name]
    if($null -eq $property){return $Default}
    return $property.Value
}

function Get-TqExactUninstallKeys {
    $roots=@('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')
    foreach($root in $roots){
        if(-not(Test-Path $root)){continue}
        foreach($key in Get-ChildItem $root -ErrorAction SilentlyContinue){
            $item=Get-ItemProperty $key.PSPath -ErrorAction SilentlyContinue
            $displayName=[string](Get-TqPropertyValue $item 'DisplayName')
            $publisher=[string](Get-TqPropertyValue $item 'Publisher')
            $installLocation=[string](Get-TqPropertyValue $item 'InstallLocation')
            $joined=@([string](Get-TqPropertyValue $item 'UninstallString'),[string](Get-TqPropertyValue $item 'ModifyPath'),[string](Get-TqPropertyValue $item 'DisplayIcon')) -join ' '
            if($displayName -eq $script:TechloqConfig.ProductName -and $publisher -eq $script:TechloqConfig.Publisher -and $installLocation -eq $script:TechloqConfig.ProductRoot -and $joined -match [regex]::Escape($script:TechloqConfig.InstallerGuid)){
                [pscustomobject]@{Path=$key.PSPath;DisplayName=$displayName;Publisher=$publisher;InstallLocation=$installLocation}
            }
        }
    }
}

function Get-TqState {
    if(-not(Test-Path -LiteralPath $script:StateFile -PathType Leaf)){return $null}
    Get-Content -LiteralPath $script:StateFile -Raw | ConvertFrom-Json
}

function Set-TqState {
    param([hashtable]$Values)
    New-Item -ItemType Directory -Path $script:TechloqConfig.WorkRoot -Force|Out-Null
    $current=[ordered]@{}
    $old=Get-TqState
    if($old){foreach($p in $old.PSObject.Properties){$current[$p.Name]=$p.Value}}
    foreach($key in $Values.Keys){$current[$key]=$Values[$key]}
    $current['UpdatedAt']=(Get-Date).ToString('o')
    $current|ConvertTo-Json -Depth 8|Set-Content -LiteralPath $script:StateFile -Encoding UTF8
}

function New-TqResult {
    param([string]$Category,[string]$Name,[string]$Status,[string]$Details='')
    [pscustomobject]@{Category=$Category;Name=$Name;Status=$Status;Details=$Details}
}
