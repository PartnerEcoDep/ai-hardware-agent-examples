param([Parameter(Mandatory)][string]$TestRoot)
. (Join-Path $PSScriptRoot '../scripts/dependencies.ps1')
. (Join-Path $PSScriptRoot '../scripts/ws63-tools.ps1')
$fixture = Join-Path ([IO.Path]::GetFullPath($TestRoot)) ([guid]::NewGuid().ToString('N'))
$examples = Join-Path $fixture 'examples'
$toolBase = Join-Path $examples 'tools/build/tools'
$compiler = Join-Path $toolBase 'compiler/riscv/cc_riscv32_musl_105/cc_riscv32_musl_fp_win'
$resources = @('bin/riscv32-linux-musl-gcc.exe','bin/riscv32-linux-musl-as.exe',
    'lib/gcc/specs','libexec/gcc/cc1.exe','riscv32-linux-musl/include/stdio.h',
    'riscv32-linux-musl/lib/libc.a')
foreach ($relative in $resources) {
    $path = Join-Path $compiler $relative
    New-Item -ItemType Directory -Path (Split-Path $path) -Force | Out-Null
    Set-Content -LiteralPath $path -Value "Fixture resource: $relative" -Encoding ASCII
}
foreach ($name in @('ws63_link_v4.exe','ws63_sign_tool.exe')) {
    Set-Content -LiteralPath (Join-Path $toolBase $name) -Value "Fixture tool: $name" -Encoding ASCII
}
$keys = @('compiler/bin/riscv32-linux-musl-gcc.exe','ws63_link_v4.exe','ws63_sign_tool.exe')
$sourceFiles = @((Join-Path $compiler 'bin/riscv32-linux-musl-gcc.exe'),
    (Join-Path $toolBase 'ws63_link_v4.exe'),(Join-Path $toolBase 'ws63_sign_tool.exe'))
$checksums = [ordered]@{}
for ($i=0; $i -lt $keys.Count; $i++) {
    $checksums[$keys[$i]] = (Get-FileHash -LiteralPath $sourceFiles[$i] -Algorithm SHA256).Hash.ToLowerInvariant()
}
# Synthetic identity labels fixture cache entries; no upstream revision is claimed.
$spec = [pscustomobject]@{
    revision=('1' * 40);repository='https://example.invalid/fixture-only.git'
    compiler_path='fixture/compiler';linker_path='fixture/linker.exe';signer_path='fixture/signer.exe'
    checksums=[pscustomobject]$checksums
}
$CacheRoot = Join-Path $fixture 'cache'
$BuildRoot = Join-Path $fixture 'build'
New-Item -ItemType Directory -Path $CacheRoot,$BuildRoot -Force | Out-Null
Initialize-DependencyTracking (Join-Path $fixture 'dependencies.log')
$Offline = $true
$GitPath = ''
$DownloadAttempts = 2
$DownloadTimeoutSeconds = 5
$script:caseCount = 0
$script:externalCalls = 0

function Assert-True([bool]$Condition,[string]$Message) { if (!$Condition) { throw $Message } }
function Expect-Failure([scriptblock]$Operation,[string]$Expected) {
    try { & $Operation | Out-Null } catch {
        if ($_.Exception.Message -notlike "*$Expected*") { throw }
        return
    }
    throw "Expected failure: $Expected"
}
function Case([string]$Name,[scriptblock]$Operation) {
    & $Operation
    $script:caseCount++
    Write-Output "PASS $Name"
}
# Prevent accidental Git, package installation, subprocesses, or network calls.
function Get-HostTool { $script:externalCalls++; throw 'Unexpected host tool lookup' }
function Invoke-BuildCommand { $script:externalCalls++; throw 'Unexpected external command' }
function Invoke-WebRequest { $script:externalCalls++; throw 'Unexpected network request' }

