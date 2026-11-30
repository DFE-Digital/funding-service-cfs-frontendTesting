# Based on https://github.com/Azure-Samples/active-directory-dotnet-webapp-roleclaims/blob/master/Configure.ps1
param (
    [Parameter(ParameterSetName="ById", Mandatory=$true, ValueFromPipelineByPropertyName=$true)]
    [ValidateNotNull()]
    [string] $tenantId
)

$ErrorActionPreference = "Stop"

# Initial setup, follow prompts to install Nuget and module if not already installed
if ($null -ne (Get-Module -Name AzureAD)) {
    Install-Module AzureAD
}

Function EnsureAdApplicationCreated([string] $displayName, [string] $identifierUrl, [string] $replyUrl, [string] $appRoles = "") {
    $app = Get-AzureADApplication -Filter "DisplayName eq '$displayName'"

    $createdAppDetails = New-Object AppDetails($app.ObjectId, $app.AppId, $displayName, "<already set>")

    if ($null -eq $app) {
        $appRolesList = New-Object System.Collections.Generic.List[Microsoft.Open.AzureAD.Model.AppRole]
        foreach($appRole in $appRoles.Trim().Split("|", [System.StringSplitOptions]::RemoveEmptyEntries)) {
            $appRoleParts = $appRole.Trim().Split(",")
            $createdAppRole = CreateAppRole -name $appRoleParts[0] -description $appRoleParts[1]
            $appRolesList.Add($createdAppRole)
        }

        # Get an application key
        $appPwd = ComputePassword
        $fromDate = [DateTime]::Now
        $key = CreateAppKey -fromDate $fromDate -durationInYears 1 $appPwd

        # Create the application
        Write-Debug "Creating Azure AD Application $displayName"
        $app = New-AzureADApplication -DisplayName $displayName -IdentifierUris $identifierUrl -ReplyUrls $replyUrl -AppRoles $appRolesList -PasswordCredentials $key

        # Create a service principal for the application
        New-AzureADServicePrincipal -AppId $app.AppId > $null

        $createdAppDetails.objectId = $app.ObjectId;
        $createdAppDetails.applicationId = $app.AppId
        $createdAppDetails.password = $appPwd
    }

    return $createdAppDetails
}

Function CreateAppRole([string] $name, [string] $description)
{
    $appRole = New-Object Microsoft.Open.AzureAD.Model.AppRole
    $appRole.AllowedMemberTypes = New-Object System.Collections.Generic.List[string]
    $appRole.AllowedMemberTypes.Add("Application");
    $appRole.DisplayName = $name
    $appRole.Id = New-Guid
    $appRole.IsEnabled = $true
    $appRole.Description = $description
    $appRole.Value = $name;
    return $appRole
}

Function AddResourcePermission($requiredAccess, $exposedPermissions, [string]$requiredAccesses, [string]$permissionType)
{
    foreach($permission in $requiredAccesses.Trim().Split("|"))
    {
        foreach($exposedPermission in $exposedPermissions)
        {
            if ($exposedPermission.Value -eq $permission)
            {
                $resourceAccess = New-Object Microsoft.Open.AzureAD.Model.ResourceAccess
                $resourceAccess.Type = $permissionType # Scope = Delegated permissions | Role = Application permissions
                $resourceAccess.Id = $exposedPermission.Id # Read directory data
                $requiredAccess.ResourceAccess.Add($resourceAccess)
            }
        }
    }
}

Function GetRequiredPermissions([string] $applicationDisplayName, [string] $requiredDelegatedPermissions, [string]$requiredApplicationPermissions)
{
    $sp = Get-AzureADServicePrincipal -Filter "DisplayName eq '$applicationDisplayName'"
    $requiredAccess = New-Object Microsoft.Open.AzureAD.Model.RequiredResourceAccess
    $requiredAccess.ResourceAppId = $sp.AppId
    $requiredAccess.ResourceAccess = New-Object System.Collections.Generic.List[Microsoft.Open.AzureAD.Model.ResourceAccess]

    # $sp.Oauth2Permissions | Select Id,AdminConsentDisplayName,Value: To see the list of all the Delegated permissions for the application:
    if ($requiredDelegatedPermissions)
    {
        AddResourcePermission $requiredAccess -exposedPermissions $sp.Oauth2Permissions -requiredAccesses $requiredDelegatedPermissions -permissionType "Scope"
    }

    # $sp.AppRoles | Select Id,AdminConsentDisplayName,Value: To see the list of all the Application permissions for the application
    if ($requiredApplicationPermissions)
    {
        AddResourcePermission $requiredAccess -exposedPermissions $sp.AppRoles -requiredAccesses $requiredApplicationPermissions -permissionType "Role"
    }

    if ($requiredAccess.ResourceAccess.Count -eq 0) {
        throw "Could not find any permissions to add from '$requiredDelegatedPermissions' and '$requiredApplicationPermissions'"
    }

    return $requiredAccess
}

