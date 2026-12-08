# Builds photo-info.js, the shooting data of every photo on the site, from
# .lightroom-exif.json (filled from Lightroom downloads, kept out of git).
#
# A site photo is matched to its Lightroom file by name ("1-MEL_6345.jpg"
# and "1-MEL_6345.NEF"), then by camera number alone ("MEL_6345"), and for
# the photos with no number, by comparing the images themselves.
#
#   powershell -ExecutionPolicy Bypass -File tools\build-photo-info.ps1
Add-Type -AssemblyName System.Drawing
$root = Split-Path $PSScriptRoot -Parent
Set-Location $root

$records = @((Get-Content ".lightroom-exif.json" -Raw | ConvertFrom-Json).PSObject.Properties.Value)
$byName = @{}; $byNumber = @{}
foreach ($r in $records) {
  $byName[[IO.Path]::GetFileNameWithoutExtension($r.file).ToLower()] = $r
  # Every file with that camera number: the same photo downloaded twice,
  # or another one 10,000 shots apart. Sorted out per site photo below.
  if ($r.file -match '(MEL|IMG|DSC)_\d+') {
    $n = $matches[0].ToUpper()
    if (-not $byNumber[$n]) { $byNumber[$n] = New-Object System.Collections.ArrayList }
    [void]$byNumber[$n].Add($r)
  }
}

# Sensor crop factor, for files that don't carry the 24x36 equivalent.
$cropFactor = @{ "NIKON D7500" = 1.5 }

# Lens names as in the gear list of the About page.
function Get-LensName($r) {
  $range = @($r.lensRange)
  if ($range.Count -lt 4 -and $r.lens -match '([\d.]+)(?:-([\d.]+))?\s*mm\s*f/([\d.]+)(?:-([\d.]+))?') {
    $range = @([double]$matches[1], [double]$(if ($matches[2]) { $matches[2] } else { $matches[1] }), [double]$matches[3], [double]$(if ($matches[4]) { $matches[4] } else { $matches[3] }))
  }
  if ($range.Count -ge 4 -and $range[0]) {
    $key = "{0}-{1}-{2}" -f [math]::Round($range[0]), [math]::Round($range[1]), [math]::Round($range[2], 1)
    switch ($key) {
      "18-35-1.8" { return "Sigma 18-35mm f/1.8" }
      "50-50-1.8" { return "Nikkor 50mm f/1.8G" }
      "28-70-3.5" { return "Nikkor 28-70mm f/3.5-4.5D" }
      "20-35-2.8" { return "Nikkor 20-35mm f/2.8D" }
      # exact names, from the few files where Lightroom wrote them in full
      "18-55-3.5" { return "Nikkor 18-55mm f/3.5-5.6G VR" }
      "18-135-3.5" { return "Nikkor 18-135mm f/3.5-5.6G ED" }
    }
    $f = if ($range[0] -eq $range[1]) { "$([math]::Round($range[0]))mm" } else { "$([math]::Round($range[0]))-$([math]::Round($range[1]))mm" }
    $wide = [math]::Round($range[2], 1); $long = [math]::Round($range[3], 1)
    $ap = if ($long -and $long -ne $wide) { "f/$wide-$long" } else { "f/$wide" }
    return "$f $ap"
  }
  if ($r.lens) { return $r.lens }
  return $null
}

function Get-Hash($path) {
  try { $img = [System.Drawing.Image]::FromFile($path) } catch { return $null }
  $small = New-Object System.Drawing.Bitmap 16, 16
  $g = [System.Drawing.Graphics]::FromImage($small)
  $g.InterpolationMode = "HighQualityBilinear"
  $g.DrawImage($img, 0, 0, 16, 16); $g.Dispose(); $img.Dispose()
  $px = foreach ($y in 0..15) { foreach ($x in 0..15) { $c = $small.GetPixel($x, $y); 0.299 * $c.R + 0.587 * $c.G + 0.114 * $c.B } }
  $small.Dispose()
  $avg = ($px | Measure-Object -Average).Average
  -join ($px | ForEach-Object { if ($_ -ge $avg) { "1" } else { "0" } })
}
function Get-Distance($a, $b) { $d = 0; for ($i = 0; $i -lt 256; $i++) { if ($a[$i] -ne $b[$i]) { $d++ } }; $d }

# The same photo can come twice (downloaded in two albums): same camera
# number, same second. Counted once when telling photos apart.
function Get-ShotId($r) { if ($r.file -match '(MEL|IMG|DSC)_\d+') { $matches[0].ToUpper() + "|" + $r.date } else { $r.file } }

$hashOf = @{}
function Get-SiteHash($f) {
  if (-not $hashOf.ContainsKey($f.FullName)) { $hashOf[$f.FullName] = Get-Hash $f.FullName }
  $hashOf[$f.FullName]
}

# The year in an album's folder name, if any.
function Get-FolderYear($f) { if ($f.Directory.Name -match '(19|20)\d\d') { $matches[0] } else { $null } }

