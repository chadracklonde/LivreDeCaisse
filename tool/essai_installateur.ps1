# Essaie l'installateur Windows sur la machine de construction : installation,
# démarrage, seconde ouverture, fermeture, réinstallation, désinstallation.
param([Parameter(Mandatory)][string]$Version, [Parameter(Mandatory)][string]$Build)
$ErrorActionPreference = 'Stop'

$installateur = (Resolve-Path "remise\Livre-de-Caisse-$Version-Setup.exe").Path
$dossier = "$env:LOCALAPPDATA\Programs\Livre de Caisse"
$programme = "$dossier\livre_de_caisse.exe"

function Verifier([bool]$ok, [string]$quoi) {
  if (-not $ok) { throw "faux : $quoi" }
  Write-Host "vrai : $quoi"
}

# Saisies en file, puis copie hors ligne de Firestore.
$lieux = "$env:APPDATA\Radio Maniema Libertés\Livre de Caisse", "$env:LOCALAPPDATA\firestore"
function Donnees {
  Get-ChildItem $lieux -Recurse -File -ErrorAction Ignore |
    ForEach-Object { "$($_.FullName) $((Get-FileHash -LiteralPath $_.FullName).Hash)" }
}

# L'essai hors ligne, gardé à part, partage les données de l'application.
function Essai([string]$mode) {
  Remove-Item essai_hors_ligne.log -ErrorAction Ignore
  $p = Start-Process 'build\essai\livre_de_caisse.exe' -ArgumentList $mode -PassThru
  $null = $p.Handle
  $fini = $p.WaitForExit(120000)
  $lignes = @(Get-Content essai_hors_ligne.log -Encoding utf8 -ErrorAction Ignore)
  $lignes | ForEach-Object { Write-Host $_ }
  Verifier ($fini -and $p.ExitCode -eq 0) "essai « $mode » : terminé sans erreur"
  # Une seconde copie se ferme aussi avec le code 0, sans rien essayer.
  Verifier ($lignes -ccontains "ESSAI REUSSI : $mode") "essai « $mode » : réussite écrite"
}

function Lancer([string]$fichier, [string[]]$options) {
  $p = Start-Process $fichier -ArgumentList $options -Wait -PassThru
  Verifier ($p.ExitCode -eq 0) "$(Split-Path $fichier -Leaf) : code $($p.ExitCode)"
}
$muet = '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART'

Lancer $installateur ($muet + '/LOG=installation.log')
Verifier (Test-Path $programme) 'installée pour la personne, sans dossier commun'
foreach ($f in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
  Verifier (Test-Path "$dossier\$f") "$f est dans le dossier installé"
}
$infos = (Get-Item $programme).VersionInfo
Verifier ($infos.CompanyName -eq 'Radio Maniema Libertés') "société : $($infos.CompanyName)"
Verifier ($infos.FileVersion -eq "$Version+$Build") "version : $($infos.FileVersion)"

# L'application installée vise le vrai projet : elle n'a pas le droit de sortir.
Set-NetFirewallProfile -All -Enabled True
New-NetFirewallRule -DisplayName 'Essai sans reseau' -Direction Outbound `
  -Program $programme -Action Block | Out-Null
Verifier (@(Get-NetFirewallProfile -PolicyStore ActiveStore | Where-Object Enabled -NE 'True').Count -eq 0) 'pare-feu actif'

# Un poste ordinaire n'a ni Java ni outils de développement.
Get-ChildItem env: | Where-Object Name -Like 'JAVA_HOME*' | Remove-Item
$chemin = $env:PATH
$env:PATH = "$env:SystemRoot\System32"
$p = Start-Process $programme -PassThru
$null = $p.Handle
Start-Sleep 20
$p.Refresh()
Verifier (-not $p.HasExited) 'ouverte depuis 20 secondes'
Verifier ($p.MainWindowTitle -eq 'Livre de Caisse') "fenêtre : $($p.MainWindowTitle)"

$dll = $p.Modules | Where-Object ModuleName -Match '^(msvcp|vcruntime|dartjni|jvm)'
$dll | ForEach-Object { Write-Host "chargé : $($_.FileName)" }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$ecran = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$image = [System.Drawing.Bitmap]::new($ecran.Width, $ecran.Height)
[System.Drawing.Graphics]::FromImage($image).CopyFromScreen($ecran.Location, [System.Drawing.Point]::Empty, $ecran.Size)
New-Item essai -ItemType Directory -Force | Out-Null
$image.Save("$PWD\essai\ecran.png")

$seconde = Start-Process $programme -PassThru
$null = $seconde.Handle
Verifier ($seconde.WaitForExit(15000)) 'une seconde ouverture se ferme seule'
Verifier ($seconde.ExitCode -eq 0) 'sans erreur'
Verifier (-not $p.HasExited) 'la première reste ouverte'

Verifier ($p.CloseMainWindow()) 'fermeture demandée'
Verifier ($p.WaitForExit(20000)) "fermée d'elle-même"
Verifier ($p.ExitCode -eq 0) "code de fermeture : $($p.ExitCode)"
$env:PATH = $chemin

Essai 'laisser'
$avant = @(Donnees)
$avant | ForEach-Object { Write-Host "données : $_" }
foreach ($lieu in $lieux) {
  Verifier (@($avant | Where-Object { $_.StartsWith($lieu) }).Count -gt 0) "des données dans $lieu"
}
Lancer $installateur $muet
Verifier (Test-Path $programme) 'réinstallée par-dessus'
Verifier (-not (Compare-Object $avant @(Donnees))) 'données intactes après la réinstallation'

Lancer "$dossier\unins000.exe" $muet
Verifier (-not (Test-Path $programme)) 'désinstallée'
Verifier (-not (Compare-Object $avant @(Donnees))) 'données intactes après la désinstallation'
Essai 'retrouver'
Write-Host 'INSTALLATEUR REUSSI'