Function GrantAppPermissions($appList, [string] $appName, [string] $dependsOnAppName, [string] $requiredDelegatedPermissions, [string]$requiredApplicationPermissions) {
    $appDetails = $appList | Where-Object { $_.displayName -eq $appName }
    if (!$appDetails) { throw "Could not find app '$appName' in list"}

    $app = Get-AzureADApplication -ObjectId $appDetails.objectId

    $requiredResources = $app.RequiredResourceAccess
    $requiredPermissions = GetRequiredPermissions -applicationDisplayName $dependsOnAppName -requiredApplicationPermissions $requiredApplicationPermissions -requiredDelegatedPermissions $requiredDelegatedPermissions;
    $requiredResources.Add($requiredPermissions)

    Write-Debug "Granting permissions on $appName to $dependsOnAppName for permissions $permissionList"
    Set-AzureADApplication -ObjectId $appDetails.objectId -RequiredResourceAccess $requiredResources
}

# Create a password that can be used as an application key
Function ComputePassword
{
    $aesManaged = New-Object "System.Security.Cryptography.AesManaged"
    $aesManaged.Mode = [System.Security.Cryptography.CipherMode]::CBC
    $aesManaged.Padding = [System.Security.Cryptography.PaddingMode]::Zeros
    $aesManaged.BlockSize = 128
    $aesManaged.KeySize = 256
    $aesManaged.GenerateKey()
    return [System.Convert]::ToBase64String($aesManaged.Key)
}

# Create an application key
Function CreateAppKey([DateTime] $fromDate, [int] $durationInYears, [string]$pw)
{
    $endDate = $fromDate.AddYears($durationInYears)
    $keyId = (New-Guid).ToString();
    $key = New-Object Microsoft.Open.AzureAD.Model.PasswordCredential($null, $endDate, $keyId, $fromDate, $pw)
    return $key
}

Class AppDetails {
    [string] $objectId
    [string] $applicationId
    [string] $displayName
    [string] $password

    AppDetails([string] $objectId, [string] $applicationId, [string] $displayName, [string] $password) {
        $this.objectId = $objectId
        $this.applicationId = $applicationId
        $this.displayName = $displayName
        $this.password = $password
    }
}

Write-Host "Requesting credentials to connect to AAD"
Connect-AzureAD -TenantId $tenantId

Write-Host "Creating Applications"
$createdApps = @()

# Create a Application for each API in the Development environment
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Calcs API Dev' -identifierUrl "https://calculatefundingservicecalcsapidev" -replyUrl "https://calculatefundingservicecalcsapidev"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Datasets API Dev' -identifierUrl "https://calculatefundingservicedatasetsapidev" -replyUrl "https://calculatefundingservicedatasetsapidev"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Results API Dev' -identifierUrl "https://calculatefundingserviceresultsapidev" -replyUrl "https://calculatefundingserviceresultsapidev"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Specs API Dev' -identifierUrl "https://calculatefundingservicespecsapidev" -replyUrl "https://calculatefundingservicespecsapidev"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Users API Dev' -identifierUrl "https://calculatefundingserviceusersapidev" -replyUrl "https://calculatefundingserviceusersapidev"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Calcs Function Dev' -identifierUrl "https://calculatefundingservicecalcsfunctiondev" -replyUrl "https://calculatefundingservicecalcsfunctiondev"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Calc Engine Function Dev' -identifierUrl "https://calculatefundingservicecalcenginefunctiondev" -replyUrl "https://calculatefundingservicecalcenginefunctiondev"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Datasets Function Dev' -identifierUrl "https://calculatefundingservicedatasetsfunctiondev" -replyUrl "https://calculatefundingservicedatasetsfunctiondev"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Results Function Dev' -identifierUrl "https://calculatefundingserviceresultsfunctiondev" -replyUrl "https://calculatefundingserviceresultsfunctiondev"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Specs Function Dev' -identifierUrl "https://calculatefundingservicespecsfunctiondev" -replyUrl "https://calculatefundingservicespecsfunctiondev"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Users Function Dev' -identifierUrl "https://calculatefundingserviceusersfunctiondev" -replyUrl "https://calculatefundingserviceusersfunctiondev"

