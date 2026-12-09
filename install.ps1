<#
.SYNOPSIS
    Installs MinerU with the MinerU2.5-Pro document model, set up for this PC's GPU.

.DESCRIPTION
    Checks this PC first. If it can't run the model on a GPU, it explains why and stops
    before downloading anything large. Otherwise it picks the setup that fits the GPU,
    installs everything into one folder, downloads the models and runs a short test.

    https://github.com/faridbnv/mineru-local

.EXAMPLE
    powershell -ExecutionPolicy ByPass -c "irm https://github.com/faridbnv/mineru-local/releases/latest/download/install.ps1 | iex"

.EXAMPLE
    & ([scriptblock]::Create((irm https://github.com/faridbnv/mineru-local/releases/latest/download/install.ps1))) -Dir D:\mineru-local
#>
[CmdletBinding()]
param(
    # Install folder. Default: $env:MINERU_LOCAL_DIR, else %LOCALAPPDATA%\Programs\mineru-local.
    [string]$Dir = '',
    # Only check this PC and show which setup it would get. Downloads nothing.
    [switch]$CheckOnly,
    # Use this setup instead of the automatic choice (see the recipes folder).
    [string]$Recipe = '',
    # Don't ask for confirmation.
    [switch]$Yes,
    # Don't add a Start Menu shortcut.
    [switch]$NoShortcut,
    # Don't add the folder's bin to your PATH.
    [switch]$NoPath,
    # Install from a local copy of the repository (folder or zip) instead of the GitHub release.
    [string]$Source = '',
    # Update an existing install to the latest release.
    [switch]$Update,
    # Alias for -Update.
    [switch]$Upgrade,
    # With -Update: only check whether a newer release is available.
    [switch]$Check,
    # With -Update: reinstall even if already on the latest release.
    [switch]$Force,
    # Remove an existing install: the folder, its PATH entry and its shortcut.
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'  # the PowerShell 5.1 progress bar makes downloads many times slower

$AppVersion = '0.0.0-dev'   # stamped by tools/build-release.ps1
$AppSha256 = ''             # stamped: SHA256 of mineru-local-app.zip
$Repo = 'faridbnv/mineru-local'
$UvVersion = '0.13.8'
$UvSha256 = '529e78a9cec6cd7e3e014f7ecd8bda0c113969d4ed0f2efeedb85c30943325b8'
$DeepestFile = 153          # longest path below the venv folder, measured on a real install
$VendorNames = @{ nvidia = 'NVIDIA'; amd = 'AMD'; intel = 'Intel' }

# ---------------------------------------------------------------- recipes

function Get-Recipes([string]$Path) {
    @(Get-ChildItem -Path $Path -Filter '*.json' | ForEach-Object {
        Get-Content -Raw -Encoding UTF8 $_.FullName | ConvertFrom-Json
    } | Where-Object { $_.platform.os -eq 'windows' } | Sort-Object order)
}

# Memory is sold in multiples of 8 GB but reported a little lower, so the minimums sit just
# below 8/16 GB. Show them the way people know their hardware.
function Get-SoldGB([double]$GiB) { [int]([math]::Ceiling($GiB / 8) * 8) }

function Get-Prop($Object, [string]$Name) {
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { $p.Value } else { $null }
}

# ---------------------------------------------------------------- hardware facts

function Invoke-Quiet([string]$Exe, [string[]]$Arguments) {
    # Windows PowerShell turns native stderr into terminating errors under 'Stop'.
    $ErrorActionPreference = 'Continue'
    $out = & $Exe @Arguments 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    @($out)
}

function ConvertFrom-NvidiaSmi([string[]]$Csv, [string]$Header) {
    $cuda = $null
    # Older drivers print "CUDA Version: 12.8", newer ones "CUDA UMD Version: 13.5".
    if ($Header -match 'CUDA (?:UMD )?Version:\s*([0-9.]+)') { $cuda = $Matches[1] }
    # The leading comma keeps a one-GPU result a list; PowerShell would unwrap it otherwise.
    , @(foreach ($line in $Csv) {
        $f = $line -split '\s*,\s*'
        if ($f.Count -lt 5) { continue }
        @{
            Index = [int]$f[0]; Name = $f[1].Trim(); Vendor = 'nvidia'
            VramGiB = [math]::Round([double]$f[2] / 1024, 1)
            FreeVramGiB = [math]::Round([double]$f[3] / 1024, 1)
            ComputeCap = [double]$f[4]; DriverCuda = $cuda
        }
    })
}

function Get-RegistryVramGiB([string]$Name) {
    # Win32_VideoController.AdapterRAM stops at 4 GB; the driver's registry entry has the real size.
    try {
        $class = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
        foreach ($key in Get-ChildItem $class -ErrorAction SilentlyContinue) {
            $p = Get-ItemProperty $key.PSPath -ErrorAction SilentlyContinue
            if ($p -and (Get-Prop $p 'DriverDesc') -eq $Name) {
                $size = Get-Prop $p 'HardwareInformation.qwMemorySize'
                if ($size) { return [math]::Round([double]$size / 1GB, 1) }
            }
        }
    } catch { }
    $null
}

function Get-HardwareFacts {
    $os = Get-CimInstance Win32_OperatingSystem
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $arch = switch ($cpu.Architecture) { 9 { 'x64' } 12 { 'arm64' } default { "other ($($cpu.Architecture))" } }
    $battery = @(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)
    $longPaths = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -Name LongPathsEnabled -ErrorAction SilentlyContinue
    $sys32 = Join-Path $env:SystemRoot 'System32'

    $nvidia = @()
    $smi = (Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if (-not $smi) {
        $old = Join-Path $env:ProgramFiles 'NVIDIA Corporation\NVSMI\nvidia-smi.exe'
        if (Test-Path $old) { $smi = $old }
    }
    if ($smi) {
        $csv = Invoke-Quiet $smi @('--query-gpu=index,name,memory.total,memory.free,compute_cap', '--format=csv,noheader,nounits')
        $header = Invoke-Quiet $smi @()
        if ($csv -and $header) { $nvidia = ConvertFrom-NvidiaSmi $csv ($header -join "`n") }
    }

    $gpus = @()
    foreach ($vc in Get-CimInstance Win32_VideoController) {
        $vendor = $null
        if ($vc.PNPDeviceID -match 'VEN_([0-9A-Fa-f]{4})') {
            $vendor = @{ '10DE' = 'nvidia'; '1002' = 'amd'; '8086' = 'intel' }[$Matches[1].ToUpper()]
        }
        if (-not $vendor) { continue }  # virtual, remote-desktop and basic display adapters
        if ($vendor -eq 'nvidia') {
            if ($nvidia.Count -eq 0) { $gpus += @{ Name = $vc.Name; Vendor = 'nvidia'; NoSmi = $true } }
            continue
        }
        $gpus += @{ Name = $vc.Name; Vendor = $vendor; VramGiB = (Get-RegistryVramGiB $vc.Name) }
    }

    @{
        WindowsBuild = [int]$os.BuildNumber
        WindowsCaption = ($os.Caption -replace '^Microsoft\s+', '')
        Arch = $arch
        RamGiB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
        OnBattery = @($battery | Where-Object { $_.BatteryStatus -in 1, 4, 5 }).Count -gt 0
        LongPaths = ($longPaths -and $longPaths.LongPathsEnabled -eq 1)
        Vulkan = Test-Path (Join-Path $sys32 'vulkan-1.dll')
        VcRuntime = (Test-Path (Join-Path $sys32 'msvcp140.dll')) -and (Test-Path (Join-Path $sys32 'vcruntime140_1.dll'))
        Gpus = @($gpus + $nvidia)
    }
}

# ---------------------------------------------------------------- checks

# Why this GPU can't use this recipe, or $null if it can. Only hardware facts: things the user
# can fix (driver, Vulkan, disk) never move a PC to a different recipe.
function Get-MismatchReason($RecipeObj, $Gpu, $Facts) {
    $q = $RecipeObj.requires
    if (@($q.gpu_vendor) -notcontains $Gpu.Vendor) {
        $names = @($q.gpu_vendor | ForEach-Object { $VendorNames[$_] })
        return "needs an $($names -join ' / ') GPU"
    }
    $cc = Get-Prop $q 'compute_capability'
    if ($cc -and @($cc) -notcontains $Gpu.ComputeCap) {
        return "needs GPU compute capability $(@($cc) -join ', '); $($Gpu.Name) is $($Gpu.ComputeCap)"
    }
    $vram = Get-Prop $q 'vram_gib'
    if ($vram -and ([double]$Gpu.VramGiB) -lt $vram) {
        return "needs $(Get-SoldGB $vram) GB of video memory; $($Gpu.Name) has $($Gpu.VramGiB) GB"
    }
    if ($Facts.RamGiB -lt $q.ram_gib) {
        return "needs $(Get-SoldGB $q.ram_gib) GB of RAM; this PC has $([math]::Round($Facts.RamGiB)) GB"
    }
    $null
}

# The best GPU for a recipe and, if none fits, the most useful reason why.
# The GPU index the CUDA variables pin; Vulkan setups pick their own device.
function Get-CudaIndex($RecipeObj, $Gpu) {
    if (Get-Prop $RecipeObj.requires 'nvidia_driver_cuda') { return $Gpu.Index }
    $null
}

function Select-Gpu($RecipeObj, $Facts) {
    $fits = @(); $reasons = @()
    foreach ($g in $Facts.Gpus) {
        $why = Get-MismatchReason $RecipeObj $g $Facts
        if ($why) { $reasons += @{ Vendor = (@($RecipeObj.requires.gpu_vendor) -contains $g.Vendor); Text = $why } }
        else { $fits += , $g }
    }
    if ($fits.Count) {
        return @{ Gpu = ($fits | Sort-Object { [double]$_.VramGiB } -Descending | Select-Object -First 1); Reason = $null }
    }
    # A reason about the right kind of GPU says more than "needs an NVIDIA GPU".
    $best = @($reasons | Sort-Object { -not $_.Vendor } | Select-Object -First 1)
    $text = if ($best.Count) { $best[0].Text } else { 'needs a GPU, and none was found' }
    @{ Gpu = $null; Reason = $text }
}

function Test-Machine {
    param(
        [hashtable]$Facts,
        [object[]]$Recipes,
        [string]$Dir,
        [double]$DiskFreeGB,
        [string]$FolderStatus = 'empty',   # empty | install | partial | foreign
        [string]$Forced = '',
        [scriptblock]$HostProbe = $null    # given hosts, returns the unreachable ones
    )
    $results = New-Object System.Collections.ArrayList
    function Add-Result([string]$Status, [string]$Title, [string[]]$Detail = @()) {
        [void]$results.Add([pscustomobject]@{ Status = $Status; Title = $Title; Detail = @($Detail) })
    }

    # Windows and processor
    $minBuild = ($Recipes | ForEach-Object { $_.requires.windows_build } | Measure-Object -Minimum).Minimum
    if ($Facts.Arch -ne 'x64') {
        Add-Result FAIL "Processor: $($Facts.Arch) (Windows on ARM)" @(
            'MinerU''s GPU engines have no builds for Windows on ARM.',
            'This PC can''t run MinerU2.5-Pro on its GPU.')
    } elseif ($Facts.WindowsBuild -lt $minBuild) {
        Add-Result FAIL "Windows: $($Facts.WindowsCaption) (build $($Facts.WindowsBuild))" @(
            "Needs Windows 10 version 1809 (build $minBuild) or newer.",
            'Fix: update Windows in Settings > Windows Update, then run this installer again.')
    } else {
        Add-Result OK "Windows: $($Facts.WindowsCaption), 64-bit (build $($Facts.WindowsBuild))"
    }

    # Memory
    $minRam = ($Recipes | ForEach-Object { $_.requires.ram_gib } | Measure-Object -Minimum).Minimum
    $ramShown = [math]::Round($Facts.RamGiB)
    if ($Facts.RamGiB -lt $minRam) {
        Add-Result FAIL "Memory: $ramShown GB RAM, needs at least $(Get-SoldGB $minRam) GB" @(
            'MinerU holds the page images, the layout models and the reading model in memory',
            'at the same time. With less RAM it can''t load them.',
            'There is no setting that works around this on this PC.')
    } else {
        Add-Result OK "Memory: $ramShown GB RAM"
    }

    # GPU and recipe
    $chosen = $null; $gpu = $null; $skipped = @()
    $noSmi = @($Facts.Gpus | Where-Object { $_.NoSmi })
    if ($noSmi.Count) {
        Add-Result FAIL "NVIDIA driver: not found for $($noSmi[0].Name)" @(
            'Windows sees the NVIDIA GPU, but the NVIDIA driver tools (nvidia-smi) are missing,',
            'so the GPU can''t be checked or used.',
            'Fix: install the latest driver from https://www.nvidia.com/Download/index.aspx,',
            'restart Windows, and run this installer again.')
    } elseif ($Forced) {
        $chosen = $Recipes | Where-Object { $_.id -eq $Forced } | Select-Object -First 1
        if (-not $chosen) {
            Add-Result FAIL "Setup '$Forced' doesn't exist" @("Available setups: $(($Recipes | ForEach-Object { $_.id }) -join ', ').")
        } else {
            $pick = Select-Gpu $chosen $Facts
            if ($pick.Gpu) { $gpu = $pick.Gpu }
            else {
                Add-Result FAIL "Setup ${Forced}: this PC doesn't meet its requirements" @("It $($pick.Reason).")
                $chosen = $null
            }
        }
    } else {
        foreach ($r in $Recipes) {
            $pick = Select-Gpu $r $Facts
            if ($pick.Gpu) { $chosen = $r; $gpu = $pick.Gpu; break }
            $skipped += [pscustomobject]@{ Id = $r.id; Reason = $pick.Reason }
        }
        if (-not $chosen) {
            $found = if ($Facts.Gpus.Count) { ($Facts.Gpus | ForEach-Object { $_.Name }) -join ', ' } else { 'none' }
            $detail = @("GPUs found: $found.", 'MinerU2.5-Pro needs one of these setups:')
            $detail += @($skipped | ForEach-Object { "  - $($_.Id): it $($_.Reason)" })
            $detail += 'This PC can''t run the model on a GPU.'
            Add-Result FAIL 'GPU: none that can run MinerU2.5-Pro' $detail
        }
    }

    if ($chosen) {
        $q = $chosen.requires
        $label = $gpu.Name
        if ($gpu.VramGiB) { $label += ", $($gpu.VramGiB) GB" }
        if ($gpu.ComputeCap) { $label += ", compute capability $($gpu.ComputeCap)" }
        Add-Result OK "GPU: $label"

        $needCuda = Get-Prop $q 'nvidia_driver_cuda'
        if ($needCuda) {
            if (-not $gpu.DriverCuda -or [version]$gpu.DriverCuda -lt [version]$needCuda) {
                Add-Result FAIL "NVIDIA driver: supports CUDA $($gpu.DriverCuda), needs $needCuda or newer" @(
                    'This setup''s PyTorch build needs a newer driver.',
                    'Fix: install the latest driver from https://www.nvidia.com/Download/index.aspx,',
                    'restart Windows, and run this installer again.')
            } else {
                Add-Result OK "NVIDIA driver: supports CUDA $($gpu.DriverCuda) (needs $needCuda or newer)"
            }
            if ($null -ne $gpu.FreeVramGiB -and $gpu.FreeVramGiB -lt 6) {
                Add-Result WARN "Free video memory: $($gpu.FreeVramGiB) GB right now" @(
                    'Other programs are using the GPU. Close games, video apps and other AI tools before running jobs.')
            }
        }
        if ((Get-Prop $q 'vulkan') -and -not $Facts.Vulkan) {
            Add-Result FAIL 'Vulkan: not found' @(
                'This setup runs the model through Vulkan, which comes with the GPU driver.',
                'Fix: install the current driver from your GPU maker (amd.com/support, intel.com/support',
                'or nvidia.com/drivers), restart Windows, and run this installer again.')
        }

        $drive = [IO.Path]::GetPathRoot($Dir)
        $line = "Disk: $([math]::Floor($DiskFreeGB)) GB free on $drive (needs $($q.disk_gb) GB)"
        if ($DiskFreeGB -lt $q.disk_gb) {
            Add-Result FAIL $line @('Fix: free up space, or install on another drive, for example -Dir D:\mineru-local.')
        } else {
            Add-Result OK $line
        }
    }

    # Install folder
    if ($Dir.StartsWith('\\')) {
        Add-Result FAIL "Install folder: $Dir is a network folder" @(
            'MinerU loads large model files and native libraries from this folder; that needs a local disk.',
            'Fix: choose a folder on a local drive, for example -Dir C:\mineru-local.')
    } elseif ($Dir -match '[^\x00-\x7F]') {
        Add-Result FAIL 'Install folder: the path has non-ASCII characters' @(
            "  $Dir",
            'Some of MinerU''s native libraries can''t open files in such folders. This is common',
            'when the Windows user name has accents or non-Latin letters.',
            'Fix: choose a plain folder, for example -Dir C:\mineru-local.')
    } elseif ($Dir -match '[\[\]]') {
        Add-Result FAIL 'Install folder: the path has [ or ]' @(
            "  $Dir",
            'PowerShell reads [ ] in a path as a wildcard, which could make it act on another folder.',
            'Fix: choose a plain folder, for example -Dir C:\mineru-local.')
    } elseif ($Dir.TrimEnd('\') -eq ([IO.Path]::GetPathRoot($Dir)).TrimEnd('\')) {
        Add-Result FAIL "Install folder: $Dir is a whole drive" @(
            'Uninstall removes the install folder, so it must be a folder of its own.',
            "Fix: choose a folder on that drive, for example -Dir $($Dir.TrimEnd('\'))\mineru-local.")
    } elseif (-not $Facts.LongPaths -and $Dir.Length -gt 100) {
        Add-Result FAIL "Install folder: the path is $($Dir.Length) characters long" @(
            "Some installed files sit $DeepestFile characters deep inside it, and Windows long paths are off,",
            'so they would pass the 260-character limit.',
            'Fix: choose a shorter folder (for example -Dir C:\mineru-local), or turn on long paths',
            'in an administrator PowerShell:',
            '  Set-ItemProperty HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem LongPathsEnabled 1')
    } elseif ($FolderStatus -eq 'foreign') {
        Add-Result FAIL "Install folder: $Dir is not empty" @(
            'It holds files that are not a mineru-local install. Nothing of yours will be overwritten.',
            'Fix: choose an empty or new folder with -Dir.')
    } elseif ($FolderStatus -eq 'partial') {
        Add-Result OK "Install folder: $Dir (unfinished install, will continue)"
    } elseif ($FolderStatus -eq 'install') {
        Add-Result OK "Install folder: $Dir (existing install, will be updated)"
    } else {
        Add-Result OK "Install folder: $Dir"
    }

    if (-not $Facts.VcRuntime) {
        Add-Result FAIL 'Visual C++ runtime: missing' @(
            'PyTorch and ONNX Runtime need the Microsoft Visual C++ 2015-2022 runtime.',
            'Fix: install https://aka.ms/vs/17/release/vc_redist.x64.exe, then run this installer again.')
    }

    $modelSource = $null
    if ($chosen -and $HostProbe) {
        foreach ($h in @(& $HostProbe $chosen.hosts)) {
            Add-Result FAIL "Network: can't reach $h" @(
                'The installer downloads from this site over HTTPS.',
                'Fix: check the internet connection; on a work network, a proxy or firewall may block it.')
        }
        # The models: from Hugging Face, else from ModelScope, the second official source MinerU supports.
        $down = @(& $HostProbe @($chosen.model_hosts))
        $up = @($chosen.model_hosts | Where-Object { $_ -notin $down })
        if (-not $up) {
            Add-Result FAIL "Network: can't reach $($chosen.model_hosts -join ' or ')" @(
                'The models come from Hugging Face, or from ModelScope when Hugging Face is blocked.',
                'Fix: check the internet connection; on a work network, ask IT to allow one of these sites.')
        } else {
            $modelSource = @{ 'huggingface.co' = 'huggingface'; 'modelscope.cn' = 'modelscope' }[$up[0]]
            if ($up[0] -ne $chosen.model_hosts[0]) {
                Add-Result WARN "Models: can't reach $($chosen.model_hosts[0]); they will come from ModelScope ($($up[0]))" @(
                    'ModelScope is the second official source for MinerU''s models: the same files.')
            }
        }
    }

    if ($Facts.OnBattery) {
        Add-Result WARN 'Power: running on battery' @('Plug in the charger before long jobs: laptop GPUs slow down a lot on battery.')
    }

    [pscustomobject]@{
        Ok = -not ($results | Where-Object { $_.Status -eq 'FAIL' })
        Results = @($results)
        Recipe = $chosen
        Gpu = $gpu
        ModelSource = $modelSource
        Skipped = @($skipped)
    }
}

function Write-CheckReport($Report) {
    Write-Host ''
    Write-Host 'Checking this PC'
    $colors = @{ OK = 'Green'; WARN = 'Yellow'; FAIL = 'Red' }
    foreach ($r in $Report.Results) {
        Write-Host ('  [{0,-4}] ' -f $r.Status) -ForegroundColor $colors[$r.Status] -NoNewline
        Write-Host $r.Title
        foreach ($line in $r.Detail) { Write-Host "         $line" }
    }
    Write-Host ''
    if ($Report.Recipe) {
        Write-Host "Setup for this PC: $($Report.Recipe.id)" -ForegroundColor Cyan
        Write-Host "  $($Report.Recipe.title)"
        Write-Host "  $($Report.Recipe.summary)"
        foreach ($s in $Report.Skipped) { Write-Host "  (Not $($s.Id): it $($s.Reason).)" -ForegroundColor DarkGray }
        Write-Host ''
    }
    if (-not $Report.Ok) {
        $n = @($Report.Results | Where-Object { $_.Status -eq 'FAIL' }).Count
        Write-Host "This PC can't run MinerU2.5-Pro with this installer yet ($n problem(s) above). Nothing was installed." -ForegroundColor Red
    }
}

# ---------------------------------------------------------------- install helpers

function Write-Step([string]$Text) { Write-Host "  $Text" -ForegroundColor Cyan }

function Get-FolderStatus([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return 'empty' }
    # Ours only with our own state.json; another tool may have a file of that name.
    $s = $null
    try { $s = Read-State $Path } catch { }
    if ($s -and (Get-Prop $s 'tool') -eq 'mineru-local' -and (Get-Prop $s 'recipe') -and (Get-Prop $s 'app_version')) {
        if (-not $s.complete) { return 'partial' }
        return 'install'
    }
    if (@(Get-ChildItem -Force -LiteralPath $Path).Count -eq 0) { return 'empty' }
    'foreign'
}

function Get-DiskFreeGB([string]$Path) {
    try { [IO.DriveInfo]::new([IO.Path]::GetPathRoot($Path)).AvailableFreeSpace / 1GB } catch { 0 }
}

function Test-Hosts([string[]]$Hosts) {
    foreach ($h in $Hosts) {
        try { Invoke-WebRequest "https://$h" -Method Head -UseBasicParsing -TimeoutSec 15 | Out-Null }
        catch { if (-not $_.Exception.Response) { $h } }  # an HTTP error status still means it's reachable
    }
}

function Get-FileSha256([string]$Path) { (Get-FileHash -Algorithm SHA256 $Path).Hash.ToLower() }

function Save-Download([string]$Url, [string]$OutFile, [string]$Sha256) {
    Invoke-WebRequest $Url -OutFile $OutFile -UseBasicParsing
    if ($Sha256 -and (Get-FileSha256 $OutFile) -ne $Sha256.ToLower()) {
        Remove-Item $OutFile -Force
        throw "The download of $Url doesn't match its published checksum. Try again later; if it repeats, report it at https://github.com/$Repo/issues"
    }
}

# The release's app files (installer, recipes, Python core) as a folder.
function Get-AppFiles([string]$From, [string]$Temp) {
    if (-not $From -and $PSScriptRoot -and (Test-Path (Join-Path $PSScriptRoot 'recipes'))) { $From = $PSScriptRoot }
    if (-not $From) {
        if (-not $AppSha256) { throw 'This copy of install.ps1 is not from a release. Run it from a checkout, or pass -Source <folder>.' }
        $From = Join-Path $Temp 'mineru-local-app.zip'
        Save-Download "https://github.com/$Repo/releases/download/v$AppVersion/mineru-local-app.zip" $From $AppSha256
    }
    if ((Get-Item $From).PSIsContainer) { return (Resolve-Path $From).Path }
    $out = Join-Path $Temp 'app'
    Expand-Archive $From $out -Force
    $out
}

# Runs a program, sends its output to the log, and throws with the log's last lines if it fails.
function Invoke-Logged([string]$Exe, [string[]]$Arguments, [string]$Log) {
    $ErrorActionPreference = 'Continue'
    Add-Content -Encoding UTF8 $Log "> $Exe $($Arguments -join ' ')"
    & $Exe @Arguments 2>&1 | ForEach-Object { "$_" } | Add-Content -Encoding UTF8 $Log
    if ($LASTEXITCODE -ne 0) {
        $tail = (Get-Content $Log -Tail 15) -join "`n"
        throw "$([IO.Path]::GetFileName($Exe)) failed (exit code $LASTEXITCODE). Last lines of $Log`n$tail"
    }
}

function Read-State([string]$Root) {
    $f = Join-Path $Root 'state.json'
    if (Test-Path $f) { Get-Content -Raw -Encoding UTF8 $f | ConvertFrom-Json } else { $null }
}

function Write-State([string]$Root, $State) {
    # UTF-8 without BOM: Windows PowerShell's -Encoding UTF8 writes a BOM that Python's json rejects.
    [IO.File]::WriteAllText((Join-Path $Root 'state.json'), ($State | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
}

function Get-RunningFrom([string]$Root) {
    @(Get-Process | Where-Object { $_.Path -and $_.Path.StartsWith($Root + '\', [StringComparison]::OrdinalIgnoreCase) })
}

function Set-UserPath([string]$BinDir, [bool]$Add, [string]$Key = 'HKCU:\Environment') {
    # The raw value: the expanded one would turn entries like %USERPROFILE%\x into fixed paths.
    $current = (Get-Item $Key).GetValue('Path', '', 'DoNotExpandEnvironmentNames')
    $parts = @($current -split ';' | Where-Object { $_ -and $_.TrimEnd('\') -ne $BinDir.TrimEnd('\') })
    if ($Add) { $parts += $BinDir }
    $value = $parts -join ';'
    if ($value -eq $current) { return }
    Set-ItemProperty $Key -Name Path -Value $value -Type ExpandString
    # Tell Explorer and new terminals that the environment changed (a no-op SetEnvironmentVariable does that).
    [Environment]::SetEnvironmentVariable('MINERU_LOCAL_REFRESH', '1', 'User')
    [Environment]::SetEnvironmentVariable('MINERU_LOCAL_REFRESH', $null, 'User')
}

function Get-ShortcutPath { Join-Path ([Environment]::GetFolderPath('Programs')) 'MinerU Local.lnk' }

function New-UiShortcut([string]$Root) {
    $s = (New-Object -ComObject WScript.Shell).CreateShortcut((Get-ShortcutPath))
    $s.TargetPath = Join-Path $Root 'venv\Scripts\pythonw.exe'
    $s.Arguments = '"' + (Join-Path $Root 'app\mineru_local\ui.pyw') + '"'
    $s.WorkingDirectory = $Root
    $s.Description = 'MinerU: turn PDFs and documents into Markdown on your GPU'
    $icon = Join-Path $Root 'app\mineru_local\assets\mineru-local.ico'
    if (Test-Path -LiteralPath $icon) { $s.IconLocation = "$icon,0" }
    $s.Save()
}

# Another install may own the shortcut now; leave it alone then.
function Remove-OwnShortcut([string]$Root, [string]$Path = (Get-ShortcutPath)) {
    if (-not (Test-Path $Path)) { return }
    $target = (New-Object -ComObject WScript.Shell).CreateShortcut($Path).TargetPath
    if ($target.StartsWith($Root.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { Remove-Item -Force $Path }
}

# ---------------------------------------------------------------- main

function Resolve-InstallDir {
    $d = $Dir
    if (-not $d) { $d = $env:MINERU_LOCAL_DIR }
    if (-not $d) { $d = Join-Path $env:LOCALAPPDATA 'Programs\mineru-local' }
    ConvertTo-InstallDir $d
}

# What a rerun or upgrade uses: the options given now, else those saved at install.
function Get-Choices($Saved, [string]$Recipe, [bool]$NoPath, [bool]$NoShortcut) {
    @{
        Recipe     = $(if ($Recipe) { $Recipe } elseif ($Saved) { [string](Get-Prop $Saved 'forced_recipe') } else { '' })
        NoPath     = $NoPath -or ($Saved -and [bool](Get-Prop $Saved 'no_path'))
        NoShortcut = $NoShortcut -or ($Saved -and [bool](Get-Prop $Saved 'no_shortcut'))
    }
}

function Get-SummaryTitle([string]$Status, $Old, [string]$RecipeId) {
    if ($Status -ne 'install' -or -not $Old) { return 'Ready to install' }
    if ($Old.recipe -ne $RecipeId) { return "Ready to update: the setup changes from $($Old.recipe) to $RecipeId (its packages are installed again)" }
    if ($Old.app_version -ne $AppVersion) { return "Ready to update from $($Old.app_version) to $AppVersion" }
    "MinerU is already installed here ($AppVersion, $RecipeId). Continuing repairs it and keeps what is already right."
}

# False for a missing uv.exe, another version, or one cut short by an interrupted copy.
function Test-UvReady([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    try { [bool]((& $Path --version) -match [regex]::Escape($UvVersion)) } catch { $false }
}

# Full path without quotes or a trailing backslash (a drive root keeps its own).
function ConvertTo-InstallDir([string]$Path) {
    $full = [IO.Path]::GetFullPath($Path.Trim().Trim('"'))
    if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }
    $full
}

# Deletes what the installer made, except bin (see Invoke-Uninstall), and returns what it couldn't.
# state.json goes last, so an uninstall that hits a locked file can run again.
function Remove-InstallFiles([string]$Root) {
    $left = @()
    foreach ($name in 'venv', 'python', 'app', 'data', 'cache', 'logs') {
        $p = Join-Path $Root $name
        if (-not (Test-Path -LiteralPath $p)) { continue }
        # rmdir removes a junction, not what it points to; Windows PowerShell's Remove-Item follows it.
        cmd /c "rmdir /s /q `"$p`" 2>nul"
        if (Test-Path -LiteralPath $p) { $left += $name }
    }
    if (-not $left) { Remove-Item -LiteralPath (Join-Path $Root 'state.json') -Force -ErrorAction SilentlyContinue }
    $left
}

function Invoke-Uninstall([string]$Root) {
    if ((Get-FolderStatus $Root) -notin 'install', 'partial') { Write-Host "No mineru-local install found in $Root." -ForegroundColor Red; return 2 }
    $running = Get-RunningFrom $Root
    if ($running.Count) {
        Write-Host "MinerU is still running from this folder ($($running[0].ProcessName), process $($running[0].Id))." -ForegroundColor Red
        Write-Host 'Close the MinerU window and any running jobs, then try again.'
        return 1
    }
    $gb = [math]::Round(((Get-ChildItem -Recurse -Force -File -LiteralPath $Root -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum) / 1GB, 1)
    Write-Host "This removes $Root ($gb GB, models included), its PATH entry and its Start Menu shortcut."
    if (-not $Yes) {
        if ((Read-Host 'Type Y to uninstall') -notmatch '^[Yy]') { Write-Host 'Nothing was removed.'; return 3 }
    }
    Set-Location $env:TEMP  # can't delete the folder we stand in
    $left = @(Remove-InstallFiles $Root)
    if ($left.Count) {
        Write-Host "These folders in $Root are in use and were not removed: $($left -join ', ')." -ForegroundColor Red
        Write-Host 'Close any window, terminal or program using them (antivirus scans can too), then run the uninstall again.'
        return 1
    }
    Set-UserPath (Join-Path $Root 'bin') $false
    Remove-OwnShortcut $Root
    # bin\mineru-local.cmd may be the batch file that started us; cmd.exe still reads it when we
    # return, so bin goes a few seconds later, then the folder if nothing of the user's is left in it.
    Start-Process cmd.exe -WindowStyle Hidden -ArgumentList '/c', "ping -n 5 127.0.0.1 >nul & rmdir /s /q `"$Root\bin`" & rmdir `"$Root`""
    Write-Host 'mineru-local was removed.' -ForegroundColor Green
    $kept = @(Get-ChildItem -Force -LiteralPath $Root | Where-Object { $_.Name -ne 'bin' })
    if ($kept.Count) { Write-Host "Other files in $Root were kept: $(($kept | Select-Object -First 5).Name -join ', ')" }
    0
}

function Get-InstallerVersion([string]$Text) {
    if ($Text -match '(?m)^\$AppVersion = ''([^'']*)''') { return $Matches[1] }
    ''
}

function Get-UpdateAction([string]$InstalledVer, [string]$LatestVer, [string]$Status, [bool]$ForceUpdate, [bool]$CheckOnly) {
    if ($Status -eq 'install' -and $LatestVer -and $InstalledVer -eq $LatestVer -and -not $ForceUpdate) { return 'up_to_date' }
    if ($CheckOnly) { return 'check_available' }
    'run'
}

function Invoke-Main {
    $root = Resolve-InstallDir
    Write-Host ''
    Write-Host "MinerU Local installer $AppVersion" -ForegroundColor Cyan
    Write-Host 'Sets up MinerU 4.3.0 with the MinerU2.5-Pro document model on your GPU.'

    if ($Uninstall) { return Invoke-Uninstall $root }
    $saved = if ((Get-FolderStatus $root) -in 'install', 'partial') { Read-State $root } else { $null }
    $choice = Get-Choices $saved $Recipe $NoPath $NoShortcut
    $Recipe = $choice.Recipe; $NoPath = $choice.NoPath; $NoShortcut = $choice.NoShortcut
    if ($Update -or $Upgrade) {
        $st = Get-FolderStatus $root
        if ($st -notin 'install', 'partial') { Write-Host "No mineru-local install found in $root." -ForegroundColor Red; return 2 }
        $installedVer = if ($saved) { [string]$saved.app_version } else { '' }
        Write-Host ''
        Write-Host 'Checking the latest release...'
        # Run the latest release's installer on this folder, in its own process so its exit code comes back.
        $latest = Join-Path ([IO.Path]::GetTempPath()) "mineru-local-latest-install-$PID.ps1"
        try { Invoke-WebRequest "https://github.com/$Repo/releases/latest/download/install.ps1" -OutFile $latest -UseBasicParsing }
        catch {
            Write-Host "Couldn't download the latest installer: $($_.Exception.Message)" -ForegroundColor Red
            Write-Host 'Check the internet connection and try again. Nothing was changed.'
            return 1
        }
        try {
            $latestVer = Get-InstallerVersion (Get-Content -Raw -Encoding UTF8 $latest)
            $action = Get-UpdateAction $installedVer $latestVer $st ([bool]$Force) ([bool]$Check)
            if ($action -eq 'up_to_date') {
                Write-Host "mineru-local is already up to date ($installedVer)." -ForegroundColor Green
                if (-not $Check) { Write-Host "Run 'mineru-local update -Force' to repair or reinstall." }
                return 0
            }
            if ($action -eq 'check_available') {
                if ($st -eq 'partial') {
                    Write-Host "Install in $root is unfinished ($installedVer). Latest release is $latestVer." -ForegroundColor Yellow
                    Write-Host "Run 'mineru-local update' to finish and update it."
                } else {
                    Write-Host "Update available: $installedVer -> $latestVer" -ForegroundColor Cyan
                    Write-Host "Run 'mineru-local update' to install it (your models and settings are kept)."
                }
                return 0
            }
            if ($installedVer -eq $latestVer) {
                Write-Host "Reinstalling mineru-local $latestVer..." -ForegroundColor Cyan
            } else {
                Write-Host "Updating mineru-local from $installedVer to $latestVer..." -ForegroundColor Cyan
            }
            $argv = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $latest, '-Dir', $root)
            if ($Yes) { $argv += '-Yes' }
            if ($NoPath) { $argv += '-NoPath' }
            if ($NoShortcut) { $argv += '-NoShortcut' }
            & powershell.exe @argv
            return $LASTEXITCODE
        } finally {
            Remove-Item -Force $latest -ErrorAction SilentlyContinue
        }
    }

    $temp = Join-Path ([IO.Path]::GetTempPath()) ('mineru-local-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory $temp | Out-Null
    # Put back the variables set below, so the user's window (scriptblock form) is left as it was.
    $envNames = 'UV_CACHE_DIR', 'UV_PYTHON_INSTALL_DIR', 'UV_PYTHON_PREFERENCE', 'UV_NO_CONFIG', 'PYTHONPATH'
    $envSaved = @{}
    foreach ($n in $envNames) { $envSaved[$n] = [Environment]::GetEnvironmentVariable($n, 'Process') }
    try {
        $app = Get-AppFiles $Source $temp
        $recipes = Get-Recipes (Join-Path $app 'recipes')
        Write-Host ''
        Write-Host 'Looking at this PC...'
        $facts = Get-HardwareFacts

        while ($true) {
            $status = Get-FolderStatus $root
            $report = Test-Machine -Facts $facts -Recipes $recipes -Dir $root -DiskFreeGB (Get-DiskFreeGB $root) `
                -FolderStatus $status -Forced $Recipe -HostProbe ${function:Test-Hosts}
            Write-CheckReport $report
            if (-not $report.Ok) { return 2 }
            if ($CheckOnly) { Write-Host 'This PC can run this setup. (-CheckOnly: nothing was installed.)' -ForegroundColor Green; return 0 }

            $r = $report.Recipe
            $old = if ($status -in 'install', 'partial') { Read-State $root } else { $null }
            $title = Get-SummaryTitle $status $old $r.id
            $repair = $title -like 'MinerU is already installed*'
            Write-Host $title
            Write-Host "  Folder     $root"
            if (-not $repair) {
                Write-Host "  Downloads  about $($r.download_gb) GB ($($r.download_note))"
                Write-Host "  Disk use   about $($r.installed_gb) GB after install"
            }
            $also = @()
            if (-not $NoPath) { $also += "adds $root\bin to your PATH" }
            if (-not $NoShortcut) { $also += 'adds "MinerU Local" to the Start Menu' }
            if ($also) { Write-Host "  Also       $($also -join ', ')" }
            if (-not $repair) { Write-Host '  Time       15-40 minutes, mostly downloads' }
            Write-Host ''
            if ($Yes) { break }
            try { $answer = Read-Host 'Press Enter to install here, type another folder, or N to cancel' }
            catch { Write-Host 'No one to ask (non-interactive). Run again with -Yes to install without asking.'; return 3 }
            $answer = $answer.Trim().Trim('"')
            if (-not $answer) { break }
            if ($answer -match '^[Nn]$') { Write-Host 'Cancelled. Nothing was installed.'; return 3 }
            $root = ConvertTo-InstallDir $answer
        }

        $running = Get-RunningFrom $root
        if ($running.Count) {
            Write-Host "MinerU is running from $root ($($running[0].ProcessName)). Close it and any running jobs, then run the installer again." -ForegroundColor Red
            return 1
        }

        # State first (it marks the folder as ours, so a rerun continues after any later failure), then folders and app files
        New-Item -ItemType Directory -Force $root | Out-Null
        $old = Read-State $root
        $resume = $old -and -not $old.complete -and $old.recipe -eq $r.id -and $old.app_version -eq $AppVersion
        $state = [ordered]@{
            tool = 'mineru-local'; app_version = $AppVersion; recipe = $r.id; recipe_version = $r.version
            gpu_index = (Get-CudaIndex $r $report.Gpu); gpu_name = $report.Gpu.Name
            model_source = $report.ModelSource; forced_recipe = $Recipe; no_path = [bool]$NoPath; no_shortcut = [bool]$NoShortcut
            done = @(if ($resume) { $old.done }); complete = $false
            installed = (Get-Date).ToString('s')
        }
        Write-State $root $state
        foreach ($sub in 'bin', 'logs', 'cache', 'data') { New-Item -ItemType Directory -Force (Join-Path $root $sub) | Out-Null }
        $appDir = Join-Path $root 'app'
        if ((Resolve-Path $app).Path -ne $appDir) {
            if (Test-Path $appDir) { Remove-Item -Recurse -Force $appDir }
            New-Item -ItemType Directory $appDir | Out-Null
            foreach ($item in 'install.ps1', 'recipes', 'mineru_local', 'LICENSE') { Copy-Item -Recurse (Join-Path $app $item) $appDir }
            New-Item -ItemType Directory (Join-Path $appDir 'tests') | Out-Null
            Copy-Item (Join-Path $app 'tests\smoke.pdf') (Join-Path $appDir 'tests')
        }
        $log = Join-Path $root ("logs\install-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))

        Write-Host ''
        Write-Host 'Preparing'
        $uv = Join-Path $root 'bin\uv.exe'
        $env:UV_CACHE_DIR = Join-Path $root 'cache'
        $env:UV_PYTHON_INSTALL_DIR = Join-Path $root 'python'
        $env:UV_PYTHON_PREFERENCE = 'only-managed'
        $env:UV_NO_CONFIG = '1'   # ignore any uv settings of the user's own projects
        if (-not (Test-UvReady $uv)) {
            Write-Step "[1/3] Getting uv $UvVersion (the tool that downloads Python and the packages)"
            $zip = Join-Path $temp 'uv.zip'
            Save-Download "https://github.com/astral-sh/uv/releases/download/$UvVersion/uv-x86_64-pc-windows-msvc.zip" $zip $UvSha256
            Expand-Archive $zip (Join-Path $temp 'uv') -Force
            Copy-Item (Join-Path $temp 'uv\uv.exe') $uv -Force
        } else { Write-Step "[1/3] uv $UvVersion is already here" }

        Write-Step "[2/3] Getting Python $($r.python) (a private copy inside the folder; your system is not changed)"
        Invoke-Logged $uv @('python', 'install', $r.python, '--no-bin', '--no-registry') $log

        $venvPy = Join-Path $root 'venv\Scripts\python.exe'
        $cfg = Join-Path $root 'venv\pyvenv.cfg'
        if ((Test-Path $cfg) -and -not (Select-String -Quiet -SimpleMatch "version_info = $($r.python)" $cfg)) {
            Remove-Item -Recurse -Force (Join-Path $root 'venv')   # a different Python: start the environment over
        }
        if (-not (Test-Path $venvPy)) {
            Write-Step '[3/3] Creating the environment that holds MinerU'
            Invoke-Logged $uv @('venv', (Join-Path $root 'venv'), '--python', $r.python) $log
        } else { Write-Step '[3/3] The environment is already here' }

        # Hand over to the Python core: packages, checks, config, models, test, shims.
        $env:PYTHONPATH = $appDir
        $ErrorActionPreference = 'Continue'
        & $venvPy -P -m mineru_local install --log $log | Out-Host
        $code = $LASTEXITCODE
        $ErrorActionPreference = 'Stop'
        if ($code -ne 0) {
            Write-Host ''
            Write-Host 'Run the same install command again to continue from the step that failed.' -ForegroundColor Yellow
            return 1
        }

        # Windows integration, then done
        if (-not $NoPath) { Set-UserPath (Join-Path $root 'bin') $true }
        if (-not $NoShortcut) { New-UiShortcut $root }
        Remove-Item -Recurse -Force (Join-Path $root 'cache') -ErrorAction SilentlyContinue
        $state = Read-State $root
        $state.complete = $true
        Write-State $root $state

        Write-Host ''
        Write-Host 'MinerU is installed and passed its test.' -ForegroundColor Green
        Write-Host ''
        Write-Host 'What now'
        if (-not $NoShortcut) { Write-Host '  Open "MinerU Local" from the Start Menu for the window, or' }
        if (-not $NoPath) {
            Write-Host '  open a NEW terminal and run, for example:'
            Write-Host '    mineru-kit parse "C:\Books\book.pdf" -o "C:\Books\out\book.md"'
            Write-Host '    mineru-local doctor     (checks the install)'
        } else {
            Write-Host "  run $root\bin\mineru-kit.cmd parse <file> -o <output.md>"
        }
        Write-Host "  Log of this install: $log"
        return 0
    } catch {
        Write-Host ''
        Write-Host "The installer stopped: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host 'Run the same command again to continue. If it keeps failing, open an issue at'
        Write-Host "https://github.com/$Repo/issues with the message above."
        return 1
    } finally {
        Remove-Item -Recurse -Force $temp -ErrorAction SilentlyContinue
        foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $envSaved[$n], 'Process') }
    }
}

if ($env:MINERU_LOCAL_TESTING -eq '1') { return }  # tests dot-source this file for its functions

[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$exitCode = Invoke-Main
# Run as a file: report the exit code. Run through `irm | iex`: don't close the user's window.
if ($MyInvocation.MyCommand.Path) { exit $exitCode }
