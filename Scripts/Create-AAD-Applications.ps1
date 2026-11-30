# Based on https://github.com/Azure-Samples/active-directory-dotnet-webapp-roleclaims/blob/master/Configure.ps1
param (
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

Connect-AzureAD -TenantId $tenantId

$createdApps = @()

# Create a Calculate Funding Service API Application for each environment
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Api Dev' -identifierUrl "https://calculatefundingserviceapidev" -replyUrl "https://calculatefundingserviceapidev" -appRoles "ExecuteApi,Permission to execute Api"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Api Test' -identifierUrl "https://calculatefundingserviceapitest" -replyUrl "https://calculatefundingserviceapitest" -appRoles "ExecuteApi,Permission to execute Api"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Api Pre-Production' -identifierUrl "https://calculatefundingserviceapipreprod" -replyUrl "https://calculatefundingserviceapipreprod" -appRoles "ExecuteApi,Permission to execute Api"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Api' -identifierUrl "https://calculatefundingserviceapi" -replyUrl "https://calculatefundingserviceapi" -appRoles "ExecuteApi,Permission to execute Api"

# Create a Nav Client application for each environment
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Nav Client Dev' -identifierUrl "https://calculatefundingservicenavclientdev" -replyUrl "https://calculatefundingservicenavclientdev"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Nav Client Test' -identifierUrl "https://calculatefundingservicenavclienttest" -replyUrl "https://calculatefundingservicenavclienttest"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Nav Client Pre-Production' -identifierUrl "https://calculatefundingservicenavclientpreprod" -replyUrl "https://calculatefundingservicenavclientpreprod"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service Nav Client' -identifierUrl "https://calculatefundingservicenavclient" -replyUrl "https://calculatefundingservicenavclient"

# Create an IEX Client application for each environment
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service IEX Client Dev' -identifierUrl "https://calculatefundingserviceiexclientdev" -replyUrl "https://calculatefundingserviceiexclientdev"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service IEX Client Test' -identifierUrl "https://calculatefundingserviceiexclienttest" -replyUrl "https://calculatefundingserviceiexclienttest"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service IEX Client Pre-Production' -identifierUrl "https://calculatefundingserviceiexclientpreprod" -replyUrl "https://calculatefundingserviceiexclientpreprod"
$createdApps += EnsureAdApplicationCreated -displayName 'Calculate Funding Service IEX Client' -identifierUrl "https://calculatefundingserviceiexclient" -replyUrl "https://calculatefundingserviceiexclient"

# Grant the standard read permission to the AAD to each application
foreach ($appName in $createdApps) {
    GrantAppPermissions -appList $createdApps -appName $appName.displayName -dependsOnAppName "Windows Azure Active Directory" -requiredDelegatedPermissions "User.Read"
}

# Grant permissions to the CFS API app to the Nav Client
GrantAppPermissions -appList $createdApps -appName 'Calculate Funding Service Nav Client Dev' -dependsOnAppName 'Calculate Funding Service Api Dev' -requiredApplicationPermissions "ExecuteAPI" -requiredDelegatedPermissions "user_impersonation"
GrantAppPermissions -appList $createdApps -appName 'Calculate Funding Service Nav Client Test' -dependsOnAppName 'Calculate Funding Service Api Test' -requiredApplicationPermissions "ExecuteAPI" -requiredDelegatedPermissions "user_impersonation"
GrantAppPermissions -appList $createdApps -appName 'Calculate Funding Service Nav Client Pre-Production' -dependsOnAppName 'Calculate Funding Service Api Pre-production' -requiredApplicationPermissions "ExecuteAPI" -requiredDelegatedPermissions "user_impersonation"
GrantAppPermissions -appList $createdApps -appName 'Calculate Funding Service Nav Client' -dependsOnAppName 'Calculate Funding Service Api' -requiredApplicationPermissions "ExecuteAPI" -requiredDelegatedPermissions "user_impersonation"

# Grant permissions to the CFS API app to the IEX Client
GrantAppPermissions -appList $createdApps -appName 'Calculate Funding Service IEX Client Dev' -dependsOnAppName 'Calculate Funding Service Api Dev' -requiredApplicationPermissions "ExecuteAPI" -requiredDelegatedPermissions "user_impersonation"
GrantAppPermissions -appList $createdApps -appName 'Calculate Funding Service IEX Client Test' -dependsOnAppName 'Calculate Funding Service Api Test' -requiredApplicationPermissions "ExecuteAPI" -requiredDelegatedPermissions "user_impersonation"
GrantAppPermissions -appList $createdApps -appName 'Calculate Funding Service IEX Client Pre-Production' -dependsOnAppName 'Calculate Funding Service Api Pre-production' -requiredApplicationPermissions "ExecuteAPI" -requiredDelegatedPermissions "user_impersonation"
GrantAppPermissions -appList $createdApps -appName 'Calculate Funding Service IEX Client' -dependsOnAppName 'Calculate Funding Service Api' -requiredApplicationPermissions "ExecuteAPI" -requiredDelegatedPermissions "user_impersonation"

Write-Host "These are the created app details, please keep them safe - the password won't be shown again"
$createdApps | Select-Object applicationId, displayName, password | Format-Table
