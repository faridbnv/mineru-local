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
    [string]$Source = ''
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
    } | Sort-Object order)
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
        [string]$FolderStatus = 'empty',   # empty | install | foreign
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

    if ($chosen -and $HostProbe) {
        foreach ($h in @(& $HostProbe @($chosen.hosts))) {
            Add-Result FAIL "Network: can't reach $h" @(
                'The installer downloads from this site over HTTPS.',
                'Fix: check the internet connection; on a work network, a proxy or firewall may block it.')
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

if ($env:MINERU_LOCAL_TESTING -eq '1') { return }  # tests dot-source this file for its functions
