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

    $pad = if ($size -le 32) { 12.0 } else { 20.0 }
    $tileSize = 512.0 - ($pad * 2.0)
    $radius = 112.0

    $bgBrush = [Windows.Media.LinearGradientBrush]::new(
        [Windows.Media.Color]::FromRgb(20, 34, 46),
        [Windows.Media.Color]::FromRgb(9, 15, 21),
        [Windows.Point]::new(0, 0),
        [Windows.Point]::new(0, 1)
    )
    $rimPen = [Windows.Media.Pen]::new(
        [Windows.Media.SolidColorBrush]::new([Windows.Media.Color]::FromArgb(72, 125, 211, 252)),
        $(if ($size -le 32) { 10.0 } else { 4.0 })
    )
    $ctx.DrawRoundedRectangle($bgBrush, $rimPen, [Windows.Rect]::new($pad, $pad, $tileSize, $tileSize), $radius, $radius)

    # Subtle upper ambient sheen inside the squircle
    $glowBrush = [Windows.Media.RadialGradientBrush]::new(
        [Windows.Media.Color]::FromArgb(46, 125, 211, 252),
        [Windows.Media.Color]::FromArgb(0, 125, 211, 252)
    )
    $glowBrush.GradientOrigin = [Windows.Point]::new(0.65, 0.22)
    $glowBrush.Center = [Windows.Point]::new(0.65, 0.22)
    $glowBrush.RadiusX = 0.72
    $glowBrush.RadiusY = 0.72
    $ctx.DrawRoundedRectangle($glowBrush, $null, [Windows.Rect]::new($pad, $pad, $tileSize, $tileSize), $radius, $radius)

    # Scale Phase-S mark slightly larger so it stays sharp at 16px-32px
    $markScale = if ($size -le 32) { 1.34 } else { 1.24 }
    $ctx.PushTransform([Windows.Media.TranslateTransform]::new(256.0, 256.0))
    $ctx.PushTransform([Windows.Media.ScaleTransform]::new($markScale, $markScale))
    $ctx.PushTransform([Windows.Media.TranslateTransform]::new(-256.0, -256.0))

    $ctx.DrawGeometry([Windows.Media.SolidColorBrush]::new($upperColor), $null, [Windows.Media.Geometry]::Parse($upperData))
    $ctx.DrawGeometry([Windows.Media.SolidColorBrush]::new($lowerColor), $null, [Windows.Media.Geometry]::Parse($lowerData))

    $ctx.Pop()
    $ctx.Pop()
    $ctx.Pop()
    $ctx.Pop()
    $ctx.Close()

    $bmp = [Windows.Media.Imaging.RenderTargetBitmap]::new($size, $size, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($visual)
    return $bmp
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
