function Get-IdfShortToolsRoot {
    param([string]$Root)
    $rootPath = [IO.Path]::GetFullPath($Root).TrimEnd('\','/')
    # GCC and archive extraction can fail well below MAX_PATH because tools
    # append deeply nested paths and relative components.
    if ($rootPath.Length -le 40) { return $rootPath }
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $id = [BitConverter]::ToString($sha.ComputeHash(
            [Text.Encoding]::UTF8.GetBytes($rootPath.ToLowerInvariant()))).Replace('-','').Substring(0,8).ToLowerInvariant()
    } finally { $sha.Dispose() }
    # Prefer a user-writable directory, then the cache drive root when the
    # user profile itself is too long.
    $parents = @($env:LOCALAPPDATA, [IO.Path]::GetPathRoot($rootPath)) | Where-Object { $_ }
    New-Item -ItemType Directory -Path $rootPath -Force | Out-Null
    foreach ($parent in $parents) {
        $shortPath = Join-Path $parent "ai-$id"
        if ($shortPath.Length -gt 40) { continue }
        try {
            $link = Get-Item -LiteralPath $shortPath -Force -ErrorAction SilentlyContinue
            if (!$link) {
                $link = New-Item -ItemType Junction -Path $shortPath -Target $rootPath -ErrorAction Stop
            }
            if ($link.LinkType -eq 'Junction' -and @($link.Target).Count -eq 1 -and
                    [IO.Path]::GetFullPath([string]@($link.Target)[0]).TrimEnd('\','/') -eq $rootPath) {
                Write-DependencyLog "ESP-IDF using short tools directory: $shortPath"
                return $shortPath
            }
        } catch {
            Write-DependencyLog "ESP-IDF cannot create short tools directory at $shortPath"
        }
    }
    throw 'Cannot use a short ESP-IDF tools path. Set IDF_TOOLS_PATH to a writable short directory (for example D:/idf-tools).'
}

function Initialize-Idf {
    # An already prepared installation can be registered in the ignored cache.
    # Explicit caller paths take precedence over the machine-local settings.
    $localInstall = Join-Path $CacheRoot 'esp-idf-local.json'
    if (!$IdfToolsRoot -and !$PythonPath -and (Test-Path -LiteralPath $localInstall -PathType Leaf)) {
        $local = Get-Content -LiteralPath $localInstall -Raw | ConvertFrom-Json
        $IdfToolsRoot = $local.tools_root
        $PythonPath = $local.python_path
        if (!$IdfRoot) { $script:IdfRoot = $local.idf_root }
    }
    $toolsRoot = if ($IdfToolsRoot) { $IdfToolsRoot }
        elseif ($savedEnvironment.ContainsKey('IDF_TOOLS_PATH')) { $savedEnvironment['IDF_TOOLS_PATH'] }
        else { Join-Path $CacheRoot 'idf-tools' }
    $toolsRoot = [IO.Path]::GetFullPath($toolsRoot).TrimEnd('\','/')
    $shortToolsRoot = Get-IdfShortToolsRoot $toolsRoot
    if ($PythonPath) {
        $fullPythonPath = [IO.Path]::GetFullPath($PythonPath)
        if ($fullPythonPath.StartsWith($toolsRoot + '\',[StringComparison]::OrdinalIgnoreCase)) {
            $PythonPath = Join-Path $shortToolsRoot $fullPythonPath.Substring($toolsRoot.Length + 1)
        }
    }
    if ($IdfToolsRoot) { $IdfToolsRoot = $shortToolsRoot }
    $script:idfPython = Get-HostTool $PythonPath 'python.exe' 'Python.Python.3.12'
    $pythonEnvironment = Split-Path (Split-Path $script:idfPython -Parent) -Parent
    if (Test-Path -LiteralPath (Join-Path $pythonEnvironment 'pyvenv.cfg')) {
        $env:IDF_PYTHON_ENV_PATH = $pythonEnvironment
    }
    $git = Get-HostTool $GitPath 'git.exe' 'Git.Git'
    $env:PATH = (Split-Path $script:idfPython) + ';' + (Split-Path $git) + ';' + $env:PATH
    $env:IDF_TOOLS_PATH = $shortToolsRoot
    if (!$IdfRoot) {
        $script:IdfRoot = Join-Path $CacheRoot "esp-idf-$($manifest.esp_idf.version)"
        if (!(Test-Path -LiteralPath $script:IdfRoot)) {
            if ($Offline) { throw 'ESP-IDF source not cached; provide IdfRoot' }
            Invoke-BuildCommand $git @('-c','core.longpaths=true','clone','--recursive','--depth','1',
                '--branch',$manifest.esp_idf.version,$manifest.esp_idf.repository,$script:IdfRoot) (Join-Path $BuildRoot 'idf-clone.log')
        }
    }
    $script:IdfRoot = (Resolve-Path -LiteralPath $IdfRoot).Path
    $versionFile = Join-Path $IdfRoot 'tools/cmake/version.cmake'
    if (!(Test-Path -LiteralPath $versionFile)) { throw 'Incomplete ESP-IDF checkout' }
    $version = Get-Content -LiteralPath $versionFile -Raw
    if ($version -notmatch 'IDF_VERSION_MAJOR\s+6\)' -or $version -notmatch 'IDF_VERSION_MINOR\s+1\)') {
        throw 'This dependency manifest requires ESP-IDF 6.1'
    }
    if ($IdfToolsRoot) {
        if (!$PythonPath -or !(Test-Path -LiteralPath (Join-Path $pythonEnvironment 'pyvenv.cfg'))) {
            throw 'Existing EIM tools require PythonPath pointing to its prepared virtual environment'
        }
        $IdfToolsRoot = $shortToolsRoot
        $env:IDF_TOOLS_PATH = $IdfToolsRoot
        if (!(Test-Path -LiteralPath (Join-Path $IdfToolsRoot 'espidf.constraints.v6.1.txt'))) {
            throw 'Existing EIM tools missing espidf.constraints.v6.1.txt; provide the complete installation'
        }
        $toolList = (Get-Content -LiteralPath (Join-Path $IdfRoot 'tools/tools.json') -Raw | ConvertFrom-Json).tools
        foreach ($tool in $toolList) {
            $recommended = @($tool.versions | Where-Object status -eq 'recommended')
            if (!$recommended.Count) { continue }
            $relativeTool = $tool.name + '/' + $recommended[0].name
            $toolBase = Join-Path $IdfToolsRoot $relativeTool
            # Traditional ESP-IDF installs have a tools/ directory; EIM can be flat.
            if (!(Test-Path -LiteralPath $toolBase)) {
                $toolBase = Join-Path (Join-Path $IdfToolsRoot 'tools') $relativeTool
            }
            if (!(Test-Path -LiteralPath $toolBase)) { continue }
            foreach ($parts in $tool.export_paths) {
                $relative = $parts -join '/'
                $bin = Join-Path $toolBase $relative
                # EIM can omit the redundant top-level tool directory in archives.
                if (!(Test-Path -LiteralPath $bin) -and $parts.Count -gt 1 -and $parts[0] -eq $tool.name) {
                    $bin = Join-Path $toolBase ($parts[1..($parts.Count-1)] -join '/')
                }
                if (Test-Path -LiteralPath $bin) { $env:PATH = $bin + ';' + $env:PATH }
            }
            foreach ($property in $tool.export_vars.PSObject.Properties) {
                [Environment]::SetEnvironmentVariable($property.Name,$property.Value.Replace('${TOOL_PATH}',$toolBase),'Process')
            }
        }
        $env:IDF_PATH = $IdfRoot
    } elseif (!$Offline) {
        if ($IdfRoot -match '["%&|<>^!\r\n]') { throw 'IDF path contains CMD metacharacters' }
        Invoke-BuildCommand $env:ComSpec @('/d','/s','/c',"`"call `"$IdfRoot\install.bat`" esp32s3`"") (Join-Path $BuildRoot 'idf-install.log')
    }
    if (!$IdfToolsRoot) { Import-IdfEnvironment $IdfRoot }
    $env:ESP_IDF_VERSION = '6.1.0'
    $env:PYTHONUTF8 = '1'
    if (!(Get-Command xtensa-esp-elf-gcc.exe -ErrorAction SilentlyContinue)) {
        throw 'ESP-IDF activation did not expose the matching Xtensa compiler; check IDF_TOOLS_PATH layout'
    }
    $script:idfPython = (Get-Command python.exe -ErrorAction Stop).Source
}

function Build-Idf {
    $idf = Join-Path $IdfRoot 'tools/idf.py'
    # Absolute project directory avoids dependence on caller working directory.
    Invoke-BuildCommand $script:idfPython @($idf,'-C',$RepoRoot,'-B',$BuildRoot,
        "-DUNIFIED_BOARD=$Target","-DCONVAI_SDK_ROOT=$SdkRoot",'reconfigure') (Join-Path $BuildRoot 'configure.log')
    Invoke-BuildCommand $cmake @('--build',$BuildRoot,'--parallel',"$Jobs") (Join-Path $BuildRoot 'build.log')
    Push-Location $BuildRoot
    try {
        Invoke-BuildCommand $script:idfPython @('-m','esptool','--chip','esp32s3','merge-bin',
            '-o',$artifact,'@flash_args') (Join-Path $BuildRoot 'merge.log')
    } finally { Pop-Location }
}
