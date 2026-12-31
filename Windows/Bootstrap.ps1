# Windows-only equivalent of the macOS bootstrap, with the same upstream revisions and checksums.
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$EngineRevision = 'c2e03f26442ab2e4b9e14c3919a85eede2f86d84'
$ModelRevision = '0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239'
$Vendor = Join-Path $Root 'Vendor/tinyasr-windows'
$Assets = Join-Path $Root '.assets'
$Native = Join-Path $PSScriptRoot '.native'
New-Item -ItemType Directory -Force -Path $Vendor,$Assets,$Native | Out-Null

function Invoke-CheckedNative {
    param([string]$Command, [string[]]$Arguments)
    & $Command @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Command exited with code $LASTEXITCODE" }
}
if (-not (Test-Path (Join-Path $Vendor '.git'))) {
    Invoke-CheckedNative git @('-C',$Vendor,'init')
    Invoke-CheckedNative git @('-C',$Vendor,'remote','add','origin','https://github.com/dkaraush/tinyasr.git')
    Invoke-CheckedNative git @('-C',$Vendor,'sparse-checkout','init','--cone')
    Invoke-CheckedNative git @('-C',$Vendor,'sparse-checkout','set','src','include')
    Invoke-CheckedNative git @('-C',$Vendor,'fetch','--depth','1','--filter=blob:none','origin',$EngineRevision)
    Invoke-CheckedNative git @('-C',$Vendor,'checkout','--detach','FETCH_HEAD')
}
$actualRevision = (& git -C $Vendor rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0 -or $actualRevision -ne $EngineRevision) { throw 'TinyASR revision does not match the pinned revision.' }
if (& git -C $Vendor status --porcelain --untracked-files=no) { throw 'TinyASR source has local modifications.' }
Push-Location $Vendor
try {
    Invoke-CheckedNative cargo @('rustc','--release','--offline','--target','x86_64-pc-windows-msvc','--lib','--features','c-api','--crate-type','cdylib')
} finally { Pop-Location }
Copy-Item -Force (Join-Path $Vendor 'target/x86_64-pc-windows-msvc/release/tinyasr.dll') (Join-Path $Native 'tinyasr.dll')
Copy-Item -Force (Join-Path $Vendor 'LICENSE') (Join-Path $Native 'TinyASR-LICENSE.txt')

$Models = @(
    @{ Name='en-es-it-pt.tzf.gz'; Hash='7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20' },
    @{ Name='silero_vad.onnx.gz'; Hash='4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13' },
    @{ Name='tinypar.tpar.gz'; Hash='cc84c450dd4e4fd84932e09f1e4154cced22ce2026a2e949d26ceeca072a4d50' }
)
foreach ($Model in $Models) {
    $Archive = Join-Path $Assets $Model.Name
    if (!(Test-Path $Archive) -or (Get-FileHash $Archive -Algorithm SHA256).Hash.ToLowerInvariant() -ne $Model.Hash) {
        $Url = "https://huggingface.co/TelegramMessenger/TinyASR/resolve/$ModelRevision/models/$($Model.Name)"
        $Partial = "$Archive.part"
        Write-Host "Downloading official TinyASR model: $($Model.Name)"
        Invoke-WebRequest -Uri $Url -OutFile $Partial
        if ((Get-FileHash $Partial -Algorithm SHA256).Hash.ToLowerInvariant() -ne $Model.Hash) {
            Remove-Item $Partial
            throw "Model SHA-256 mismatch: $($Model.Name)"
        }
        Move-Item -Force $Partial $Archive
    }
    Write-Host "Verified SHA-256: $($Model.Name)"
    $Output = Join-Path $Assets ($Model.Name -replace '\.gz$','')
    $SourceStream = [System.IO.File]::OpenRead($Archive)
    try {
        $Gzip = [System.IO.Compression.GZipStream]::new($SourceStream,[System.IO.Compression.CompressionMode]::Decompress)
        try {
            $Destination = [System.IO.File]::Create("$Output.part")
            try { $Gzip.CopyTo($Destination) } finally { $Destination.Dispose() }
        } finally { $Gzip.Dispose() }
    } finally { $SourceStream.Dispose() }
    Move-Item -Force "$Output.part" $Output
}
Write-Host 'TinyASR x64 engine and three verified model files ready.'
