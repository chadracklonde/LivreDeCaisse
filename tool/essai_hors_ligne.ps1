# Lance tool/essai_hors_ligne.dart, déjà compilé, en trois ouvertures. À appeler
# par « firebase emulators:exec », sur la machine de construction seulement.
$ErrorActionPreference = 'Stop'
$programme = 'build\windows\x64\runner\Release\livre_de_caisse.exe'
Remove-Item essai_hors_ligne.log, essai_hors_ligne.json -ErrorAction Ignore

$echec = $null
foreach ($mode in 'ecrire', 'rouvrir', 'relire') {
  $p = Start-Process $programme -ArgumentList $mode -PassThru
  $null = $p.Handle  # Sans cela, PowerShell perd le code de sortie.
  if (-not $p.WaitForExit(300000)) {
    $p.Kill()
    $echec = "$mode : pas terminé après 5 minutes"
    break
  }
  if ($p.ExitCode -ne 0) {
    $echec = "$mode : code de sortie $($p.ExitCode)"
    break
  }
}
$lignes = @()
if (Test-Path essai_hors_ligne.log) {
  $lignes = @(Get-Content essai_hors_ligne.log -Encoding utf8)
  $lignes
} else {
  Write-Host 'Aucune ligne écrite.'
}
# Le code 0 ne suffit pas : une seconde copie se ferme ainsi sans rien essayer.
if (-not $echec) {
  foreach ($ligne in 'ESSAI REUSSI : ecrire', 'ESSAI REUSSI : rouvrir', 'HORS LIGNE REUSSI', 'DECONNEXION REUSSIE', 'ESSAI REUSSI : relire') {
    if ($lignes -cnotcontains $ligne) {
      $echec = "ligne absente : $ligne"
      break
    }
  }
}
if ($echec) {
  Write-Host $echec
  exit 1
}
