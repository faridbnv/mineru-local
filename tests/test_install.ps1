# Tests for the checks and setup choice in install.ps1. Plain PowerShell 5.1, no Pester needed.
# Run: powershell -NoProfile -ExecutionPolicy Bypass -File tests\test_install.ps1
$ErrorActionPreference = 'Stop'
$env:MINERU_LOCAL_TESTING = '1'
. "$PSScriptRoot\..\install.ps1"
$env:MINERU_LOCAL_TESTING = $null

$script:failed = 0
function Test-Case([string]$Name, [scriptblock]$Body) {
    try {
        $ok = & $Body
        if ($ok -eq $true) { Write-Host "PASS $Name" }
        else { Write-Host "FAIL $Name" -ForegroundColor Red; $script:failed++ }
    } catch { Write-Host "FAIL $Name : $_" -ForegroundColor Red; $script:failed++ }
}

$recipes = Get-Recipes "$PSScriptRoot\..\recipes"
$dir = 'C:\Users\you\AppData\Local\Programs\mineru-local'

function New-Facts([object[]]$Gpus, [double]$Ram = 15.7) {
    @{ WindowsBuild = 26100; WindowsCaption = 'Windows 11 Home'; Arch = 'x64'; RamGiB = $Ram; OnBattery = $false
       LongPaths = $false; Vulkan = $true; VcRuntime = $true; Gpus = @($Gpus) }
}
function New-Nv([string]$Name, [double]$Vram, [double]$Cc, [string]$Cuda = '13.0', [int]$Index = 0) {
    @{ Name = $Name; Vendor = 'nvidia'; VramGiB = $Vram; FreeVramGiB = $Vram - 0.5; ComputeCap = $Cc; DriverCuda = $Cuda; Index = $Index }
}
function New-Gpu([string]$Name, [string]$Vendor, [double]$Vram = 0) {
    @{ Name = $Name; Vendor = $Vendor; VramGiB = $Vram; FreeVramGiB = $null; ComputeCap = $null; DriverCuda = $null; Index = $null }
}
function Invoke-Check($Facts, [string]$Forced = '', [string]$Dir = $dir) {
    Test-Machine -Facts $Facts -Recipes $recipes -Dir $Dir -DiskFreeGB 200 -FolderStatus 'empty' -Forced $Forced
}
function Get-Fail($r) { @($r.Results | Where-Object { $_.Status -eq 'FAIL' }) }
function Get-FailText($r) { (Get-Fail $r | ForEach-Object { $_.Title + ' ' + ($_.Detail -join ' ') }) -join ' | ' }

