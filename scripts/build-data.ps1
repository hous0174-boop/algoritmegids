<#
  Algoritmegids – data ophalen uit open bronnen.
  1. Algoritmeregister (algoritmes.overheid.nl, open API)  -> data/register.json + data/detail/NN.json
  2. Rechtspraak open data (data.rechtspraak.nl)          -> data/uitspraken.json
  3. Kerngegevens en datum                                 -> data/meta.json

  Gebruik:  powershell -ExecutionPolicy Bypass -File scripts/build-data.ps1 [-Vanaf 2024-08-01] [-AlleenRegister] [-AlleenUitspraken]
  Draai dagelijks om de site bij te werken. Uitspraken worden incrementeel bijgewerkt.
#>
param([string]$Vanaf = "2024-08-01", [switch]$AlleenRegister, [switch]$AlleenUitspraken)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$root = Split-Path $PSScriptRoot -Parent
$out  = Join-Path $root "data"
New-Item -ItemType Directory -Force $out, (Join-Path $out "detail") | Out-Null
$UA   = "AlgoritmegidsDataBuild/1.0 (open-data script)"
$utf8 = New-Object System.Text.UTF8Encoding($false)
function Save-Json($path, $obj){ [IO.File]::WriteAllText($path, ($obj | ConvertTo-Json -Depth 6 -Compress), $utf8) }
function Get-Text($url){ $wc = New-Object Net.WebClient; $wc.Encoding = [Text.Encoding]::UTF8; $wc.Headers.Add("User-Agent", $UA); $s = $wc.DownloadString($url); return $s.TrimStart([char]0xFEFF) }
function Clip([string]$s, [int]$n){ if(-not $s){ return "" }; $s = ($s -replace '\s+', ' ').Trim(); if($s.Length -le $n){ return $s }; return $s.Substring(0, $n).TrimEnd() + "…" }
$metaPad = Join-Path $out "meta.json"
$meta = if(Test-Path $metaPad){ Get-Content $metaPad -Raw -Encoding UTF8 | ConvertFrom-Json } else { [pscustomobject]@{} }
function Set-Meta($k, $v){ $meta | Add-Member -NotePropertyName $k -NotePropertyValue $v -Force }

# ---------- 1. Algoritmeregister ----------
if(-not $AlleenUitspraken){
  Write-Output "Register downloaden…"
  $csv = Join-Path $env:TEMP "algoritmeregister.csv"
  Invoke-WebRequest "https://algoritmes.overheid.nl/api/downloads/NLD?filetype=csv" -UserAgent $UA -UseBasicParsing -TimeoutSec 300 -OutFile $csv
  $rows = Import-Csv $csv -Encoding UTF8
  $soortVan = @{ gm="Gemeente"; pv="Provincie"; ws="Waterschap"; zb="Zelfstandig bestuursorgaan"; mnre="Rijksoverheid"; so="Samenwerkingsverband"; oorg="Overige organisatie" }
  $lijst = New-Object System.Collections.ArrayList
  $shards = @{}; 0..31 | % { $shards[$_] = New-Object System.Collections.ArrayList }
  foreach($r in $rows){
    $pre = $r.org_id -replace '\d.*$', ''
    $soort = $soortVan[$pre]
    if(-not $soort){ $soort = if($r.organization -match '^Ministerie|Rijks|Dienst|Belastingdienst|Politie|Inspectie'){ "Rijksoverheid" } else { "Overige organisatie" } }
    $klasse = switch($r.publication_category){ "Hoog-risico AI-systeem" {"hoog"} "Impactvolle algoritmes" {"impactvol"} default {"overig"} }
    # openheid: 6 onderdelen uit de standaard van het register
    $c = 0
    if($r.goal.Length -gt 30){ $c += 1 }
    if($r.human_intervention.Length -gt 30){ $c += 2 }
    if($r.risks.Length -gt 30){ $c += 4 }
    if($r.lawful_basis.Length -gt 10 -or $r.lawful_basis_grouping){ $c += 8 }
    if($r.impacttoetsen -or $r.impacttoetsen_grouping){ $c += 16 }
    if($r.contact_email){ $c += 32 }
    $cat = @(($r.category -split ',\s*|;\s*') | ? { $_ })
    $null = $lijst.Add([ordered]@{
      i = $r.algorithm_id; n = $r.name; o = $r.organization; s = $soort; k = $klasse
      st = $r.status; c = $cat; d = (Clip $r.description_short 420); ch = $c
      p = (Clip $r.provider 80); b = $r.begin_date; e = $r.end_date
      t = (Clip $r.tags 200); pub = ($r.publication_dt -replace ' .*$', '')
    })
    $sh = [int]([long]$r.algorithm_id % 32)
    $null = $shards[$sh].Add([ordered]@{
      i = $r.algorithm_id; doel = (Clip $r.goal 1500); mens = (Clip $r.human_intervention 1500); risico = (Clip $r.risks 1500)
      data = (Clip $r.source_data 900); methode = (Clip $r.methods_and_models 900); wet = (Clip $r.lawful_basis_grouping 600)
      toets = (Clip $r.impacttoetsen_grouping 400); prop = (Clip $r.proportionality 900); mail = $r.contact_email
      web = $(if($r.website -match '^https://'){ $r.website } else { "" }); code = $(if($r.publiccode -match '^https://'){ $r.publiccode } else { "" })
    })
  }
  Save-Json (Join-Path $out "register.json") $lijst
  foreach($k in $shards.Keys){ Save-Json (Join-Path $out ("detail/{0:D2}.json" -f $k)) $shards[$k] }
  Set-Meta "registerStand" (Get-Date -Format "yyyy-MM-dd")
  Set-Meta "registerAantal" $lijst.Count
  Write-Output ("Register: {0} algoritmes van {1} organisaties" -f $lijst.Count, ($rows.organization | Sort -Unique).Count)
}

