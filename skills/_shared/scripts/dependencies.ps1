Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-BuildCommand {
    param([string]$Exe, [string[]]$Arguments, [string]$Log)
    Get-Command -Name $Exe -CommandType Application -ErrorAction Stop | Out-Null
    # Windows PowerShell 5.1 can surface native stderr as a PowerShell error.
    # Build tools may write ordinary warnings to stderr; use their exit code.
    $global:LASTEXITCODE = $null
    $ErrorActionPreference = 'Continue'
    & $Exe @Arguments *> $Log
    $ErrorActionPreference = 'Stop'
    if ($null -eq $LASTEXITCODE) { throw "Command could not complete. Inspect private log: $Log" }
    if ($LASTEXITCODE -ne 0) { throw "Command failed (exit $LASTEXITCODE). Inspect private log: $Log" }
}

function Initialize-DependencyTracking {
    param([string]$Log)
    $script:dependencyLog = $Log
    $script:dependencyRecords = New-Object System.Collections.ArrayList
    Set-Content -LiteralPath $Log -Value 'Toolchain preparation (download URLs and credentials omitted).' -Encoding UTF8
}

function Write-DependencyLog {
    param([string]$Message)
    Write-Host "[dependencies] $Message"
    $logVariable = Get-Variable -Name dependencyLog -Scope Script -ErrorAction SilentlyContinue
    if ($logVariable -and $logVariable.Value) {
        Add-Content -LiteralPath $logVariable.Value -Value ("{0} {1}" -f [DateTime]::UtcNow.ToString('o'),$Message) -Encoding UTF8
    }
}

function Add-DependencyRecord {
    param([string]$Name,[string]$Source,[string]$Root,[string]$Sha256,[string]$Revision='')
    $records = Get-Variable -Name dependencyRecords -Scope Script -ErrorAction SilentlyContinue
    if ($records) {
        [void]$records.Value.Add([ordered]@{name=$Name;source=$Source;path=$Root;archive_sha256=$Sha256;git_revision=$Revision})
    }
}

function Get-HostTool {
    param([string]$Override,[string]$Command,[string]$WingetId)
    if ($Override) {
        if (!(Test-Path -LiteralPath $Override -PathType Leaf)) { throw "Missing explicit $Command" }
        return [IO.Path]::GetFullPath($Override)
    }
    $tool = Get-Command $Command -ErrorAction SilentlyContinue
    if ($tool) { return $tool.Source }
    if ($Offline) { throw "Offline host tool missing: $Command; provide explicit path" }
    $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
    if (!$winget) { throw "winget unavailable: install $WingetId or provide explicit $Command path" }
    $args = @('install','--id',$WingetId,'--exact','--scope','user','--silent',
        '--accept-package-agreements','--accept-source-agreements','--disable-interactivity')
    Invoke-BuildCommand $winget.Source $args (Join-Path $BuildRoot "$Command-install.log")
    $env:PATH = [Environment]::GetEnvironmentVariable('PATH','Machine') + ';' +
        [Environment]::GetEnvironmentVariable('PATH','User') + ';' + $env:PATH
    $tool = Get-Command $Command -ErrorAction SilentlyContinue
    if (!$tool) { throw "Installed tool not discoverable: provide explicit $Command path" }
    return $tool.Source
}

function Set-Ws63DownloadSource {
    param($Manifest,[string]$Target,[string]$ToolsRoot,[string]$Url,[string]$Sha256,
        [string]$RelativeRoot='.',[string]$ArchiveName)
    if (!$Url -and !$Sha256 -and !$ArchiveName -and $RelativeRoot -eq '.') { return }
    if ($Target -ne 'hoperun-app') { throw 'WS63 download options require Target hoperun-app' }
    if ($ToolsRoot) { throw 'Use GoldieosToolsRoot or WS63 download options, not both' }
    if (!$Url -or !$Sha256 -or $Sha256 -notmatch '^[0-9a-fA-F]{64}$') {
        throw 'Ws63ToolsUrl and a trusted 64-digit Ws63ToolsSha256 must be provided together'
    }
    $downloadUri = $null
    if (![uri]::TryCreate($Url,[UriKind]::Absolute,[ref]$downloadUri) -or $downloadUri.Scheme -ne 'https') {
        throw 'Ws63ToolsUrl must be an absolute HTTPS URL'
    }
    $Manifest.ws63_tools = [pscustomobject]@{
        version='user-pinned';local_path=$null;url=$Url;sha256=$Sha256.ToLowerInvariant()
        relative_root=$RelativeRoot;archive_name=$ArchiveName
    }
}

