# Run elevated in the guest. LGIddHelper needs an interactive console session.
param([Parameter(Mandatory)][string]$User, [Parameter(Mandatory)][string]$Password)
$ErrorActionPreference = 'Stop'
$k = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
Set-ItemProperty $k AutoAdminLogon '1'
Set-ItemProperty $k DefaultUserName $User
Set-ItemProperty $k DefaultPassword $Password
Set-ItemProperty $k DefaultDomainName $env:COMPUTERNAME
powercfg /change monitor-timeout-ac 0
powercfg /change standby-timeout-ac 0