$normalized = Get-Ws63RepositoryTools $spec $examples
Case 'local examples preserve the complete compiler resource tree' {
    foreach ($relative in $resources) {
        $sourceFile = Join-Path $compiler $relative
        $cachedFile = Join-Path $normalized "compiler/$relative"
        Assert-True (Test-Path -LiteralPath $sourceFile) "Source was moved: $relative"
        Assert-True (Test-Path -LiteralPath $cachedFile) "Compiler resource missing: $relative"
        Assert-True ((Get-FileHash -LiteralPath $sourceFile).Hash -eq (Get-FileHash -LiteralPath $cachedFile).Hash) "Compiler resource changed: $relative"
    }
    foreach ($key in $keys) { Assert-True (Test-Path -LiteralPath (Join-Path $normalized $key)) "Missing normalized tool: $key" }
    Assert-True ($script:externalCalls -eq 0) 'Local normalization used an external tool'
}
Case 'local provenance does not claim a downloaded Git commit' {
    $marker = Get-Content -LiteralPath (Join-Path $normalized '.complete') -Raw | ConvertFrom-Json
    Assert-True ($marker.profile -eq $spec.revision -and $marker.revision -eq '' -and $marker.source -eq 'local-examples') 'Incorrect local provenance'
    $record = $script:dependencyRecords[$script:dependencyRecords.Count - 1]
    Assert-True ($record.source -eq 'local-examples' -and $record.git_revision -eq '') 'Local tools were recorded as a Git download'
}
Case 'complete normalized cache works offline without source or Git' {
    $moved = Join-Path $fixture 'examples-moved'
    Move-Item -LiteralPath $examples -Destination $moved
    try {
        Assert-True ((Get-Ws63RepositoryTools $spec) -eq $normalized) 'Offline normalized cache was not reused'
        Assert-True ($script:externalCalls -eq 0) 'Cache reuse attempted Git or networking'
    } finally { Move-Item -LiteralPath $moved -Destination $examples }
}
for ($i=0; $i -lt $sourceFiles.Count; $i++) {
    Case "local digest rejects altered $($keys[$i])" {
        $path = $sourceFiles[$i]
        $original = [IO.File]::ReadAllBytes($path)
        $CacheRoot = Join-Path $fixture "bad-source-$i"
        try {
            Set-Content -LiteralPath $path -Value 'altered' -Encoding ASCII
            Expect-Failure { Get-Ws63RepositoryTools $spec $examples } 'WS63 tool checksum mismatch'
            Assert-True (@(Get-ChildItem -LiteralPath $CacheRoot -Recurse -Force -Filter '.complete').Count -eq 0) 'Bad source entered completed cache'
        } finally { [IO.File]::WriteAllBytes($path,$original) }
    }
}
Case 'offline cache miss never invokes Git or networking' {
    $CacheRoot = Join-Path $fixture 'offline-miss'
    Expect-Failure { Get-Ws63RepositoryTools $spec } 'Offline WS63 tools missing'
    Assert-True ($script:externalCalls -eq 0) 'Offline miss attempted external work'
    Assert-True (@(Get-ChildItem -LiteralPath $CacheRoot -Recurse -Force -Filter '.complete').Count -eq 0) 'Offline miss created a completed cache'
}
Case 'mismatched normalized cache marker is rejected' {
    $markerPath = Join-Path $normalized '.complete'
    $original = [IO.File]::ReadAllBytes($markerPath)
    try {
        @{profile=('2' * 40);revision='';source='local-examples'} | ConvertTo-Json | Set-Content -LiteralPath $markerPath -Encoding ASCII
        Expect-Failure { Get-Ws63RepositoryTools $spec } 'Invalid WS63 repository cache marker'
    } finally { [IO.File]::WriteAllBytes($markerPath,$original) }
}
foreach ($key in $keys) {
    Case "normalized cache rejects missing $key" {
        $path = Join-Path $normalized $key
        $moved = "$path.test-backup"
        Move-Item -LiteralPath $path -Destination $moved
        try { Expect-Failure { Get-Ws63RepositoryTools $spec } 'Incomplete WS63 tools' }
        finally { Move-Item -LiteralPath $moved -Destination $path }
    }
}
Case 'modified normalized binary is rejected without downloading replacement' {
    $path = Join-Path $normalized 'ws63_sign_tool.exe'
    $original = [IO.File]::ReadAllBytes($path)
    try {
        Set-Content -LiteralPath $path -Value 'modified cached signer' -Encoding ASCII
        Expect-Failure { Get-Ws63RepositoryTools $spec } 'WS63 tool checksum mismatch'
        Assert-True ($script:externalCalls -eq 0) 'Invalid cache silently fetched replacement'
    } finally { [IO.File]::WriteAllBytes($path,$original) }
}
Case 'repository identity and relative paths are validated before use' {
    $invalid = $spec | ConvertTo-Json -Depth 5 | ConvertFrom-Json
    $invalid.revision = 'main'
    Expect-Failure { Get-Ws63RepositoryTools $invalid } 'full pinned commit'
    $invalid.revision = $spec.revision
    $invalid.repository = 'http://example.invalid/fixture-only.git'
    Expect-Failure { Get-Ws63RepositoryTools $invalid } 'HTTPS repository'
    $invalid.repository = $spec.repository
    $invalid.compiler_path = '../outside'
    Expect-Failure { Get-Ws63RepositoryTools $invalid } 'paths must remain inside'
}
Write-Output "WS63 fixture tests passed: $script:caseCount cases on PowerShell $($PSVersionTable.PSVersion). Fixtures: $fixture"