# Create a Application for each API in the Test environment
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Calcs API Test' -identifierUrl "https://calculatefundingservicecalcsapitest" -replyUrl "https://calculatefundingservicecalcsapitest"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Datasets API Test' -identifierUrl "https://calculatefundingservicedatasetsapitest" -replyUrl "https://calculatefundingservicedatasetsapitest"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Results API Test' -identifierUrl "https://calculatefundingserviceresultsapitest" -replyUrl "https://calculatefundingserviceresultsapitest"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Specs API Test' -identifierUrl "https://calculatefundingservicespecsapitest" -replyUrl "https://calculatefundingservicespecsapitest"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Users API Test' -identifierUrl "https://calculatefundingserviceusersapitest" -replyUrl "https://calculatefundingserviceusersapitest"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Calcs Function Test' -identifierUrl "https://calculatefundingservicecalcsfunctiontest" -replyUrl "https://calculatefundingservicecalcsfunctiontest"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Calc Engine Function Test' -identifierUrl "https://calculatefundingservicecalcenginefunctiontest" -replyUrl "https://calculatefundingservicecalcenginefunctiontest"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Datasets Function Test' -identifierUrl "https://calculatefundingservicedatasetsfunctiontest" -replyUrl "https://calculatefundingservicedatasetsfunctiontest"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Results Function Test' -identifierUrl "https://calculatefundingserviceresultsfunctiontest" -replyUrl "https://calculatefundingserviceresultsfunctiontest"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Specs Function Test' -identifierUrl "https://calculatefundingservicespecsfunctiontest" -replyUrl "https://calculatefundingservicespecsfunctiontest"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Users Function Test' -identifierUrl "https://calculatefundingserviceusersfunctiontest" -replyUrl "https://calculatefundingserviceusersfunctiontest"

# Create a Application for each API in the Pre-Production environment
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Calcs API Pre-Production' -identifierUrl "https://calculatefundingservicecalcsapipreprod" -replyUrl "https://calculatefundingservicecalcsapipreprod"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Datasets API Pre-Production' -identifierUrl "https://calculatefundingservicedatasetsapipreprod" -replyUrl "https://calculatefundingservicedatasetsapipreprod"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Results API Pre-Production' -identifierUrl "https://calculatefundingserviceresultsapipreprod" -replyUrl "https://calculatefundingserviceresultsapipreprod"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Specs API Pre-Production' -identifierUrl "https://calculatefundingservicespecsapipreprod" -replyUrl "https://calculatefundingservicespecsapipreprod"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Users API Pre-Production' -identifierUrl "https://calculatefundingserviceusersapipreprod" -replyUrl "https://calculatefundingserviceusersapipreprod"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Calcs Function Pre-Production' -identifierUrl "https://calculatefundingservicecalcsfunctionpreprod" -replyUrl "https://calculatefundingservicecalcsfunctionpreprod"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Calc Engine Function Pre-Production' -identifierUrl "https://calculatefundingservicecalcenginefunctionpreprod" -replyUrl "https://calculatefundingservicecalcenginefunctionpreprod"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Datasets Function Pre-Production' -identifierUrl "https://calculatefundingservicedatasetsfunctionpreprod" -replyUrl "https://calculatefundingservicedatasetsfunctionpreprod"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Results Function Pre-Production' -identifierUrl "https://calculatefundingserviceresultsfunctionpreprod" -replyUrl "https://calculatefundingserviceresultsfunctionpreprod"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Specs Function Pre-Production' -identifierUrl "https://calculatefundingservicespecsfunctionpreprod" -replyUrl "https://calculatefundingservicespecsfunctionpreprod"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Users Function Pre-Production' -identifierUrl "https://calculatefundingserviceusersfunctionpreprod" -replyUrl "https://calculatefundingserviceusersfunctionpreprod"

# Create a Application for each API in the Production environment
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Calcs API' -identifierUrl "https://calculatefundingservicecalcsapi" -replyUrl "https://calculatefundingservicecalcsapi"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Datasets API' -identifierUrl "https://calculatefundingservicedatasetsapi" -replyUrl "https://calculatefundingservicedatasetsapi"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Results API' -identifierUrl "https://calculatefundingserviceresultsapi" -replyUrl "https://calculatefundingserviceresultsapi"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Specs API' -identifierUrl "https://calculatefundingservicespecsapi" -replyUrl "https://calculatefundingservicespecsapi"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Users API' -identifierUrl "https://calculatefundingserviceusersapi" -replyUrl "https://calculatefundingserviceusersapi"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Calcs Function' -identifierUrl "https://calculatefundingservicecalcsfunction" -replyUrl "https://calculatefundingservicecalcsfunction" 
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Calc Engine Function' -identifierUrl "https://calculatefundingservicecalcenginefunction" -replyUrl "https://calculatefundingservicecalcenginefunction"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Datasets Function' -identifierUrl "https://calculatefundingservicedatasetsfunction" -replyUrl "https://calculatefundingservicedatasetsfunction"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Results Function' -identifierUrl "https://calculatefundingserviceresultsfunction" -replyUrl "https://calculatefundingserviceresultsfunction"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Specs Function' -identifierUrl "https://calculatefundingservicespecsfunction" -replyUrl "https://calculatefundingservicespecsfunction"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Users Function' -identifierUrl "https://calculatefundingserviceusersfunction" -replyUrl "https://calculatefundingserviceusersfunction"

Write-Host "Assigning basic permissions"
# Grant the standard read permission to the AAD to each application
foreach ($appName in $createdApps) {
    GrantAppPermissions -appList $createdApps -appName $appName.displayName -dependsOnAppName "Windows Azure Active Directory" -requiredDelegatedPermissions "User.Read"
}

Write-Host "These are the created app details, please keep them safe - the password won't be shown again"
$createdApps | Select-Object applicationId, password, displayName | Format-Table