Test-Case 'RTX 3070 8 GB, 16 GB RAM -> windows-nvidia' {
    $r = Invoke-Check (New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6))
    $r.Ok -and $r.Recipe.id -eq 'windows-nvidia'
}
Test-Case 'RTX 3070 Ti Laptop reporting 7.9 GiB passes the 8 GB rule' {
    $r = Invoke-Check (New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070 Ti Laptop GPU' 7.9 8.6))
    $r.Ok -and $r.Recipe.id -eq 'windows-nvidia'
}
Test-Case 'RTX 5080 -> windows-nvidia-blackwell' {
    $r = Invoke-Check (New-Facts @(New-Nv 'NVIDIA GeForce RTX 5080' 16 12.0))
    $r.Ok -and $r.Recipe.id -eq 'windows-nvidia-blackwell'
}
Test-Case 'RTX 2060 6 GB -> windows-gpu, says why LMDeploy was skipped' {
    $r = Invoke-Check (New-Facts @(New-Nv 'NVIDIA GeForce RTX 2060' 6.0 7.5))
    $r.Ok -and $r.Recipe.id -eq 'windows-gpu' -and (($r.Skipped | ForEach-Object { $_.Reason }) -join ' ') -match '8 GB'
}
Test-Case 'GTX 1080 (6.1) 8 GB -> windows-gpu' {
    $r = Invoke-Check (New-Facts @(New-Nv 'NVIDIA GeForce GTX 1080' 8.0 6.1))
    $r.Ok -and $r.Recipe.id -eq 'windows-gpu'
}
Test-Case 'AMD RX 7600 -> windows-gpu' {
    $r = Invoke-Check (New-Facts @(New-Gpu 'AMD Radeon RX 7600' 'amd' 8))
    $r.Ok -and $r.Recipe.id -eq 'windows-gpu'
}
Test-Case 'Intel iGPU with 16 GB RAM -> windows-gpu' {
    $r = Invoke-Check (New-Facts @(New-Gpu 'Intel(R) UHD Graphics 620' 'intel'))
    $r.Ok -and $r.Recipe.id -eq 'windows-gpu'
}
Test-Case 'RTX 3070 with a CUDA 12.2 driver is refused with a driver fix, not given windows-gpu' {
    $r = Invoke-Check (New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6 '12.2'))
    (-not $r.Ok) -and $r.Recipe.id -eq 'windows-nvidia' -and (Get-FailText $r) -match 'driver'
}
Test-Case 'NVIDIA GPU without nvidia-smi is refused with a driver fix' {
    $g = New-Nv 'NVIDIA GeForce RTX 3070' 0 0 $null
    $g.VramGiB = $null; $g.ComputeCap = $null; $g.DriverCuda = $null; $g.NoSmi = $true
    $r = Invoke-Check (New-Facts @($g))
    (-not $r.Ok) -and (Get-FailText $r) -match 'driver'
}
Test-Case '6 GB RAM is refused' {
    $r = Invoke-Check (New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6) 5.8)
    (-not $r.Ok) -and (Get-FailText $r) -match 'RAM'
}
Test-Case 'RTX 3070 with 12 GB RAM -> windows-gpu (memory adapts the setup)' {
    $r = Invoke-Check (New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6) 11.8)
    $r.Ok -and $r.Recipe.id -eq 'windows-gpu'
}
Test-Case 'No GPU is refused and names the problem' {
    $r = Invoke-Check (New-Facts @())
    (-not $r.Ok) -and (Get-FailText $r) -match 'GPU'
}
Test-Case 'ARM is refused' {
    $f = New-Facts @(New-Gpu 'Qualcomm Adreno' 'other'); $f.Arch = 'arm64'
    $r = Invoke-Check $f
    (-not $r.Ok) -and (Get-FailText $r) -match 'ARM'
}
Test-Case 'Windows older than 1809 is refused' {
    $f = New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6); $f.WindowsBuild = 17134
    $r = Invoke-Check $f
    (-not $r.Ok) -and (Get-FailText $r) -match 'Windows'
}
Test-Case 'Non-ASCII install folder is refused' {
    $r = Invoke-Check (New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6)) '' ('C:\Users\Jos' + [char]0x00E9 + '\mineru-local')
    (-not $r.Ok) -and (Get-FailText $r) -match 'ASCII'
}
Test-Case '120-character folder with long paths off is refused' {
    $r = Invoke-Check (New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6)) '' ('C:\' + ('a' * 117))
    (-not $r.Ok) -and (Get-FailText $r) -match 'long'
}
Test-Case '120-character folder with long paths on is fine' {
    $f = New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6); $f.LongPaths = $true
    $r = Invoke-Check $f '' ('C:\' + ('a' * 117))
    $r.Ok
}
Test-Case 'Network folder is refused' {
    $r = Invoke-Check (New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6)) '' '\\server\share\mineru'
    (-not $r.Ok) -and (Get-FailText $r) -match 'network'
}
Test-Case 'iGPU + RTX 3060 12 GB -> windows-nvidia on the NVIDIA card index' {
    $r = Invoke-Check (New-Facts @((New-Gpu 'Intel(R) UHD Graphics' 'intel'), (New-Nv 'NVIDIA GeForce RTX 3060' 12 8.6 '13.0' 0)))
    $r.Ok -and $r.Recipe.id -eq 'windows-nvidia' -and $r.Gpu.Index -eq 0
}
Test-Case 'Two NVIDIA cards -> the one with the most memory' {
    $r = Invoke-Check (New-Facts @((New-Nv 'NVIDIA GeForce RTX 3070' 8 8.6 '13.0' 0), (New-Nv 'NVIDIA GeForce RTX 3090' 24 8.6 '13.0' 1)))
    $r.Ok -and $r.Gpu.Index -eq 1
}
Test-Case 'AMD without Vulkan is refused with a Vulkan fix' {
    $f = New-Facts @(New-Gpu 'AMD Radeon RX 7600' 'amd' 8); $f.Vulkan = $false
    $r = Invoke-Check $f
    (-not $r.Ok) -and (Get-FailText $r) -match 'Vulkan'
}
Test-Case 'Missing VC++ runtime is refused' {
    $f = New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6); $f.VcRuntime = $false
    $r = Invoke-Check $f
    (-not $r.Ok) -and (Get-FailText $r) -match 'Visual C\+\+'
}
Test-Case 'Not enough disk is refused' {
    $r = Test-Machine -Facts (New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6)) -Recipes $recipes -Dir $dir -DiskFreeGB 9 -FolderStatus 'empty'
    (-not $r.Ok) -and (Get-FailText $r) -match 'Disk'
}
Test-Case 'Foreign non-empty folder is refused' {
    $r = Test-Machine -Facts (New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6)) -Recipes $recipes -Dir $dir -DiskFreeGB 200 -FolderStatus 'foreign'
    (-not $r.Ok) -and (Get-FailText $r) -match 'folder'
}
Test-Case '-Recipe windows-gpu on an RTX 3070 is honoured' {
    $r = Invoke-Check (New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6)) 'windows-gpu'
    $r.Ok -and $r.Recipe.id -eq 'windows-gpu'
}
Test-Case '-Recipe windows-nvidia on an AMD card is refused' {
    $r = Invoke-Check (New-Facts @(New-Gpu 'AMD Radeon RX 7600' 'amd' 8)) 'windows-nvidia'
    (-not $r.Ok) -and (Get-FailText $r) -match 'windows-nvidia'
}
Test-Case '-Recipe with an unknown name is refused' {
    $r = Invoke-Check (New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6)) 'nope'
    (-not $r.Ok) -and (Get-FailText $r) -match 'nope'
}
Test-Case 'On battery gives a warning, not a failure' {
    $f = New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6); $f.OnBattery = $true
    $r = Invoke-Check $f
    $r.Ok -and @($r.Results | Where-Object { $_.Status -eq 'WARN' }).Count -ge 1
}
Test-Case 'Parse nvidia-smi CSV and header' {
    $gpus = ConvertFrom-NvidiaSmi -Csv @('0, NVIDIA GeForce RTX 3070 Ti Laptop GPU, 8192, 7553, 8.6') -Header 'Driver Version: 621.47   CUDA Version: 13.0'
    $gpus.Count -eq 1 -and $gpus[0].VramGiB -eq 8 -and $gpus[0].ComputeCap -eq 8.6 -and $gpus[0].DriverCuda -eq '13.0' -and $gpus[0].Index -eq 0
}
Test-Case 'Parse the newer nvidia-smi header (CUDA UMD Version)' {
    $gpus = ConvertFrom-NvidiaSmi -Csv @('0, NVIDIA GeForce RTX 3070 Ti Laptop GPU, 8192, 7553, 8.6') -Header '| NVIDIA-SMI 621.47                 KMD Version: 621.47        CUDA UMD Version: 13.5     |'
    $gpus[0].DriverCuda -eq '13.5'
}
Test-Case 'An unfinished install in the folder is continued, and says so' {
    $r = Test-Machine -Facts (New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6)) -Recipes $recipes -Dir $dir -DiskFreeGB 200 -FolderStatus 'partial'
    $r.Ok -and (($r.Results | Where-Object { $_.Title -like 'Install folder*' }).Title -match 'unfinished')
}
function New-TempDir([string]$Name) {
    $t = Join-Path ([IO.Path]::GetTempPath()) "$Name-$PID"
    if (Test-Path $t) { cmd /c rmdir /s /q "`"$t`"" }
    New-Item -ItemType Directory -Force $t | Out-Null
    $t
}
function New-FakeInstall([string]$Root, [bool]$Complete = $true) {
    New-Item -ItemType Directory -Force "$Root\app", "$Root\bin", "$Root\venv\Lib", "$Root\data" | Out-Null
    Set-Content "$Root\app\install.ps1" 'x'; Set-Content "$Root\bin\mineru-local.cmd" 'x'; Set-Content "$Root\venv\Lib\a.py" 'x'
    Write-State $Root @{ tool = 'mineru-local'; app_version = '0.1.0'; recipe = 'windows-nvidia'; complete = $Complete }
}
Test-Case 'A folder with an unfinished install reads as partial, a finished one as install' {
    $t = New-TempDir 'ml-status'
    try {
        New-FakeInstall $t $false
        $a = Get-FolderStatus $t
        New-FakeInstall $t $true
        ($a -eq 'partial') -and ((Get-FolderStatus $t) -eq 'install')
    } finally { Remove-Item -Recurse -Force $t }
}
Test-Case 'Another tool''s state.json does not make a folder an install' {
    $t = New-TempDir 'ml-foreign'
    try {
        Write-State $t @{ complete = $false; other = 'tool' }
        $a = Get-FolderStatus $t
        Write-State $t @{ app_version = '0.1.0'; recipe = 'windows-nvidia'; complete = $true }  # no tool = 'mineru-local'
        ($a -eq 'foreign') -and ((Get-FolderStatus $t) -eq 'foreign')
    } finally { Remove-Item -Recurse -Force $t }
}
Test-Case 'An install that stopped before copying its files is still ours to continue' {
    $t = New-TempDir 'ml-early'
    try {
        New-Item -ItemType Directory "$t\bin" | Out-Null
        Write-State $t @{ tool = 'mineru-local'; app_version = '0.1.0'; recipe = 'windows-nvidia'; complete = $false }
        (Get-FolderStatus $t) -eq 'partial'
    } finally { Remove-Item -Recurse -Force $t }
}
Test-Case 'A rerun keeps the setup and options chosen at install, unless given again' {
    $saved = [pscustomobject]@{ forced_recipe = 'windows-gpu'; no_path = $true; no_shortcut = $false }
    $c = Get-Choices $saved '' $false $false
    $given = Get-Choices $saved 'windows-nvidia' $false $false
    ($c.Recipe -eq 'windows-gpu') -and $c.NoPath -and -not $c.NoShortcut -and ($given.Recipe -eq 'windows-nvidia') -and
        ((Get-Choices $null '' $false $true).NoShortcut)
}
Test-Case 'The summary says when it repairs, updates or changes the setup' {
    $old = [pscustomobject]@{ app_version = $AppVersion; recipe = 'windows-nvidia'; complete = $true }
    $repair = Get-SummaryTitle 'install' $old 'windows-nvidia'
    $change = Get-SummaryTitle 'install' $old 'windows-gpu'
    $older = Get-SummaryTitle 'install' ([pscustomobject]@{ app_version = '0.0.1'; recipe = 'windows-nvidia'; complete = $true }) 'windows-nvidia'
    ((Get-SummaryTitle 'empty' $null 'windows-nvidia') -eq 'Ready to install') -and ($repair -match 'already installed') -and
        ($change -match 'windows-nvidia to windows-gpu') -and ($older -match '0\.0\.1')
}
Test-Case 'A broken uv.exe left by an interrupted copy is fetched again' {
    $t = New-TempDir 'ml-uv'
    try {
        Set-Content "$t\uv.exe" 'half a file'
        (-not (Test-UvReady "$t\uv.exe")) -and (-not (Test-UvReady "$t\missing.exe"))
    } finally { Remove-Item -Recurse -Force $t }
}
function Invoke-NetCheck([string[]]$Blocked) {
    $probe = { param($Hosts) @($Hosts | Where-Object { $_ -in $Blocked }) }.GetNewClosure()
    Test-Machine -Facts (New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6)) -Recipes $recipes -Dir $dir -DiskFreeGB 200 -HostProbe $probe
}
Test-Case 'Models come from Hugging Face when it can be reached' {
    $r = Invoke-NetCheck @()
    $r.Ok -and $r.ModelSource -eq 'huggingface'
}
Test-Case 'Hugging Face blocked: models come from ModelScope, and the report says so' {
    $r = Invoke-NetCheck @('huggingface.co')
    $r.Ok -and $r.ModelSource -eq 'modelscope' -and (($r.Results | ForEach-Object { $_.Title + ($_.Detail -join ' ') }) -join ' ') -match 'ModelScope'
}
Test-Case 'Both model sites blocked is refused, naming both' {
    $r = Invoke-NetCheck @('huggingface.co', 'modelscope.cn')
    (-not $r.Ok) -and (Get-FailText $r) -match 'huggingface\.co' -and (Get-FailText $r) -match 'modelscope\.cn'
}
Test-Case 'Every setup lists the two model sites, Hugging Face first' {
    @($recipes | Where-Object { ($_.model_hosts -join ',') -ne 'huggingface.co,modelscope.cn' -or $_.hosts -contains 'huggingface.co' }).Count -eq 0
}
Test-Case 'Uninstall removes only what the installer made, keeps bin for later, and the user''s files' {
    $t = New-TempDir 'ml-remove'
    try {
        New-FakeInstall $t
        New-Item -ItemType Directory "$t\Books" | Out-Null; Set-Content "$t\Books\b.txt" 'mine'
        $left = @(Remove-InstallFiles $t)
        ($left.Count -eq 0) -and (Test-Path "$t\Books\b.txt") -and (Test-Path "$t\bin\mineru-local.cmd") -and
            -not (Test-Path "$t\venv") -and -not (Test-Path "$t\app") -and -not (Test-Path "$t\state.json")
    } finally { cmd /c rmdir /s /q "`"$t`"" }
}
Test-Case 'Uninstall that hits a locked file keeps state.json so it can run again' {
    $t = New-TempDir 'ml-locked'
    $h = $null
    try {
        New-FakeInstall $t
        $h = [IO.File]::Open("$t\venv\Lib\a.py", 'Open', 'Read', 'None')
        $left = @(Remove-InstallFiles $t)
        ($left -contains 'venv') -and (Test-Path "$t\state.json")
    } finally { if ($h) { $h.Close() }; cmd /c rmdir /s /q "`"$t`"" }
}
Test-Case 'Uninstall does not follow a junction out of the folder' {
    $t = New-TempDir 'ml-junction'; $outside = New-TempDir 'ml-outside'
    try {
        New-FakeInstall $t
        Set-Content "$outside\keep.txt" 'shared models'
        cmd /c mklink /J "`"$t\data\models`"" "`"$outside`"" | Out-Null
        Remove-InstallFiles $t | Out-Null
        Test-Path "$outside\keep.txt"
    } finally { cmd /c rmdir /s /q "`"$t`""; cmd /c rmdir /s /q "`"$outside`"" }
}
Test-Case 'Editing the user PATH keeps %VARIABLE% entries unexpanded' {
    $key = 'HKCU:\Software\mineru-local-test'
    try {
        New-Item $key -Force | Out-Null
        New-ItemProperty $key -Name Path -PropertyType ExpandString -Value '%USERPROFILE%\tools' | Out-Null
        Set-UserPath 'C:\My Tools\mineru\bin' $true $key
        $raw = (Get-Item $key).GetValue('Path', '', 'DoNotExpandEnvironmentNames')
        $raw -eq '%USERPROFILE%\tools;C:\My Tools\mineru\bin'
    } finally { Remove-Item $key -Recurse -Force }
}
Test-Case 'A drive root or a path with [ ] is refused as the install folder' {
    $f = New-Facts @(New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6)
    (-not (Invoke-Check $f '' 'E:\').Ok) -and (-not (Invoke-Check $f '' 'C:\mineru[2]').Ok)
}
Test-Case 'A trailing backslash or quotes on the folder are dropped, a drive root is kept' {
    ((ConvertTo-InstallDir '"C:\My Tools\mineru\" ') -eq 'C:\My Tools\mineru') -and ((ConvertTo-InstallDir 'E:\') -eq 'E:\')
}
Test-Case 'Python is installed without touching the registry or ~\.local\bin' {
    $line = (Get-Content "$PSScriptRoot\..\install.ps1" | Where-Object { $_ -match "@\('python', 'install'" })
    ($line -match "'--no-registry'") -and ($line -match "'--no-bin'")
}
Test-Case 'Uninstall removes the Start Menu shortcut only when it opens this install' {
    $t = Join-Path ([IO.Path]::GetTempPath()) "ml-lnk-$PID"
    New-Item -ItemType Directory -Force $t | Out-Null
    try {
        $lnk = Join-Path $t 'MinerU Local.lnk'
        $s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
        $s.TargetPath = 'C:\other install\venv\Scripts\pythonw.exe'; $s.Save()
        Remove-OwnShortcut 'C:\mine' $lnk
        $kept = Test-Path $lnk
        Remove-OwnShortcut 'C:\other install' $lnk
        $kept -and -not (Test-Path $lnk)
    } finally { Remove-Item -Recurse -Force $t }
}
Test-Case 'The CUDA device index is kept for NVIDIA setups only' {
    $nv = New-Nv 'NVIDIA GeForce RTX 3070' 8.0 8.6 '13.0' 1
    $byId = @{}; foreach ($x in $recipes) { $byId[$x.id] = $x }
    ((Get-CudaIndex $byId['windows-nvidia'] $nv) -eq 1) -and ($null -eq (Get-CudaIndex $byId['windows-gpu'] $nv))
}
Test-Case 'Get-Recipes returns only Windows setups (ignores macOS recipes)' {
    @($recipes | Where-Object { $_.platform.os -ne 'windows' }).Count -eq 0 -and $recipes.Count -ge 3
}
Test-Case 'Get-InstallerVersion and Get-UpdateAction handle up-to-date, -Check, -Force and partial' {
    $v = Get-InstallerVersion (Get-Content -Raw -Encoding UTF8 "$PSScriptRoot\..\install.ps1")
    ($v -eq $AppVersion) -and
        ((Get-UpdateAction '0.3.0' '0.3.0' 'install' $false $false) -eq 'up_to_date') -and
        ((Get-UpdateAction '0.3.0' '0.3.0' 'install' $false $true) -eq 'up_to_date') -and
        ((Get-UpdateAction '0.3.0' '0.3.0' 'install' $true $false) -eq 'run') -and
        ((Get-UpdateAction '0.3.0' '0.4.0' 'install' $false $true) -eq 'check_available') -and
        ((Get-UpdateAction '0.3.0' '0.4.0' 'install' $false $false) -eq 'run') -and
        ((Get-UpdateAction '0.3.0' '0.3.0' 'partial' $false $false) -eq 'run')
}

if ($script:failed) { Write-Host "$script:failed test(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'All install.ps1 tests passed'
