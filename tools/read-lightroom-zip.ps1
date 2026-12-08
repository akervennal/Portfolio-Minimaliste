# Usage: tools\read-lightroom-zip.ps1 <zip from Lightroom> (then tools\build-photo-info.ps1)
param([string]$Zip, [string]$CacheFile = (Join-Path (Split-Path $PSScriptRoot -Parent) ".lightroom-exif.json"))
# Reads the shooting data of every photo inside a Lightroom zip, without
# extracting it, and adds it to a JSON cache keyed by file name + date.
# JPEG: through System.Drawing. NEF (Nikon RAW): it's a TIFF, read by hand.
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.IO.Compression.FileSystem

$cache = @{}
if (Test-Path $CacheFile) {
  (Get-Content $CacheFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $cache[$_.Name] = $_.Value }
}

# 16x16 average hash: tells the same photo apart whatever its size.
function Get-Hash($img) {
  $small = New-Object System.Drawing.Bitmap 16, 16
  $g = [System.Drawing.Graphics]::FromImage($small)
  $g.InterpolationMode = "HighQualityBilinear"
  $g.DrawImage($img, 0, 0, 16, 16); $g.Dispose()
  $px = foreach ($y in 0..15) { foreach ($x in 0..15) { $c = $small.GetPixel($x, $y); 0.299 * $c.R + 0.587 * $c.G + 0.114 * $c.B } }
  $small.Dispose()
  $avg = ($px | Measure-Object -Average).Average
  -join ($px | ForEach-Object { if ($_ -ge $avg) { "1" } else { "0" } })
}

function Format-Exposure($exp) {
  if (-not $exp) { return $null }
  if ($exp -lt 1) { "1/" + [math]::Round(1 / $exp) } else { "" + [math]::Round($exp, 1) }
}

# --- TIFF reader for NEF --------------------------------------------------
$script:b = $null; $script:big = $false
function U16($o) { if ($script:big) { ([int]$script:b[$o] -shl 8) -bor $script:b[$o + 1] } else { [BitConverter]::ToUInt16($script:b, $o) } }
function U32($o) {
  if ($script:big) { [uint32](([uint64]$script:b[$o] -shl 24) -bor ([uint64]$script:b[$o + 1] -shl 16) -bor ([uint64]$script:b[$o + 2] -shl 8) -bor $script:b[$o + 3]) }
  else { [BitConverter]::ToUInt32($script:b, $o) }
}
$typeSize = @{ 1 = 1; 2 = 1; 3 = 2; 4 = 4; 5 = 8; 7 = 1; 9 = 4; 10 = 8 }
# Returns tag -> @{type; count; at} for one IFD (at = where the value lives).
function Read-Ifd($off) {
  $tags = @{}
  $n = U16 $off
  for ($k = 0; $k -lt $n; $k++) {
    $e = $off + 2 + 12 * $k
    $type = [int](U16 ($e + 2)); $count = U32 ($e + 4)
    $size = $typeSize[$type]
    if (-not $size) { $size = 1 }
    $at = $e + 8
    if ($size * $count -gt 4) { $at = U32 ($e + 8) }
    $tags[[int](U16 $e)] = @{ type = $type; count = $count; at = $at }
  }
  $tags
}
function Tag-Ascii($t, $id) { $x = $t[$id]; if ($x) { ([Text.Encoding]::ASCII.GetString($script:b, $x.at, $x.count)).Trim([char]0).Trim() } }
function Tag-Rational($t, $id) { $x = $t[$id]; if ($x) { $d = U32 ($x.at + 4); if ($d) { (U32 $x.at) / $d } } }
function Tag-Int($t, $id) { $x = $t[$id]; if ($x) { if ($x.type -eq 3) { U16 $x.at } else { U32 $x.at } } }

