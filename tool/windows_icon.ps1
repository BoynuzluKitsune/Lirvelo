$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationCore, PresentationFramework, WindowsBase

$repoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $repoRoot

[xml]$svg = Get-Content 'assets/icon/logo.svg' -Raw
$upperData = $svg.svg.path[0].d
$lowerData = $svg.svg.path[1].d
$upperColor = [Windows.Media.ColorConverter]::ConvertFromString($svg.svg.path[0].fill)
$lowerColor = [Windows.Media.ColorConverter]::ConvertFromString($svg.svg.path[1].fill)

function Render-AppIconTile([int]$size) {
    $visual = [Windows.Media.DrawingVisual]::new()
    [Windows.Media.RenderOptions]::SetBitmapScalingMode($visual, [Windows.Media.BitmapScalingMode]::HighQuality)
    [Windows.Media.RenderOptions]::SetEdgeMode($visual, [Windows.Media.EdgeMode]::Unspecified)

    $ctx = $visual.RenderOpen()
    $ctx.PushTransform([Windows.Media.ScaleTransform]::new($size / 512.0, $size / 512.0))

    # Both desktop and legacy Android tiles use the SVG viewport and fill.
    $background = [Windows.Media.ColorConverter]::ConvertFromString($svg.svg.rect.fill)
    $brush = [Windows.Media.SolidColorBrush]::new($background)
    $ctx.DrawRoundedRectangle($brush, $null, [Windows.Rect]::new(0, 0, 512, 512), 112, 112)

    $ctx.DrawGeometry([Windows.Media.SolidColorBrush]::new($upperColor), $null, [Windows.Media.Geometry]::Parse($upperData))
    $ctx.DrawGeometry([Windows.Media.SolidColorBrush]::new($lowerColor), $null, [Windows.Media.Geometry]::Parse($lowerData))

    $ctx.Pop()
    $ctx.Close()

    $bmp = [Windows.Media.Imaging.RenderTargetBitmap]::new($size, $size, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($visual)
    return $bmp
}

$densities = @{mdpi=48; hdpi=72; xhdpi=96; xxhdpi=144; xxxhdpi=192}
foreach ($density in $densities.Keys) {
    $bmp = Render-AppIconTile $densities[$density]
    $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $path = Join-Path $repoRoot "android/app/src/main/res/mipmap-$density/ic_launcher.png"
    $file = [IO.File]::Create($path)
    try { $encoder.Save($file) } finally { $file.Dispose() }
}

$sizes = @(16, 20, 24, 32, 40, 48, 64, 96, 128, 256)
$images = @()
foreach ($size in $sizes) {
    $bmp = Render-AppIconTile $size
    $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $buf = [IO.MemoryStream]::new()
    $encoder.Save($buf)
    $images += ,($buf.ToArray())
}

$stream = [IO.MemoryStream]::new()
$writer = [IO.BinaryWriter]::new($stream)
$writer.Write([uint16]0)
$writer.Write([uint16]1)
$writer.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $dimByte = if ($sizes[$i] -ge 256) { 0 } else { [byte]$sizes[$i] }
    $writer.Write([byte]$dimByte)
    $writer.Write([byte]$dimByte)
    $writer.Write([uint16]0)
    $writer.Write([uint16]1)
    $writer.Write([uint16]32)
    $writer.Write([uint32]$images[$i].Length)
    $writer.Write([uint32]$offset)
    $offset += $images[$i].Length
}
foreach ($img in $images) { $writer.Write([byte[]]$img) }
[IO.File]::WriteAllBytes((Join-Path $repoRoot 'windows/runner/resources/app_icon.ico'), $stream.ToArray())

Write-Host 'Generated app_icon.ico successfully.'
