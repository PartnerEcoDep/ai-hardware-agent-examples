param([Parameter(Mandatory)][string]$TestRoot)
. (Join-Path $PSScriptRoot '../scripts/dependencies.ps1')
$TestRoot = [IO.Path]::GetFullPath($TestRoot)
$fixture = Join-Path $TestRoot ([guid]::NewGuid().ToString('N'))
$inputDir = Join-Path $fixture 'input'
New-Item -ItemType Directory -Path $inputDir -Force | Out-Null
Set-Content -LiteralPath (Join-Path $inputDir 'payload.txt') -Value 'fixture' -Encoding ASCII
$zip = Join-Path $fixture 'fixture.zip'
Compress-Archive -Path (Join-Path $inputDir '*') -DestinationPath $zip
$fixtureHash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
$log = Join-Path $fixture 'dependencies.log'
Initialize-DependencyTracking $log
$script:caseCount = 0
$script:requestCalls = New-Object System.Collections.ArrayList
$script:sleepCalls = New-Object System.Collections.ArrayList
$script:failuresRemaining = 0
$script:responseStatus = 0
$script:badPayload = $false
$privateUrl = 'https://example.invalid/download?token=TEST_PRIVATE_TOKEN'

function Assert-True([bool]$Condition,[string]$Message) { if (!$Condition) { throw $Message } }
function Expect-Failure([scriptblock]$Operation,[string]$Expected) {
    try { & $Operation | Out-Null } catch {
        if ($_.Exception.Message -notlike "*$Expected*") { throw }
        Assert-True (!$_.Exception.Message.Contains('TEST_PRIVATE_TOKEN')) 'Failure exposed a signed URL'
        return
    }
    throw "Expected failure: $Expected"
}
function Case([string]$Name,[scriptblock]$Operation) {
    & $Operation
    $script:caseCount++
    Write-Output "PASS $Name"
}
function New-Cache([string]$Name) {
    $result = Join-Path $fixture $Name
    New-Item -ItemType Directory -Path $result -Force | Out-Null
    return $result
}
function New-Spec([string]$LocalPath='fixture.zip',[string]$Url='', [string]$RelativeRoot='.') {
    return [pscustomobject]@{sha256=$fixtureHash;local_path=$LocalPath;url=$Url;relative_root=$RelativeRoot}
}
function Reset-DownloadMock([int]$Failures=0,[int]$Status=0,[bool]$Bad=$false) {
    $script:requestCalls.Clear(); $script:sleepCalls.Clear()
    $script:failuresRemaining=$Failures; $script:responseStatus=$Status; $script:badPayload=$Bad
}
# All requests stay in-process; tests cannot contact a server or install tools.
function Invoke-WebRequest {
    param([switch]$UseBasicParsing,[string]$Uri,[string]$OutFile,[int]$TimeoutSec,[int]$MaximumRedirection)
    [void]$script:requestCalls.Add([pscustomobject]@{timeout=$TimeoutSec;redirects=$MaximumRedirection})
    if ($script:failuresRemaining -gt 0) {
        $script:failuresRemaining--
        Set-Content -LiteralPath $OutFile -Value 'interrupted payload' -Encoding ASCII
        $failure = New-Object System.Exception "Request interrupted at $Uri"
        if ($script:responseStatus) {
            Add-Member -InputObject $failure -MemberType NoteProperty -Name Response -Value ([pscustomobject]@{StatusCode=$script:responseStatus})
        }
        throw $failure
    }
    if ($script:badPayload) { Set-Content -LiteralPath $OutFile -Value 'bad checksum' -Encoding ASCII }
    else { Copy-Item -LiteralPath $zip -Destination $OutFile }
}
function Start-Sleep { param([int]$Seconds); [void]$script:sleepCalls.Add($Seconds) }
function Assert-NoCommittedDownload([string]$Cache) {
    Assert-True (@(Get-ChildItem -LiteralPath $Cache -File -Filter '*.partial' -Recurse).Count -eq 0) 'Partial download remains'
    Assert-True (@(Get-ChildItem -LiteralPath $Cache -File -Filter '.complete' -Recurse -Force).Count -eq 0) 'Failed download was marked complete'
    Assert-True (@(Get-ChildItem -LiteralPath $Cache -File -Filter '*.zip').Count -eq 0) 'Failed download entered archive cache'
}