# ---------- 2. Rechtspraak open data ----------
if(-not $AlleenRegister){
  $pad = Join-Path $out "uitspraken.json"
  $bestaand = @{}
  if(Test-Path $pad){ (Get-Content $pad -Raw -Encoding UTF8 | ConvertFrom-Json) | % { $bestaand[$_.id] = $_ } }
  # Eerste keer: alle uitspraken met uitspraakdatum vanaf $Vanaf. Daarna: alles wat sinds de vorige run is gepubliceerd of gewijzigd.
  $incrementeel = $meta.uitsprakenGescand -and $bestaand.Count -gt 0
  $start = if($incrementeel){ ([datetime]$meta.uitsprakenGescand).AddDays(-2) } else { [datetime]$Vanaf }
  $eind  = Get-Date
  $param = if($incrementeel){ "modified" } else { "date" }

  $themas = [ordered]@{
    "AI-verordening"            = '(?i)AI-verordening|\bAI Act\b|2024/1689|verordening artifici'
    "AI en chatbots"            = '(?i)kunstmatige intelligentie|artifici[eë]le intelligentie|chatgpt|chatbot|taalmodel|copilot|generatieve|deepfake|(?-i)\bAI\b'
    # 'risicoprofiel' bewust weggelaten: in asielzaken betekent dat een vluchtelingenprofiel, geen algoritme
    "Algoritmes en risicomodellen" = '(?i)algoritm|risicomodel|risicoscore|risicoclassificatie|risicoselectie|zelflerend|\bSyRI\b|black ?box|selectiemodel|data-analyse'
    "Geautomatiseerde besluiten" = '(?i)geautomatiseerde? (besluit|verwerking|beslissing)|artikel 22 (van de )?AVG|art\. 22 AVG|profilering'
    "Biometrie en camera's"     = '(?i)gezichtsherkenning|biometri|\bANPR\b|kentekenherkenning|emotieherkenning|stemherkenning'
  }
  $gevonden = 0; $gescand = 0
  $blok = $start
  while($blok -lt $eind){
    $tot = $blok.AddDays(31); if($tot -gt $eind){ $tot = $eind }
    $from = 0
    do {
      $url = "https://data.rechtspraak.nl/uitspraken/zoeken?max=1000&return=DOC&sort=DESC&{0}={1}&{0}={2}&from={3}" -f $param, $blok.ToString("yyyy-MM-dd"), $tot.ToString("yyyy-MM-dd"), $from
      $xml = $null
      for($poging = 1; $poging -le 3 -and -not $xml; $poging++){
        try { $xml = [xml](Get-Text $url) } catch { Write-Output "  opnieuw ($poging): $($_.Exception.Message)"; Start-Sleep -Seconds (5 * $poging) }
      }
      if(-not $xml){ throw "Rechtspraak open data niet bereikbaar voor $url" }
      $entries = @($xml.feed.entry)
      foreach($e in $entries){
        if(-not $e){ continue }
        $gescand++
        $sum = [string]$e.summary.'#text'
        if(-not $sum -or $sum -eq "-"){ continue }
        $hits = @($themas.Keys | ? { $sum -match $themas[$_] })
        if($hits.Count -eq 0){ continue }
        $titel = [string]$e.title.'#text'   # "ECLI, Instantie, dd-mm-jjjj, zaaknummer"
        $delen = $titel -split ',\s*'
        $dt = $null; try { $dt = [datetime]::ParseExact($delen[2], "dd-MM-yyyy", $null).ToString("yyyy-MM-dd") } catch {}
        $bestaand[$e.id] = [ordered]@{ id = $e.id; inst = $delen[1]; d = $dt; zaak = ($delen[3..($delen.Count-1)] -join ", "); sum = (Clip $sum 700); th = $hits; pub = ([string]$e.updated).Substring(0,10) }
        $gevonden++
      }
      $from += 1000
      Start-Sleep -Milliseconds 700
    } while($entries.Count -eq 1000)
    Write-Output ("  {0} t/m {1}: {2} gescand, {3} relevant tot nu toe" -f $blok.ToString("yyyy-MM-dd"), $tot.ToString("yyyy-MM-dd"), $gescand, $gevonden)
    $blok = $tot.AddDays(1)
  }

  # Rechtsgebied en soort (uitspraak/conclusie) ophalen voor nieuwe treffers
  foreach($u in @($bestaand.Values | ? { -not $_.rg })){
    try {
      $m = [xml](Get-Text ("https://data.rechtspraak.nl/uitspraken/content?id={0}&return=META" -f $u.id))
      $ns = New-Object Xml.XmlNamespaceManager($m.NameTable); $ns.AddNamespace("dcterms","http://purl.org/dc/terms/"); $ns.AddNamespace("psi","http://psi.rechtspraak.nl/")
      $rg = @($m.SelectNodes("//dcterms:subject", $ns) | % { ($_.InnerText -split ';')[-1].Trim() } | Sort -Unique)
      $tp = $m.SelectSingleNode("//dcterms:type", $ns); $pr = $m.SelectSingleNode("//psi:procedure", $ns)
      $u | Add-Member -NotePropertyName rg -NotePropertyValue $(if($rg){ $rg } else { @("Onbekend") }) -Force
      $u | Add-Member -NotePropertyName soort -NotePropertyValue $(if($tp){ $tp.InnerText } else { "Uitspraak" }) -Force
      $u | Add-Member -NotePropertyName proc -NotePropertyValue $(if($pr){ $pr.InnerText } else { "" }) -Force
    } catch { $u | Add-Member -NotePropertyName rg -NotePropertyValue @("Onbekend") -Force }
    Start-Sleep -Milliseconds 300
  }

  $alle = @($bestaand.Values | Sort-Object { $_.d } -Descending)
  Save-Json $pad $alle
  Set-Meta "uitsprakenGescand" ($eind.ToString("yyyy-MM-dd"))
  Set-Meta "uitsprakenVanaf" $(if($meta.uitsprakenVanaf){ $meta.uitsprakenVanaf } else { $Vanaf })
  Set-Meta "uitsprakenAantal" $alle.Count
  Write-Output ("Uitspraken: {0} gescand, {1} nieuw of bijgewerkt, {2} in totaal" -f $gescand, $gevonden, $alle.Count)
}
Set-Meta "gebouwd" ((Get-Date).ToString("yyyy-MM-ddTHH:mm"))
Save-Json $metaPad $meta
Write-Output "Klaar."
