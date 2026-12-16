# Imported by build.ps1 after dependencies.ps1. No firmware sources are imported.
function Test-Ws63ToolFiles {
    param([string]$Compiler,[string]$Linker,[string]$Signer,$Checksums)
    $paths = @($Compiler,$Linker,$Signer)
    $keys = @('compiler/bin/riscv32-linux-musl-gcc.exe','ws63_link_v4.exe','ws63_sign_tool.exe')
    for ($i=0; $i -lt $paths.Count; $i++) {
        if (!(Test-Path -LiteralPath $paths[$i] -PathType Leaf)) { throw "Incomplete WS63 tools: $($keys[$i])" }
        $expected = $Checksums.PSObject.Properties[$keys[$i]].Value
        if ($expected -notmatch '^[a-fA-F0-9]{64}$' -or
            (Get-FileHash -LiteralPath $paths[$i] -Algorithm SHA256).Hash -ne $expected) {
            throw "WS63 tool checksum mismatch: $($keys[$i])"
        }
    }
}

function Invoke-Ws63GitTransfer {
    param([string]$Git,[string[]]$Arguments,[string]$StageName)
    for ($attempt=1; $attempt -le $DownloadAttempts; $attempt++) {
        Write-DependencyLog "WS63 $StageName attempt $attempt/$DownloadAttempts"
        try {
            Invoke-BuildCommand $Git (@('-c','http.lowSpeedLimit=1024','-c',"http.lowSpeedTime=$DownloadTimeoutSeconds") + $Arguments) (Join-Path $BuildRoot "ws63-$StageName-$attempt.log")
            return
        } catch {
            if ($attempt -eq $DownloadAttempts) { throw }
            Start-Sleep -Seconds ([Math]::Min($attempt,3))
        }
    }
}

function Get-Ws63RepositoryTools {
    param($Spec,[string]$ExamplesRoot)
    if ($Spec.revision -notmatch '^[a-f0-9]{40}$' -or ([uri]$Spec.repository).Scheme -ne 'https') {
        throw 'WS63 repository source requires an HTTPS repository and full pinned commit'
    }
    foreach ($relative in @($Spec.compiler_path,$Spec.linker_path,$Spec.signer_path)) {
        if ([IO.Path]::IsPathRooted($relative) -or $relative -match '(^|[/\\])\.\.([/\\]|$)') {
            throw 'WS63 repository tool paths must remain inside the checkout'
        }
    }
    $destination = Join-Path $CacheRoot "ws63-repository-$($Spec.revision)"
    $stamp = Join-Path $destination '.complete'
    if (Test-Path -LiteralPath $stamp -PathType Leaf) {
        $completion = Get-Content -LiteralPath $stamp -Raw | ConvertFrom-Json
        if ($completion.profile -ne $Spec.revision) { throw 'Invalid WS63 repository cache marker' }
        Test-Ws63ToolFiles (Join-Path $destination 'compiler/bin/riscv32-linux-musl-gcc.exe') (Join-Path $destination 'ws63_link_v4.exe') (Join-Path $destination 'ws63_sign_tool.exe') $Spec.checksums
        Write-DependencyLog 'WS63 reusing normalized tool cache'
        Add-DependencyRecord 'ws63_tools' 'normalized-cache' $destination '' $completion.revision
        return $destination
    }
    $stage = Join-Path $CacheRoot "ws63-stage-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    $revision = ''
    if ($ExamplesRoot) {
        $toolBase = Join-Path $ExamplesRoot 'tools/build/tools'
        $compiler = Join-Path $toolBase 'compiler/riscv/cc_riscv32_musl_105/cc_riscv32_musl_fp_win'
        $linker = Join-Path $toolBase 'ws63_link_v4.exe'
        $signer = Join-Path $toolBase 'ws63_sign_tool.exe'
        $source = 'local-examples'
    } else {
        if ($Offline) { throw 'Offline WS63 tools missing; provide GoldieosToolsRoot, Ws63ExamplesRoot or a complete cache/package' }
        $git = Get-HostTool $GitPath 'git.exe' 'Git.Git'
        $checkout = Join-Path $stage 'source'
        Invoke-BuildCommand $git @('init',$checkout) (Join-Path $BuildRoot 'ws63-git-init.log')
        Invoke-BuildCommand $git @('-C',$checkout,'remote','add','origin',$Spec.repository) (Join-Path $BuildRoot 'ws63-git-remote.log')
        Invoke-Ws63GitTransfer $git @('-C',$checkout,'fetch','--no-tags','--depth=1','--filter=blob:none','origin',$Spec.revision) 'fetch'
        $patterns = @(('/' + $Spec.compiler_path + '/'), ('/' + $Spec.linker_path), ('/' + $Spec.signer_path))
        Invoke-BuildCommand $git (@('-C',$checkout,'sparse-checkout','set','--no-cone','--') + $patterns) (Join-Path $BuildRoot 'ws63-sparse-checkout.log')
        Invoke-Ws63GitTransfer $git @('-C',$checkout,'-c','core.longpaths=true','checkout','--detach','FETCH_HEAD') 'checkout'
        $revision = (& $git -C $checkout rev-parse HEAD).Trim()
        if ($LASTEXITCODE -ne 0 -or $revision -ne $Spec.revision) { throw 'WS63 repository commit mismatch' }
        $compiler = Join-Path $checkout $Spec.compiler_path
        $linker = Join-Path $checkout $Spec.linker_path
        $signer = Join-Path $checkout $Spec.signer_path
        $source = 'git-download'
    }
    Test-Ws63ToolFiles (Join-Path $compiler 'bin/riscv32-linux-musl-gcc.exe') $linker $signer $Spec.checksums
    Write-DependencyLog "WS63 normalizing compatible tools ($source)"
    # Never move user-managed examples. The fresh checkout is owned by this preparation run.
    if ($source -eq 'local-examples') {
        Copy-Item -LiteralPath $compiler -Destination (Join-Path $stage 'compiler') -Recurse
    } else {
        $stagePrefix = (Resolve-Path -LiteralPath $stage).Path + [IO.Path]::DirectorySeparatorChar
        $compilerDestination = [IO.Path]::GetFullPath((Join-Path $stage 'compiler'))
        if (!(Resolve-Path -LiteralPath $compiler).Path.StartsWith($stagePrefix,[StringComparison]::OrdinalIgnoreCase) -or
            !$compilerDestination.StartsWith($stagePrefix,[StringComparison]::OrdinalIgnoreCase)) { throw 'Compiler move escapes preparation directory' }
        Move-Item -LiteralPath $compiler -Destination $compilerDestination
    }
    Copy-Item -LiteralPath $linker -Destination (Join-Path $stage 'ws63_link_v4.exe')
    Copy-Item -LiteralPath $signer -Destination (Join-Path $stage 'ws63_sign_tool.exe')
    Test-Ws63ToolFiles (Join-Path $stage 'compiler/bin/riscv32-linux-musl-gcc.exe') (Join-Path $stage 'ws63_link_v4.exe') (Join-Path $stage 'ws63_sign_tool.exe') $Spec.checksums
    @{profile=$Spec.revision;revision=$revision;source=$source} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $stage '.complete') -Encoding ASCII
    $cachePath = [IO.Path]::GetFullPath($CacheRoot).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (!(Resolve-Path -LiteralPath $stage).Path.StartsWith($cachePath,[StringComparison]::OrdinalIgnoreCase) -or
        ![IO.Path]::GetFullPath($destination).StartsWith($cachePath,[StringComparison]::OrdinalIgnoreCase)) { throw 'WS63 cache paths escape CacheRoot' }
    if (Test-Path -LiteralPath $destination) { throw "Incomplete WS63 cache exists: $destination" }
    Move-Item -LiteralPath $stage -Destination $destination
    Add-DependencyRecord 'ws63_tools' $source $destination '' $revision
    return $destination
}