$localCache = New-Cache 'local'; $localSpec = New-Spec
$localRoot = Get-Dependency 'fixture' $localSpec $fixture $localCache -Offline
Case 'local ZIP extraction and matching completion marker' {
    Assert-True ((Get-Content -LiteralPath (Join-Path $localRoot 'payload.txt') -Raw).Trim() -eq 'fixture') 'Wrong extracted payload'
    Assert-True ((Get-Content -LiteralPath (Join-Path $localRoot '.complete') -Raw).Trim() -eq $fixtureHash) 'Wrong completion identity'
}
Case 'offline extraction cache survives a moved source archive' {
    $moved = Join-Path $fixture 'source-moved.zip'
    Move-Item -LiteralPath $zip -Destination $moved
    try {
        Reset-DownloadMock
        $cached = Get-Dependency 'fixture' $localSpec $fixture $localCache -Offline
        Assert-True ($cached -eq $localRoot) 'Cache not reused'
        Assert-True ($script:requestCalls.Count -eq 0) 'Offline cache attempted a download'
    } finally { Move-Item -LiteralPath $moved -Destination $zip }
}
Case 'incorrect local digest is rejected' {
    $spec = New-Spec; $spec.sha256='0' * 64
    Expect-Failure { Get-Dependency 'bad-local' $spec $fixture (New-Cache 'bad-local') -Offline } 'checksum mismatch'
}
Case 'missing local package without a URL fails' {
    $spec = New-Spec 'missing.zip'
    Expect-Failure { Get-Dependency 'missing-local' $spec $fixture (New-Cache 'missing-local') -Offline } 'Missing local dependency'
}
Case 'relative root cannot escape the cache' {
    $spec = New-Spec 'fixture.zip' '' '../..'
    Expect-Failure { Get-Dependency 'escape' $spec $fixture (New-Cache 'escape') -Offline } 'escapes extraction directory'
}
Case 'wrong package layout has no completion marker' {
    $cache = New-Cache 'wrong-layout'; $spec = New-Spec 'fixture.zip' '' 'not-in-archive'
    Expect-Failure { Get-Dependency 'wrong-layout' $spec $fixture $cache -Offline } 'Wrong relative_root'
    Assert-True (@(Get-ChildItem -LiteralPath $cache -File -Filter '.complete' -Recurse -Force).Count -eq 0) 'Invalid layout marked complete'
}
Case 'a tampered completion marker fails' {
    $stamp = Join-Path $localRoot '.complete'
    Set-Content -LiteralPath $stamp -Value ('0' * 64) -Encoding ASCII
    try { Expect-Failure { Get-Dependency 'fixture' $localSpec $fixture $localCache -Offline } 'Invalid cache completion marker' }
    finally { Set-Content -LiteralPath $stamp -Value $fixtureHash -Encoding ASCII }
}
Case 'download verifies, extracts, records source, and reuses cache' {
    Reset-DownloadMock
    $spec = New-Spec '' $privateUrl
    Add-Member -InputObject $spec -MemberType NoteProperty -Name archive_name -Value 'fixture.zip'
    $cache = New-Cache 'download-success'
    $result = Get-Dependency 'online' $spec $fixture $cache -DownloadTimeoutSeconds 7
    Assert-True (Test-Path -LiteralPath (Join-Path $result 'payload.txt')) 'Downloaded payload missing'
    Assert-True ($script:requestCalls.Count -eq 1 -and $script:requestCalls[0].timeout -eq 7) 'Request count or timeout is incorrect'
    $record = $script:dependencyRecords[$script:dependencyRecords.Count - 1]
    Assert-True ($record.source -eq 'download' -and $record.archive_sha256 -eq $fixtureHash) 'Actual download identity not recorded'
    $again = Get-Dependency 'online' $spec $fixture $cache -Offline
    Assert-True ($again -eq $result -and $script:requestCalls.Count -eq 1) 'Completed cache caused another request'
}
Case 'missing local package falls back to its configured HTTPS URL' {
    Reset-DownloadMock
    $spec = New-Spec 'absent.zip' 'https://example.invalid/fixture.zip'
    $result = Get-Dependency 'fallback' $spec $fixture (New-Cache 'fallback')
    Assert-True ((Test-Path -LiteralPath (Join-Path $result 'payload.txt')) -and $script:requestCalls.Count -eq 1) 'HTTPS fallback failed'
}
Case 'transient interruption retries successfully with bounded waits' {
    Reset-DownloadMock 2
    $spec = New-Spec '' 'https://example.invalid/fixture.zip'; $cache = New-Cache 'retry-success'
    $result = Get-Dependency 'retry' $spec $fixture $cache -DownloadAttempts 3
    Assert-True ((Test-Path -LiteralPath (Join-Path $result 'payload.txt')) -and $script:requestCalls.Count -eq 3) 'Transient retry did not recover'
    Assert-True ($script:sleepCalls.Count -eq 2) 'Wrong retry wait count'
    Assert-True (@(Get-ChildItem -LiteralPath $cache -File -Filter '*.partial').Count -eq 0) 'Recovered request left a partial'
}
Case 'persistent failure stops at its limit and leaves no accepted data' {
    Reset-DownloadMock 20
    $spec = New-Spec '' $privateUrl
    Add-Member -InputObject $spec -MemberType NoteProperty -Name archive_name -Value 'fixture.zip'
    $cache = New-Cache 'retry-limit'; $tlsBefore = [Net.ServicePointManager]::SecurityProtocol
    Expect-Failure { Get-Dependency 'limit' $spec $fixture $cache -DownloadAttempts 2 } 'Download failed for limit (attempt 2'
    Assert-True ($script:requestCalls.Count -eq 2 -and $script:sleepCalls.Count -eq 1) 'Retry limit exceeded'
    Assert-NoCommittedDownload $cache
    Assert-True ([Net.ServicePointManager]::SecurityProtocol -eq $tlsBefore) 'TLS setting was not restored'
}
Case 'permanent HTTP failure does not retry' {
    Reset-DownloadMock 20 403
    $spec = New-Spec '' 'https://example.invalid/fixture.zip'; $cache = New-Cache 'forbidden'
    Expect-Failure { Get-Dependency 'forbidden' $spec $fixture $cache -DownloadAttempts 3 } 'HTTP 403'
    Assert-True ($script:requestCalls.Count -eq 1 -and $script:sleepCalls.Count -eq 0) 'Permanent HTTP error retried'
    Assert-NoCommittedDownload $cache
}
Case 'HTTP throttling can retry and recover' {
    Reset-DownloadMock 1 429
    $spec = New-Spec '' 'https://example.invalid/fixture.zip'
    $result = Get-Dependency 'throttled' $spec $fixture (New-Cache 'throttled') -DownloadAttempts 2
    Assert-True ((Test-Path -LiteralPath (Join-Path $result 'payload.txt')) -and $script:requestCalls.Count -eq 2) '429 recovery failed'
}
Case 'downloaded bad digest is rejected without retries or partials' {
    Reset-DownloadMock 0 0 $true
    $spec = New-Spec '' 'https://example.invalid/fixture.zip'; $cache = New-Cache 'bad-download'
    Expect-Failure { Get-Dependency 'bad-download' $spec $fixture $cache } 'Downloaded dependency checksum mismatch'
    Assert-True ($script:requestCalls.Count -eq 1) 'Checksum failure should not retry'
    Assert-NoCommittedDownload $cache
}
Case 'offline miss makes no request' {
    Reset-DownloadMock
    $spec = New-Spec '' 'https://example.invalid/fixture.zip'; $cache = New-Cache 'offline-miss'
    Expect-Failure { Get-Dependency 'offline' $spec $fixture $cache -Offline } 'Offline dependency not cached'
    Assert-True ($script:requestCalls.Count -eq 0) 'Offline miss made a request'
    Assert-NoCommittedDownload $cache
}
Case 'offline verified archive cache works before extraction' {
    Reset-DownloadMock
    $spec = New-Spec '' 'https://example.invalid/fixture.zip'; $cache = New-Cache 'archive-cache'
    Copy-Item -LiteralPath $zip -Destination (Join-Path $cache "$fixtureHash-fixture.zip")
    $result = Get-Dependency 'archive-cache' $spec $fixture $cache -Offline
    Assert-True ((Test-Path -LiteralPath (Join-Path $result 'payload.txt')) -and $script:requestCalls.Count -eq 0) 'Archive cache failed offline'
}
Case 'cached archive digest mismatch is rejected' {
    Reset-DownloadMock
    $spec = New-Spec '' 'https://example.invalid/fixture.zip'; $cache = New-Cache 'bad-cache'
    Set-Content -LiteralPath (Join-Path $cache "$fixtureHash-fixture.zip") -Value 'bad cached archive'
    Expect-Failure { Get-Dependency 'bad-cache' $spec $fixture $cache -Offline } 'checksum mismatch'
    Assert-True ($script:requestCalls.Count -eq 0) 'Bad archive silently redownloaded'
}
Case 'archive filename cannot escape the cache or omit its format' {
    Reset-DownloadMock
    $spec = New-Spec '' $privateUrl
    Add-Member -InputObject $spec -MemberType NoteProperty -Name archive_name -Value '../fixture.zip'
    Expect-Failure { Get-Dependency 'bad-name' $spec $fixture (New-Cache 'bad-name') } 'Unsupported archive name'
    $spec.archive_name=''
    Expect-Failure { Get-Dependency 'no-extension' $spec $fixture (New-Cache 'no-extension') } 'Unsupported archive name'
    Assert-True ($script:requestCalls.Count -eq 0) 'Invalid name triggered a request'
}
Case 'download controls enforce finite supported values' {
    $spec = New-Spec '' 'https://example.invalid/fixture.zip'
    Expect-Failure { Get-Dependency 'bounds' $spec $fixture (New-Cache 'bounds') -DownloadAttempts 0 } 'DownloadAttempts'
    Expect-Failure { Get-Dependency 'bounds' $spec $fixture (New-Cache 'bounds') -DownloadTimeoutSeconds 0 } 'DownloadTimeoutSeconds'
}
Case 'WS63 URL override pins the actual archive identity' {
    $manifest = [pscustomobject]@{ws63_tools=(New-Spec)}
    Set-Ws63DownloadSource $manifest 'hoperun-app' '' $privateUrl $fixtureHash 'tools' 'fixture.zip'
    Assert-True ($manifest.ws63_tools.url -eq $privateUrl -and $manifest.ws63_tools.sha256 -eq $fixtureHash) 'WS63 override lost source or hash'
    Assert-True ($null -eq $manifest.ws63_tools.local_path -and $manifest.ws63_tools.relative_root -eq 'tools') 'WS63 override retained unrelated local package'
}
Case 'WS63 download parameters reject ambiguous or incomplete input' {
    $manifest = [pscustomobject]@{ws63_tools=(New-Spec)}
    Expect-Failure { Set-Ws63DownloadSource $manifest 'hoperun-app' '' $privateUrl '' } 'provided together'
    Expect-Failure { Set-Ws63DownloadSource $manifest 'hoperun-app' '' '' $fixtureHash } 'provided together'
    Expect-Failure { Set-Ws63DownloadSource $manifest 'hoperun-app' '' $privateUrl 'bad-hash' } 'provided together'
    Expect-Failure { Set-Ws63DownloadSource $manifest 'hoperun-app' 'existing-tools' $privateUrl $fixtureHash } 'not both'
    Expect-Failure { Set-Ws63DownloadSource $manifest 'hoperun-win' '' $privateUrl $fixtureHash } 'require Target hoperun-app'
    Expect-Failure { Set-Ws63DownloadSource $manifest 'hoperun-app' '' 'http://example.invalid/fixture.zip' $fixtureHash } 'absolute HTTPS'
}
Case 'download logs and dependency records omit signed URLs' {
    $logged = Get-Content -LiteralPath $log -Raw
    $recorded = $script:dependencyRecords | ConvertTo-Json -Depth 5
    Assert-True (!$logged.Contains('TEST_PRIVATE_TOKEN') -and !$recorded.Contains('TEST_PRIVATE_TOKEN')) 'Credential leaked into diagnostic output'
    Assert-True ($logged.Contains('attempt 2/2') -and $logged.Contains('download verified')) 'Download phase diagnostics missing'
}
Case 'native build warnings do not fail a successful command' {
    $nativeLog = Join-Path $fixture 'native.log'
    Invoke-BuildCommand $env:ComSpec @('/d','/c','echo warning 1>&2') $nativeLog
    Assert-True ((Get-Content -LiteralPath $nativeLog -Raw).Contains('warning')) 'Warning was not captured'
    Expect-Failure { Invoke-BuildCommand $env:ComSpec @('/d','/c','exit /b 7') $nativeLog } 'exit 7'
}
Case 'long ESP-IDF tools directory gets a reusable short junction' {
    . (Join-Path $PSScriptRoot '../scripts/esp-idf.ps1')
    $longRoot = Join-Path $fixture 'esp-idf-tool-path-fixture'
    $alias = Get-IdfShortToolsRoot $longRoot
    try {
        Assert-True ($alias.Length -le 40 -and $alias -ne $longRoot) 'Tools path was not shortened'
        Assert-True ((Get-Item -LiteralPath $alias).LinkType -eq 'Junction') 'Expected a directory junction'
        Set-Content -LiteralPath (Join-Path $longRoot 'marker.txt') -Value 'fixture'
        Assert-True (Test-Path -LiteralPath (Join-Path $alias 'marker.txt')) 'Short path did not reach the original directory'
        Assert-True ((Get-IdfShortToolsRoot $longRoot) -eq $alias) 'Existing junction was not reused'
    } finally {
        # Delete the directory entry only; keep the original fixture intact.
        [IO.Directory]::Delete($alias, $false)
    }
    Assert-True (Test-Path -LiteralPath (Join-Path $longRoot 'marker.txt')) 'Original tools directory was removed'
}
Write-Output "Dependency tests passed: $script:caseCount cases on PowerShell $($PSVersionTable.PSVersion). Fixtures: $fixture"