function Save-DependencyDownload {
    param([string]$Name,[string]$Url,[string]$Archive,[string]$Sha256,
        [ValidateRange(1,5)][int]$DownloadAttempts=3,
        [ValidateRange(1,3600)][int]$DownloadTimeoutSeconds=120)
    $partial = "$Archive.$([guid]::NewGuid().ToString('N')).partial"
    $savedTls = [Net.ServicePointManager]::SecurityProtocol
    try {
        [Net.ServicePointManager]::SecurityProtocol = $savedTls -bor [Net.SecurityProtocolType]::Tls12
        for ($attempt=1; $attempt -le $DownloadAttempts; $attempt++) {
            Write-DependencyLog "$Name download attempt $attempt/$DownloadAttempts (timeout ${DownloadTimeoutSeconds}s)"
            try {
                Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $partial -TimeoutSec $DownloadTimeoutSeconds -MaximumRedirection 5
            } catch {
                # Request exceptions can contain private signed URLs. Keep only bounded, sanitized diagnostics.
                if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Force }
                $status = 0
                if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response -and
                    $_.Exception.Response.PSObject.Properties['StatusCode']) {
                    $status = [int]$_.Exception.Response.StatusCode
                }
                $permanent = $status -ge 400 -and $status -lt 500 -and $status -notin @(408,429)
                if ($permanent -or $attempt -eq $DownloadAttempts) {
                    throw "Download failed for $Name (attempt $attempt, HTTP $status). Check source, network and dependencies.log."
                }
                Write-DependencyLog "$Name download interrupted (HTTP $status); retrying"
                Start-Sleep -Seconds ([Math]::Min($attempt,3))
                continue
            }
            if ((Get-FileHash -LiteralPath $partial -Algorithm SHA256).Hash -ne $Sha256) {
                throw "Downloaded dependency checksum mismatch: $Name"
            }
            Move-Item -LiteralPath $partial -Destination $Archive -Force
            Write-DependencyLog "$Name download verified"
            return
        }
    } finally {
        [Net.ServicePointManager]::SecurityProtocol = $savedTls
        if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Force }
    }
}

