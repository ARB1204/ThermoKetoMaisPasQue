# ThermoKeto — Lightweight zero-dependency PowerShell test harness.
# Copyright (c) 2026 Arnaud B. — Licensed under GNU GPL-3.0.

Set-StrictMode -Version Latest

$script:TestState = [ordered]@{
    Passed   = 0
    Failed   = 0
    Failures = [System.Collections.Generic.List[string]]::new()
    Context  = ''
}

function Reset-TestSummary {
    $script:TestState.Passed = 0
    $script:TestState.Failed = 0
    $script:TestState.Failures.Clear()
    $script:TestState.Context = ''
}

function Get-TestSummary {
    return [pscustomobject]@{
        Passed   = $script:TestState.Passed
        Failed   = $script:TestState.Failed
        Failures = @($script:TestState.Failures)
    }
}

function Describe {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Body
    )
    $prev = $script:TestState.Context
    $script:TestState.Context = $Name
    Write-Host "`n[$Name]" -ForegroundColor Cyan
    try {
        & $Body
    } finally {
        $script:TestState.Context = $prev
    }
}

function It {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Body
    )
    $fullName = if ($script:TestState.Context) { "$($script:TestState.Context) :: $Name" } else { $Name }
    try {
        & $Body
        $script:TestState.Passed++
        Write-Host "  [PASS] $Name" -ForegroundColor Green
    } catch {
        $script:TestState.Failed++
        $msg = $_.Exception.Message
        $script:TestState.Failures.Add("$fullName -> $msg")
        Write-Host "  [FAIL] $Name" -ForegroundColor Red
        Write-Host "         $msg" -ForegroundColor DarkRed
    }
}

function Assert-Equal {
    param(
        $Actual,
        $Expected,
        [string]$Message = ''
    )
    $isEqual = $false
    if ($null -eq $Actual -and $null -eq $Expected) {
        $isEqual = $true
    } elseif ($null -ne $Actual -and $null -ne $Expected) {
        if ($Actual -is [string] -and $Expected -is [string]) {
            $isEqual = [string]::Equals($Actual, $Expected, [System.StringComparison]::Ordinal)
        } else {
            $isEqual = ($Actual -eq $Expected)
        }
    }
    if (-not $isEqual) {
        $detail = if ($Message) { "$Message — " } else { '' }
        throw "${detail}Expected <$Expected> but got <$Actual>"
    }
}

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Message = 'Expected condition to be True'
    )
    if (-not $Condition) {
        throw $Message
    }
}

function Assert-False {
    param(
        [bool]$Condition,
        [string]$Message = 'Expected condition to be False'
    )
    if ($Condition) {
        throw $Message
    }
}

function Assert-Throws {
    param(
        [Parameter(Mandatory)][scriptblock]$Script,
        [string]$MessagePattern = ''
    )
    $threw = $false
    $caughtMsg = ''
    try {
        & $Script | Out-Null
    } catch {
        $threw = $true
        $caughtMsg = $_.Exception.Message
    }
    if (-not $threw) {
        throw 'Expected script block to throw an exception, but it succeeded.'
    }
    if ($MessagePattern -and ($caughtMsg -notmatch $MessagePattern)) {
        throw "Expected exception message matching '$MessagePattern', got '$caughtMsg'"
    }
}

Export-ModuleMember -Function @(
    'Reset-TestSummary',
    'Get-TestSummary',
    'Describe',
    'It',
    'Assert-Equal',
    'Assert-True',
    'Assert-False',
    'Assert-Throws'
)