function Read-Nef([byte[]]$bytes) {
  $script:b = $bytes; $script:big = ($bytes[0] -eq 0x4D)
  $ifd0 = Read-Ifd (U32 4)
  $exif = @{}
  if ($ifd0[0x8769]) { $exif = Read-Ifd (U32 $ifd0[0x8769].at) }
  # Nikon keeps the lens in its maker note: "Nikon\0", 4 bytes, then a TIFF
  # of its own whose offsets count from its header. Tag 0x0084 is the lens
  # range: min/max focal, then the widest aperture at each end.
  $lensRange = $null
  $mn = $exif[0x927C]
  if ($mn -and [Text.Encoding]::ASCII.GetString($bytes, $mn.at, 5) -eq "Nikon") {
    $base = $mn.at + 10
    $outerBig = $script:big
    $script:big = ($bytes[$base] -eq 0x4D)
    $n = U16 ($base + (U32 ($base + 4)))
    $ifd = $base + (U32 ($base + 4))
    for ($k = 0; $k -lt $n; $k++) {
      $e = $ifd + 2 + 12 * $k
      if ((U16 $e) -eq 0x0084) {
        $at = $base + (U32 ($e + 8))
        $v = 0..3 | ForEach-Object { $d = U32 ($at + 8 * $_ + 4); if ($d) { (U32 ($at + 8 * $_)) / $d } else { 0 } }
        $lensRange = $v
      }
    }
    $script:big = $outerBig
  }
  # The largest embedded JPEG preview, for the image hash.
  $best = $null
  if ($ifd0[0x014A]) {
    for ($k = 0; $k -lt $ifd0[0x014A].count; $k++) {
      $sub = Read-Ifd (U32 ($ifd0[0x014A].at + 4 * $k))
      $start = Tag-Int $sub 0x0201; $len = Tag-Int $sub 0x0202
      if ($start -and $len -and (-not $best -or $len -gt $best[1])) { $best = @($start, $len) }
    }
  }
  $hash = $null; $w = $null; $h = $null
  if ($best) {
    try {
      $ms = New-Object IO.MemoryStream($bytes, [int]$best[0], [int]$best[1])
      $img = [System.Drawing.Image]::FromStream($ms)
      $hash = Get-Hash $img; $w = $img.Width; $h = $img.Height
      $img.Dispose(); $ms.Dispose()
    } catch {}
  }
  [ordered]@{
    date     = Tag-Ascii $exif 0x9003
    camera   = Tag-Ascii $ifd0 0x0110
    lens     = Tag-Ascii $exif 0xA434
    lensRange = $lensRange
    focal    = Tag-Rational $exif 0x920A
    focal35  = Tag-Int $exif 0xA405
    aperture = Tag-Rational $exif 0x829D
    exposure = Format-Exposure (Tag-Rational $exif 0x829A)
    iso      = Tag-Int $exif 0x8827
    width    = $w
    height   = $h
    hash     = $hash
  }
}

function Read-Jpeg([byte[]]$bytes) {
  $ms = New-Object IO.MemoryStream(, $bytes)
  $img = [System.Drawing.Image]::FromStream($ms, $false, $false)
  $ids = $img.PropertyIdList
  $a = { param($id) if ($ids -contains $id) { ([Text.Encoding]::ASCII.GetString($img.GetPropertyItem($id).Value)).Trim([char]0).Trim() } }
  $r = { param($id) if ($ids -contains $id) { $v = $img.GetPropertyItem($id).Value; $d = [BitConverter]::ToUInt32($v, 4); if ($d) { [BitConverter]::ToUInt32($v, 0) / $d } } }
  $iso = $null
  if ($ids -contains 0x8827) { $iso = [BitConverter]::ToUInt16($img.GetPropertyItem(0x8827).Value, 0) }
  $rec = [ordered]@{
    date     = & $a 0x9003
    camera   = & $a 0x0110
    lens     = & $a 0xA434
    focal    = & $r 0x920A
    focal35  = $(if ($ids -contains 0xA405) { [BitConverter]::ToUInt16($img.GetPropertyItem(0xA405).Value, 0) })
    aperture = & $r 0x829D
    exposure = Format-Exposure (& $r 0x829A)
    iso      = $iso
    width    = $img.Width
    height   = $img.Height
    hash     = Get-Hash $img
  }
  $img.Dispose(); $ms.Dispose()
  $rec
}

$archive = [IO.Compression.ZipFile]::OpenRead($Zip)
$added = 0; $noData = 0; $skipped = 0
foreach ($e in $archive.Entries) {
  $ext = [IO.Path]::GetExtension($e.Name).ToLower()
  if ($ext -notin ".jpg", ".jpeg", ".nef") { if ($e.Name) { $skipped++ }; continue }
  $ms = New-Object IO.MemoryStream
  $s = $e.Open(); $s.CopyTo($ms); $s.Close()
  $bytes = $ms.ToArray(); $ms.Dispose()
  try {
    if ($ext -eq ".nef") { $rec = Read-Nef $bytes } else { $rec = Read-Jpeg $bytes }
  } catch {
    "  illisible: $($e.Name) ($($_.Exception.Message))"; continue
  }
  $rec.Insert(0, "file", $e.Name)
  if (-not $rec.camera) { $noData++ }
  $cache["$($e.Name)|$($rec.date)"] = $rec
  $added++
}
$archive.Dispose()
$cache | ConvertTo-Json -Depth 3 | Set-Content $CacheFile -Encoding utf8
"Lues: $added photos ($noData sans infos, $skipped autres fichiers ignores). Total en reserve: $($cache.Count)."