# A site photo's Lightroom file, by its name or its camera number. The
# camera counts to 9999 and starts again: the same number comes back every
# 10,000 shots. Measured: wrong candidates 72 and more apart, right ones 45
# at most, the same image 8 at most. So, in that order:
#  - the same image (8 at most) is the one, whatever its date: a folder's
#    year can be off (24h du Mans "2025", shot in June 2024);
#  - else one from the album's year, when the folder has one: the same
#    number in the same year is the same photo, however it was cropped;
#  - else, with no year to go by, one that looks like it (60 at most).
function Find-Record($f) {
  $num = if ($f.Name -match '(MEL|IMG|DSC)_\d+') { $matches[0].ToUpper() } else { $null }
  $cands = @()
  $named = $byName[[IO.Path]::GetFileNameWithoutExtension($f.Name).ToLower()]
  if ($named) { $cands += $named }
  if ($num -and $byNumber[$num]) { $cands += @($byNumber[$num]) }
  if (-not $cands.Count) { return $null }
  $h = Get-SiteHash $f
  if ($h) {
    $best = $cands | Where-Object { $_.hash } | ForEach-Object { [pscustomobject]@{ r = $_; d = (Get-Distance $h $_.hash) } } | Sort-Object d | Select-Object -First 1
    if ($best -and $best.d -le 8) { return $best.r }
  }
  $year = Get-FolderYear $f
  if ($year) {
    $inYear = @($cands | Where-Object { $_.date -and $_.date.StartsWith($year) } | Sort-Object { Get-ShotId $_ } -Unique)
    if ($inYear.Count -eq 1) { return $inYear[0] }
    return $null
  }
  if ($best -and $best.d -le 60) { return $best.r }
  if ($named -and -not $named.hash) { return $named }
  return $null
}

$info = [ordered]@{}
$byHash = 0; $missing = @()
$site = Get-ChildItem images -Recurse -File -Include *.jpg, *.jpeg, *.png | Where-Object { $_.FullName -notmatch '[\\/]images[\\/]og\.jpg$' } | Sort-Object FullName

# Shots already claimed by a site photo's name or number: an unnamed photo
# can't be one of those.
$found = @{}; $claimed = @{}
foreach ($f in $site) {
  $c = Find-Record $f
  if ($c) { $found[$f.FullName] = $c; $claimed[(Get-ShotId $c)] = $true }
}
$seen = @{}
$free = @($records | Where-Object { $_.hash -and -not $claimed[(Get-ShotId $_)] } | Where-Object { $id = Get-ShotId $_; if ($seen[$id]) { $false } else { $seen[$id] = $true; $true } })

foreach ($f in $site) {
  $rel = ($f.FullName.Substring($root.Length + 1) -replace '\\', '/').Normalize([Text.NormalizationForm]::FormC)
  $r = $found[$f.FullName]
  if (-not $r -and $f.Name -notmatch '(MEL|IMG|DSC)_\d+' -and $free.Count) {
    # No number in the name: the closest image of the album's year, only if
    # it's very close and clearly closer than the next one, or identical
    # (a burst: the next frame looks almost the same, with the same
    # settings). The RAW previews don't carry the Lightroom edits, so a
    # loose match would be a wrong one.
    $h = Get-SiteHash $f
    $year = Get-FolderYear $f
    $pool = if ($year) { @($free | Where-Object { $_.date -and $_.date.StartsWith($year) }) } else { $free }
    if ($h -and $pool.Count) {
      $ranked = $pool | ForEach-Object { [pscustomobject]@{ r = $_; d = (Get-Distance $h $_.hash) } } | Sort-Object d | Select-Object -First 2
      $gap = if (@($ranked).Count -gt 1) { $ranked[1].d - $ranked[0].d } else { 99 }
      if (($ranked[0].d -le 12 -and $gap -ge 10) -or ($ranked[0].d -le 1 -and $gap -ge 2)) { $r = $ranked[0].r; $byHash++; "  par l'image: $rel -> $($r.file) (écart $($ranked[0].d))" }
    }
  }
  if (-not $r -or -not $r.exposure) { $missing += $rel; continue }
  # 24x36 equivalent: what the framing actually looks like. Written by the
  # camera in the RAW; otherwise from the sensor's crop factor.
  $focal35 = $r.focal35
  if (-not $focal35 -and $r.focal -and $cropFactor[$r.camera]) { $focal35 = [math]::Round([double]$r.focal * $cropFactor[$r.camera]) }
  $info[$rel] = [ordered]@{
    lens     = Get-LensName $r
    focal    = [math]::Round([double]$r.focal)
    focal35  = $focal35
    aperture = [math]::Round([double]$r.aperture, 1)
    exposure = $r.exposure
    iso      = $r.iso
  }
}

$json = $info | ConvertTo-Json -Depth 3 -Compress
$text = "// Shooting data of the photos, by path. Built by tools/build-photo-info.ps1`n// from the Lightroom originals: do not edit by hand.`nvar PHOTO_INFO = $json;`n"
[IO.File]::WriteAllText("$root\photo-info.js", $text, (New-Object Text.UTF8Encoding $false))
"photo-info.js: $($info.Count) photos avec réglages (dont $byHash retrouvées par l'image), $($missing.Count) sans."
$missing | Group-Object { ($_ -split '/')[1] } | Sort-Object Count -Descending | ForEach-Object { "  sans réglages: {0} ({1})" -f $_.Name, $_.Count }