function Get-Dependency {
    param([ValidatePattern('^[a-zA-Z0-9_-]+$')][string]$Name, $Spec, [string]$ManifestDirectory,
        [string]$CacheRoot, [switch]$Offline,
        [ValidateRange(1,5)][int]$DownloadAttempts=3,
        [ValidateRange(1,3600)][int]$DownloadTimeoutSeconds=120)
    if (!$Spec.sha256 -or $Spec.sha256 -notmatch '^[0-9a-fA-F]{64}$') {
        throw "Dependency '$Name' needs a trusted SHA-256 and a local_path or URL in the manifest."
    }
    $identity = $Spec.sha256.ToLowerInvariant()
    $CacheRoot = [IO.Path]::GetFullPath($CacheRoot)
    New-Item -ItemType Directory -Path $CacheRoot -Force | Out-Null
    $destination = Join-Path $CacheRoot "$Name-$identity"
    $root = [IO.Path]::GetFullPath((Join-Path $destination $Spec.relative_root))
    if ($root -ne $destination -and !$root.StartsWith($destination + [IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) {
        throw "Dependency root escapes extraction directory: $Name"
    }
    $stamp = Join-Path $destination '.complete'
    $localArchive = $null
    if ($Spec.PSObject.Properties['local_path'] -and $Spec.local_path) {
        $localArchive = [IO.Path]::GetFullPath((Join-Path $ManifestDirectory $Spec.local_path))
        if (Test-Path -LiteralPath $localArchive -PathType Leaf) {
            if ((Get-FileHash -LiteralPath $localArchive -Algorithm SHA256).Hash -ne $identity) {
                throw "Local/cached dependency checksum mismatch: $Name"
            }
        } else { $localArchive = $null }
    }
    # A complete extraction is useful offline even when the original archive was moved.
    if (Test-Path -LiteralPath $stamp -PathType Leaf) {
        if ((Get-Content -LiteralPath $stamp -Raw).Trim() -ne $identity) { throw "Invalid cache completion marker: $Name" }
        if (!(Test-Path -LiteralPath $root -PathType Container)) { throw "Wrong relative_root for $Name" }
        Write-DependencyLog "$Name reusing verified extraction cache"
        Add-DependencyRecord $Name 'extraction-cache' $root $identity
        return $root
    }
    $archive = $null
    $source = 'local-archive'
    if ($localArchive) {
        $archive = $localArchive
    } else {
        $downloadUri = $null
        if (!$Spec.url -or ![uri]::TryCreate($Spec.url,[UriKind]::Absolute,[ref]$downloadUri) -or $downloadUri.Scheme -ne 'https') {
            throw "Missing local dependency or HTTPS download URL for $Name; provide a package or URL with trusted SHA-256"
        }
        $filename = [IO.Path]::GetFileName($downloadUri.AbsolutePath)
        if ($Spec.PSObject.Properties['archive_name'] -and $Spec.archive_name) { $filename = $Spec.archive_name }
        if ($filename -notmatch '^[a-zA-Z0-9][a-zA-Z0-9._-]*\.(zip|tar|tar\.gz|tgz)$') {
            throw "Unsupported archive name for $Name; set archive_name to a .zip, .tar or .tar.gz filename"
        }
        $archive = Join-Path $CacheRoot "$identity-$filename"
        $source = 'archive-cache'
        if (!(Test-Path -LiteralPath $archive)) {
            if ($Offline) { throw "Offline dependency not cached: $Name" }
            Save-DependencyDownload $Name $Spec.url $archive $identity -DownloadAttempts $DownloadAttempts -DownloadTimeoutSeconds $DownloadTimeoutSeconds
            $source = 'download'
        }
    }
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $Spec.sha256) {
        throw "Local/cached dependency checksum mismatch: $Name"
    }
    if (!(Test-Path -LiteralPath $stamp)) {
        # Fresh directory prevents partial extraction from becoming a valid cache.
        $stage = Join-Path $CacheRoot "$Name-$([guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $stage -Force | Out-Null
        if ($archive.EndsWith('.zip',[StringComparison]::OrdinalIgnoreCase)) {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            [IO.Compression.ZipFile]::ExtractToDirectory($archive,$stage)
        } elseif ($archive -match '\.(tar|tar\.gz|tgz)$') {
            $tar = (Get-Command tar.exe -ErrorAction Stop).Source
            Invoke-BuildCommand $tar @('-xf',$archive,'-C',$stage) (Join-Path $stage 'extract.log')
        } else { throw "Unsupported archive for $Name; use .zip, .tar or .tar.gz" }
        if (!(Test-Path -LiteralPath (Join-Path $stage $Spec.relative_root) -PathType Container)) { throw "Wrong relative_root for $Name" }
        Set-Content -LiteralPath (Join-Path $stage '.complete') -Value $identity -Encoding ASCII
        # A previous incomplete destination is left intact for diagnosis.
        if (Test-Path -LiteralPath $destination) { throw "Incomplete cache directory exists: $destination" }
        Move-Item -LiteralPath $stage -Destination $destination
    }
    if (!(Test-Path -LiteralPath $root -PathType Container)) { throw "Wrong relative_root for $Name" }
    Write-DependencyLog "$Name ready ($source)"
    Add-DependencyRecord $Name $source $root $identity
    return $root
}

function Resolve-BuildTool {
    param([string]$Override, [string]$Command, [string]$Dependency, [string]$RelativeExe,
        [int]$DownloadAttempts=3,[int]$DownloadTimeoutSeconds=120)
    if ($Override) {
        if (!(Test-Path -LiteralPath $Override -PathType Leaf)) { throw "Tool not found: $Command" }
        $resolved = [IO.Path]::GetFullPath($Override)
        Add-DependencyRecord $Dependency 'explicit-tool' $resolved ''
        return $resolved
    }
    $existing = Get-Command $Command -ErrorAction SilentlyContinue
    if ($existing) { Add-DependencyRecord $Dependency 'path-tool' $existing.Source ''; return $existing.Source }
    $root = Get-Dependency $Dependency $manifest.$Dependency $manifestDirectory $CacheRoot -Offline:$Offline -DownloadAttempts $DownloadAttempts -DownloadTimeoutSeconds $DownloadTimeoutSeconds
    $exe = Join-Path $root $RelativeExe
    if (!(Test-Path -LiteralPath $exe -PathType Leaf)) { throw "Dependency does not provide $Command" }
    return $exe
}

function Import-IdfEnvironment {
    param([string]$Root)
    # Do not concatenate caller-controlled paths into cmd.exe code.
    if ($Root -match '["%&|<>^!\r\n]') { throw 'IDF path contains unsupported CMD metacharacters' }
    $envDump = & $env:ComSpec /d /s /c "`"call `"$Root\export.bat`" >nul && set`""
    if ($LASTEXITCODE -ne 0) { throw 'ESP-IDF export failed' }
    foreach ($line in $envDump) {
        if ($line -match '^([^=]+)=(.*)$') { [Environment]::SetEnvironmentVariable($matches[1],$matches[2],'Process') }
    }
    if (!$env:IDF_PYTHON_ENV_PATH -or !(Test-Path -LiteralPath (Join-Path $env:IDF_PYTHON_ENV_PATH 'Scripts/python.exe'))) {
        throw 'ESP-IDF activation did not produce a valid Python environment; inspect install/export logs'
    }
}
