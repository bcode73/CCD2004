<#
.SYNOPSIS
  Creates iOS distribution signing files on Windows (no Mac needed) using the OpenSSL
  that ships with Git for Windows.

.USAGE
  Step 1 - create a private key + certificate signing request (CSR):
      powershell -ExecutionPolicy Bypass -File scripts\make-signing-files.ps1 -Step csr -Email you@example.com -Name "Your Name"

  Upload signing\CCD2004.csr at developer.apple.com > Certificates > (+) > "Apple Distribution",
  download the resulting distribution.cer into the signing\ folder.
  Then create an "App Store Connect" provisioning profile for com.ccd2004.app using that
  certificate and download it into signing\ as CCD2004_AppStore.mobileprovision.

  Step 2 - build the .p12 and print the base64 values for the GitHub secrets:
      powershell -ExecutionPolicy Bypass -File scripts\make-signing-files.ps1 -Step p12 -P12Password "choose-a-strong-password"

  The signing\ folder is git-ignored. Keep it somewhere safe and never commit it.
#>
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("csr", "p12")]
    [string]$Step,

    [string]$Email = "",
    [string]$Name = "CCD2004 Distribution",
    [string]$P12Password = "",
    [string]$OutDir = "signing"
)

$ErrorActionPreference = "Stop"

function Find-OpenSSL {
    $candidates = @(
        "$env:ProgramFiles\Git\usr\bin\openssl.exe",
        "${env:ProgramFiles(x86)}\Git\usr\bin\openssl.exe",
        "$env:LOCALAPPDATA\Programs\Git\usr\bin\openssl.exe"
    )
    foreach ($path in $candidates) {
        if (Test-Path $path) { return $path }
    }
    $cmd = Get-Command openssl -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    throw "OpenSSL not found. Install Git for Windows (https://git-scm.com) - it includes openssl.exe."
}

$openssl = Find-OpenSSL
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$key = Join-Path $OutDir "CCD2004_dist.key"
$csr = Join-Path $OutDir "CCD2004.csr"
$cer = Join-Path $OutDir "distribution.cer"
$pem = Join-Path $OutDir "distribution.pem"
$p12 = Join-Path $OutDir "CCD2004_dist.p12"
$mobileProvision = Join-Path $OutDir "CCD2004_AppStore.mobileprovision"

if ($Step -eq "csr") {
    if (-not $Email) { throw "Pass -Email (the email of your Apple developer account)." }
    if (Test-Path $key) { throw "$key already exists. Delete it only if you really want a new key." }
    & $openssl genrsa -out $key 2048
    if ($LASTEXITCODE -ne 0) { throw "openssl genrsa failed" }
    & $openssl req -new -key $key -out $csr -subj "/emailAddress=$Email/CN=$Name/C=US"
    if ($LASTEXITCODE -ne 0) { throw "openssl req failed" }
    Write-Host ""
    Write-Host "Created $csr" -ForegroundColor Green
    Write-Host "Next: upload it as an 'Apple Distribution' certificate at developer.apple.com,"
    Write-Host "save the download as $cer, create the App Store provisioning profile,"
    Write-Host "save it as $mobileProvision, then run this script with -Step p12."
    exit 0
}

if (-not $P12Password) { throw "Pass -P12Password (any strong password; it becomes the P12_PASSWORD secret)." }
foreach ($required in @($key, $cer, $mobileProvision)) {
    if (-not (Test-Path $required)) { throw "Missing $required" }
}

& $openssl x509 -inform DER -in $cer -out $pem
if ($LASTEXITCODE -ne 0) { throw "openssl x509 failed - is $cer the file downloaded from Apple?" }

# -legacy produces a PKCS#12 that the macOS 'security' tool imports reliably.
& $openssl pkcs12 -export -legacy -inkey $key -in $pem -out $p12 -name "Apple Distribution" -passout "pass:$P12Password"
if ($LASTEXITCODE -ne 0) {
    & $openssl pkcs12 -export -inkey $key -in $pem -out $p12 -name "Apple Distribution" -passout "pass:$P12Password"
    if ($LASTEXITCODE -ne 0) { throw "openssl pkcs12 failed" }
}

$certB64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Resolve-Path $p12)))
$profileB64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Resolve-Path $mobileProvision)))
Set-Content -Path (Join-Path $OutDir "BUILD_CERTIFICATE_BASE64.txt") -Value $certB64 -NoNewline
Set-Content -Path (Join-Path $OutDir "BUILD_PROVISION_PROFILE_BASE64.txt") -Value $profileB64 -NoNewline

Write-Host ""
Write-Host "Done. Add these GitHub repository secrets (Settings > Secrets and variables > Actions):" -ForegroundColor Green
Write-Host "  BUILD_CERTIFICATE_BASE64        = contents of $OutDir\BUILD_CERTIFICATE_BASE64.txt"
Write-Host "  BUILD_PROVISION_PROFILE_BASE64  = contents of $OutDir\BUILD_PROVISION_PROFILE_BASE64.txt"
Write-Host "  P12_PASSWORD                    = the password you just used"
