# CI job test-install (.github/workflows/windows-installer.yaml): runs `test_install.py install` as
# a new account that is no administrator and has no network. Its name has a space and a letter that
# is not in ASCII, so its folders have them too.
#   powershell -File as_account.ps1 <setup program>
# It adds an account and a rule of the firewall, so it runs on GitHub's own runners only.
param([Parameter(Mandatory)] [string] $Setup)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
  throw 'This adds an account and changes the firewall: it runs on GitHub''s own runners only.'
}

$name = "Ra$([char] 0xEB)lle Test"
$password = ConvertTo-SecureString "Rv1!$([guid]::NewGuid())" -AsPlainText -Force
$account = New-LocalUser -Name $name -Password $password
Add-LocalGroupMember -SID S-1-5-32-545 -Member $account  # Users
# The firewall leaves the computer's own addresses (127.0.0.1) alone
Set-NetFirewallProfile -All -Enabled True
New-NetFirewallRule -DisplayName 'RAVE test: no network' -Direction Outbound -Action Block `
  -LocalUser "D:(A;;CC;;;$($account.SID))" | Out-Null

# The account can read what is here
$folder = Join-Path $env:PUBLIC 'rave-test'
New-Item -ItemType Directory $folder | Out-Null
$here = $PSScriptRoot
Copy-Item $Setup, "$here\test_install.py", "$here\..\desktop.py", "$here\..\helpers.py", "$here\..\postinstall.py" $folder
$program = Join-Path $folder (Split-Path -Leaf $Setup)
$output = Join-Path $folder 'output.txt'
$errors = Join-Path $folder 'errors.txt'
$process = Start-Process (Get-Command python).Source "-B test_install.py install `"$program`" --own-environment" `
  -Credential (New-Object System.Management.Automation.PSCredential $name, $password) -LoadUserProfile `
  -WorkingDirectory $folder -RedirectStandardOutput $output -RedirectStandardError $errors -PassThru
$null = $process.Handle  # Windows keeps the exit status for who has one

# Show what the test says while it runs
$file = [IO.File]::Open($output, 'Open', 'Read', 'ReadWrite')
$reader = New-Object IO.StreamReader $file, ([Text.Encoding]::UTF8)
do {
  Start-Sleep 2
  $ended = $process.HasExited
  Write-Host -NoNewline $reader.ReadToEnd()
} until ($ended)
Get-Content -Encoding UTF8 $errors
if ($process.ExitCode -ne 0) {
  Write-Host "test_install.py ended with status $($process.ExitCode)"
  exit 1
}
exit 0