function Get-Ws63Toolchain {
    if ($Ws63ToolsUrl) { return Get-Dependency 'ws63_tools' $manifest.ws63_tools $manifestDirectory $CacheRoot -Offline:$Offline @downloadOptions }
    # Older private manifests remain valid when they provide a complete archive definition.
    if (!$manifest.PSObject.Properties['ws63_repository']) {
        return Get-Dependency 'ws63_tools' $manifest.ws63_tools $manifestDirectory $CacheRoot -Offline:$Offline @downloadOptions
    }
    if ($Ws63ExamplesRoot) { return Get-Ws63RepositoryTools $manifest.ws63_repository $Ws63ExamplesRoot }
    $normalized = Join-Path $CacheRoot "ws63-repository-$($manifest.ws63_repository.revision)/.complete"
    if (Test-Path -LiteralPath $normalized) { return Get-Ws63RepositoryTools $manifest.ws63_repository }
    $examples = Join-Path $RepoRoot 'examples/goldieos'
    $localTools = Join-Path $examples 'tools/build/tools'
    if (Test-Path -LiteralPath (Join-Path $localTools 'ws63_link_v4.exe')) {
        return Get-Ws63RepositoryTools $manifest.ws63_repository $examples
    }
    $archiveSpec = $manifest.ws63_tools
    $localPackage = $archiveSpec.PSObject.Properties['local_path'] -and $archiveSpec.local_path -and (Test-Path -LiteralPath (Join-Path $manifestDirectory $archiveSpec.local_path))
    $cachedPackage = Test-Path -LiteralPath (Join-Path $CacheRoot "ws63_tools-$($archiveSpec.sha256.ToLowerInvariant())/.complete")
    if ($localPackage -or $cachedPackage -or $archiveSpec.url) {
        return Get-Dependency 'ws63_tools' $archiveSpec $manifestDirectory $CacheRoot -Offline:$Offline @downloadOptions
    }
    return Get-Ws63RepositoryTools $manifest.ws63_repository
}
