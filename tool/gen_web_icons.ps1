# 从图标源图生成 Web 端 favicon 资产（16/32/48 PNG + 多尺寸 ico + iOS 180）
#
# 源图默认取仓库已提交的站点图标 web/icons/Icon-512.png；
# 换图标时也可指向任意方形大图：pwsh -File tool/gen_web_icons.ps1 -Master 'assets\icon\xxx.png'
#
# 生成物：
#   web/favicon-16.png / favicon-32.png / favicon-48.png
#   web/favicon.ico            16/32/48 多尺寸（PNG 内嵌，Vista 及以上均支持）
#   web/apple-touch-icon.png   180×180（iOS 添加到主屏幕）
#
# 注意：换了图标后记得同时把 web/index.html 里 favicon 的 ?v= 和 web/sw.js 的
#      CACHE_NAME 各 +1，否则浏览器 / Service Worker 会继续用旧图。

param(
    [string]$Master = 'web\icons\Icon-512.png'
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$repoRoot = Split-Path -Parent $PSScriptRoot
$masterPath = if ([System.IO.Path]::IsPathRooted($Master)) { $Master } else { Join-Path $repoRoot $Master }
if (-not (Test-Path -LiteralPath $masterPath)) { throw "找不到图标母版：$masterPath" }

$webDir = Join-Path $repoRoot 'web'
$iconsDir = Join-Path $webDir 'icons'

$masterImage = [System.Drawing.Image]::FromFile($masterPath)

function Save-Resized {
    param(
        [Parameter(Mandatory = $true)] $src,
        [Parameter(Mandatory = $true)] [int]$size,
        [Parameter(Mandatory = $true)] [string]$outPath
    )
    $bmp = New-Object System.Drawing.Bitmap($size, $size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
    $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
    $g.DrawImage($src, (New-Object System.Drawing.Rectangle(0, 0, $size, $size)))
    $g.Dispose()
    $bmp.Save($outPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
}

# ---- favicon PNG ----
foreach ($s in @(
    @{ Size = 16; Name = 'favicon-16.png' },
    @{ Size = 32; Name = 'favicon-32.png' },
    @{ Size = 48; Name = 'favicon-48.png' },
    @{ Size = 180; Name = 'apple-touch-icon.png' }
)) {
    Save-Resized $masterImage $s.Size (Join-Path $webDir $s.Name)
    Write-Host ("生成 {0} ({1}×{1})" -f $s.Name, $s.Size)
}

# PWA 图标（web/icons/Icon-*.png）与 favicon.png 由图标源流水线维护，这里不改动

# ---- favicon.ico：多尺寸 PNG 打包 ----
$icoSizes = @(16, 32, 48)
$pngs = @()
foreach ($size in $icoSizes) {
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("kele-ico-$size.png")
    Save-Resized $masterImage $size $tmp
    $pngs += , @($size, [System.IO.File]::ReadAllBytes($tmp))
    Remove-Item -LiteralPath $tmp -Force
}
$masterImage.Dispose()

$icoPath = Join-Path $webDir 'favicon.ico'
$fs = [System.IO.File]::Create($icoPath)
$bw = New-Object System.IO.BinaryWriter($fs)
$bw.Write([UInt16]0)            # reserved
$bw.Write([UInt16]1)            # type = icon
$bw.Write([UInt16]$pngs.Count)  # image count

$offset = 6 + 16 * $pngs.Count
foreach ($entry in $pngs) {
    $dim = if ($entry[0] -ge 256) { 0 } else { $entry[0] }
    $data = $entry[1]
    $bw.Write([Byte]$dim)
    $bw.Write([Byte]$dim)
    $bw.Write([Byte]0)          # palette
    $bw.Write([Byte]0)          # reserved
    $bw.Write([UInt16]1)        # planes
    $bw.Write([UInt16]32)       # bpp
    $bw.Write([UInt32]$data.Length)
    $bw.Write([UInt32]$offset)
    $offset += $data.Length
}
foreach ($entry in $pngs) { $bw.Write($entry[1]) }
$bw.Flush(); $bw.Close(); $fs.Close()
Write-Host '生成 favicon.ico (16/32/48)'
Write-Host "完成，母版：$masterPath"

