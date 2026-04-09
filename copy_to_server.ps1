# ============================================================
# copy_to_server.ps1
# Copie un dossier vers un serveur de fichiers
# Supporte les chemins ILLIMITES via prefixe \\?\ (sans redemarrage)
# le script doit etre lance en administrateur (auto-elevation si besoin)
# Pour activer la limitation il faut redemarer
# ============================================================

# --- CONFIGURATION ---
$Source      = "C:\Users\user\Desktop\DATA"
$Destination = "\\192.168.2.250\archiwatt\Sandratra"
#--- Si le partage cible est protege par mot de passe, renseigner les credentials ci-dessous (sinon laisser vides) ---
$Username    = ""
$Password    = ""
# ---------------------

# --- Auto-elevation en administrateur si necessaire ---
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]"Administrator")
if (-not $isAdmin) {
    Start-Process powershell -Verb RunAs -ArgumentList "-ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

# Decomposition du chemin reseau
$UncParts  = $Destination.TrimStart('\') -split "\\"   # ["192.168.2.250","archiwatt","Sandratra",...]
$Server    = $UncParts[0]
$ShareName = $UncParts[1]
$Share     = "\\$Server\$ShareName"

$LogFile = "$PSScriptRoot\copy_log_$(Get-Date -Format 'yyyyMMdd_HHmmss').txt"

# --- Fonctions chemin long (prefixe \\?\) ---
function LongPath([string]$p) {
    if ($p -match "^\\\\") { return "\\?\UNC\" + $p.TrimStart('\') }
    return "\\?\" + $p
}

function EnsureDir([string]$dir) {
    $long = LongPath $dir
    if (-not [System.IO.Directory]::Exists($long)) {
        [System.IO.Directory]::CreateDirectory($long) | Out-Null
    }
}

function FileNeedsCopy([string]$src, [string]$dst) {
    $longDst = LongPath $dst
    if (-not [System.IO.File]::Exists($longDst)) { return $true }
    $srcInfo = [System.IO.FileInfo](LongPath $src)
    $dstInfo = [System.IO.FileInfo]($longDst)
    return ($srcInfo.LastWriteTimeUtc -gt $dstInfo.LastWriteTimeUtc) -or ($srcInfo.Length -ne $dstInfo.Length)
}

Clear-Host
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  COPIE VERS SERVEUR" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Source      : $Source"
Write-Host "  Destination : $Destination"
Write-Host "  Log         : $LogFile"
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# --- Verification source ---
if (-not [System.IO.Directory]::Exists((LongPath $Source))) {
    Write-Host "ERREUR : Dossier source introuvable : $Source" -ForegroundColor Red
    Read-Host "Appuyez sur Entree pour quitter" ; exit 1
}

# --- Verification reseau ---
Write-Host "Verification du serveur $Server ..." -ForegroundColor Yellow
if (-not (Test-Connection -ComputerName $Server -Count 1 -Quiet -ErrorAction SilentlyContinue)) {
    Write-Host "ERREUR : Serveur inaccessible." -ForegroundColor Red
    Read-Host "Appuyez sur Entree pour quitter" ; exit 1
}
Write-Host "Serveur accessible." -ForegroundColor Green
Write-Host ""

# --- Authentification au partage reseau ---
net use $Share /delete /y 2>$null | Out-Null
$netResult = net use $Share /user:$Username $Password /persistent:no 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERREUR : Authentification echouee." -ForegroundColor Red
    Write-Host $netResult -ForegroundColor Red
    Read-Host "Appuyez sur Entree pour quitter" ; exit 1
}
Write-Host "Connexion au partage reussie." -ForegroundColor Green
Write-Host ""

# --- Enumeration de tous les fichiers source (supporte les chemins longs) ---
Write-Host "Analyse des fichiers en cours..." -ForegroundColor Yellow
Write-Progress -Activity "Analyse" -Status "Enumeration des fichiers source..." -PercentComplete -1

$allFiles = [System.IO.Directory]::GetFiles((LongPath $Source), "*", [System.IO.SearchOption]::AllDirectories)

# Normalisation : retire le prefixe \\?\ pour avoir les vrais chemins
$allFiles = $allFiles | ForEach-Object { $_ -replace "^\\\\\?\\", "" -replace "^UNC\\", "\\" }

$filesToCopy   = [System.Collections.Generic.List[string]]::new()
$filesUpToDate = 0

foreach ($srcFile in $allFiles) {
    $relative = $srcFile.Substring($Source.Length).TrimStart('\')
    $dstFile  = "$Destination\$relative"
    if (FileNeedsCopy $srcFile $dstFile) {
        $filesToCopy.Add($srcFile)
    } else {
        $filesUpToDate++
    }
}

Write-Progress -Activity "Analyse" -Completed
Write-Host ""
Write-Host "  Fichiers source      : $($allFiles.Count)" -ForegroundColor White
Write-Host "  Deja a jour (ignores): $filesUpToDate"     -ForegroundColor DarkGray
Write-Host "  A copier             : $($filesToCopy.Count)" -ForegroundColor Yellow
Write-Host ""

if ($filesToCopy.Count -eq 0) {
    Write-Host "Tout est deja a jour. Aucune copie necessaire." -ForegroundColor Green
    net use $Share /delete /y 2>$null | Out-Null
    Read-Host "Appuyez sur Entree pour quitter" ; exit 0
}

Write-Host "Debut de la copie : $(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')" -ForegroundColor Green
Write-Host "------------------------------------------------------------"

# Initialisation log
"Copie demarre : $(Get-Date)"              | Out-File -FilePath $LogFile -Encoding UTF8
"Source        : $Source"                  | Out-File -FilePath $LogFile -Append -Encoding UTF8
"Destination   : $Destination"             | Out-File -FilePath $LogFile -Append -Encoding UTF8
"Fichiers a copier : $($filesToCopy.Count)"| Out-File -FilePath $LogFile -Append -Encoding UTF8
"------------------------------------------------------------" | Out-File -FilePath $LogFile -Append -Encoding UTF8

# --- Copie fichier par fichier avec \\?\ (pas de limite de chemin) ---
$done       = 0
$errorFiles = [System.Collections.Generic.List[string]]::new()

foreach ($srcFile in $filesToCopy) {
    $relative = $srcFile.Substring($Source.Length).TrimStart('\')
    $dstFile  = "$Destination\$relative"
    $fileName = [System.IO.Path]::GetFileName($srcFile)
    $done++

    $percent = [Math]::Min([int](($done / $filesToCopy.Count) * 100), 100)
    Write-Progress `
        -Activity "Copie vers $Server  ($($filesToCopy.Count) fichiers a copier)" `
        -Status "$done / $($filesToCopy.Count)  |  $fileName" `
        -PercentComplete $percent

    try {
        EnsureDir ([System.IO.Path]::GetDirectoryName($dstFile))
        [System.IO.File]::Copy((LongPath $srcFile), (LongPath $dstFile), $false)
        Write-Host "[OK] $relative" -ForegroundColor Green
        "[OK] $relative" | Out-File -FilePath $LogFile -Append -Encoding UTF8
    } catch {
        $errorFiles.Add($relative)
        Write-Host "[ERREUR] $relative" -ForegroundColor Red
        Write-Host "         $($_.Exception.Message)" -ForegroundColor DarkRed
        "[ERREUR] $relative - $($_.Exception.Message)" | Out-File -FilePath $LogFile -Append -Encoding UTF8
    }
}

Write-Progress -Activity "Copie vers $Server" -Completed

# --- Deconnexion ---
net use $Share /delete /y 2>$null | Out-Null

# --- Rapport final ---
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  RAPPORT  -  $(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Copies avec succes : $($done - $errorFiles.Count)" -ForegroundColor Green
Write-Host "  Deja a jour        : $filesUpToDate"               -ForegroundColor DarkGray
Write-Host "  Erreurs            : $($errorFiles.Count)"         -ForegroundColor $(if ($errorFiles.Count -gt 0) {"Red"} else {"Green"})
Write-Host ""
Write-Host "  Log : $LogFile" -ForegroundColor Cyan
Write-Host ""
Read-Host "Appuyez sur Entree pour quitter"
