#!/usr/bin/env pwsh
# ThermoKeto — Zero-dependency PowerShell test runner.
# Copyright (c) 2026 Arnaud B. — Licensed under GNU GPL-3.0.

param(
    [string]$Filter = '*'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'TestHarness.psm1') -Force
Reset-TestSummary

$pattern = if ($Filter -like '*`**') { $Filter } elseif ($Filter -eq '*') { '*.Tests.ps1' } else { "*$Filter*.Tests.ps1" }
$testFiles = @(Get-ChildItem -Path $PSScriptRoot -Filter '*.Tests.ps1' -File | Where-Object { $_.Name -like $pattern } | Sort-Object Name)

if ($testFiles.Count -eq 0) {
    Write-Error "No test files matched filter '$Filter' in $PSScriptRoot"
    exit 1
}

$totalPassed = 0
$totalFailed = 0
foreach ($file in $testFiles) {
    Reset-TestSummary
    try {
        & $file.FullName
        $s = Get-TestSummary
        $totalPassed += $s.Passed
        $totalFailed += $s.Failed
    } catch {
        $totalFailed++
        Write-Host "`n[ERROR] Failed to execute $($file.Name): $($_.Exception.Message)" -ForegroundColor Red
    }
}

Write-Host "`n========================================" -ForegroundColor DarkGray
Write-Host "ThermoKeto PowerShell Tests: $totalPassed passed, $totalFailed failed ($($testFiles.Count) file(s))" -ForegroundColor $(if ($totalFailed -eq 0) { 'Green' } else { 'Red' })

if ($totalFailed -gt 0) {
    exit 1
}
exit 0
