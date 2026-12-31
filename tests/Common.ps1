#requires -Version 5.1
<#
.SYNOPSIS
Loads pstui with temporary settings and data folders, and defines the test helpers.
Both test scripts dot-source this file.
#>

. (Join-Path (Split-Path $PSScriptRoot) 'pstui.ps1')

$script:Failed = 0
$script:Folder = Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString('N'))

function Test-Case {
    <#
    .SYNOPSIS
    Runs one check and prints the result.
    #>
    [OutputType([void])]
    param([string]$Name, [scriptblock]$Body)
    try {
        $null = & $Body
        Write-Output "ok    $Name"
    }
    catch {
        $script:Failed++
        Write-Output "FAIL  $Name`: $_ $($_.InvocationInfo.PositionMessage)"
    }
}

function Assert-Equal {
    <#
    .SYNOPSIS
    Throws unless two values have the same JSON form.
    #>
    [OutputType([void])]
    param([object]$Actual, [object]$Expected)
    $left = ConvertTo-JsonText $Actual
    $right = ConvertTo-JsonText $Expected
    if ($left -cne $right) { throw "got $left, expected $right" }
}

function Assert-Throw {
    <#
    .SYNOPSIS
    Throws unless a script block fails with a matching message.
    #>
    [OutputType([void])]
    param([scriptblock]$Body, [string]$Pattern)
    $message = ''
    try { $null = & $Body } catch { $message = "$_" }
    if ($message -notmatch $Pattern) { throw "expected '$Pattern', got '$message'" }
}

function Complete-Test {
    [OutputType([void])]
    param()
    [IO.Directory]::Delete($script:Folder, $true)
    Write-Output "$($script:Failed) failed"
    exit $script:Failed
}

# Keep this computer's own settings out of the tests.
Get-ChildItem Env:PSTUI_* | Remove-Item
$script:UserFolder = Join-Path $script:Folder 'user'
$script:AgentsFolder = Join-Path $script:Folder 'agents'
$script:StartFolder = Join-Path $script:Folder 'project'
$null = [IO.Directory]::CreateDirectory((Join-Path $script:StartFolder '.pstui'))
$null = [IO.Directory]::CreateDirectory($script:UserFolder)
Initialize-DataFolder (Join-Path $script:Folder 'data')
Write-TextFile (Join-Path $script:UserFolder 'trustedFolders.json') (
    ConvertTo-JsonText @{ $script:Folder = 'TRUST_FOLDER' })
Import-Config

Write-Output "PowerShell $($PSVersionTable.PSVersion) on $([Environment]::OSVersion)"
