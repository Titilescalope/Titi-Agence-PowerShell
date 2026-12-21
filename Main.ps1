<#
.SYNOPSIS
    Outil d'automatisation de la nouvelle agence : script orchestrateur.
.DESCRIPTION
    1. Valide la configuration, récupère les identifiants et teste la connectivité (Mission 1)
    2. Crée les comptes AD et les enregistrements DNS de l'agence (Mission 2)
    3. Réalise l'audit réseau et système, puis exporte le rapport (Mission 3)
    Aucun traitement métier ici : tout est dans Modules\AgenceTools.psm1.
.PARAMETER ConfigPath
    Chemin du fichier de configuration (par défaut : config.json à côté du script).
.EXAMPLE
    .\Main.ps1
.EXAMPLE
    .\Main.ps1 -WhatIf
    Simulation : affiche ce qui serait créé dans AD et le DNS, sans rien modifier.
.NOTES
    Auteur : Timothé Rousseau - B3 IPI Toulouse
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = (Join-Path -Path $PSScriptRoot -ChildPath 'config.json')
)

# On travaille depuis le dossier du script (les chemins de config.json sont relatifs)
Set-Location -Path $PSScriptRoot

# Chargement du module des fonctions métier
Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'Modules\AgenceTools.psm1') -Force

Write-Host "===== Outil d'automatisation de l'agence =====" -ForegroundColor Cyan
$cim = $null

# ---------------------------------------------------------------
# MISSION 1 : vérifications avant toute action
# ---------------------------------------------------------------
try {
    $config = Get-AgenceConfig -Path $ConfigPath
    $cred   = Get-AgenceCredential -CredentialFile $config.CredentialFile
    $cim    = Test-AgencePrerequis -Server $config.DomainControllerIP -Credential $cred
}
catch {
    Write-AgenceLog -Message "Prérequis non validés : $($_.Exception.Message)" -Niveau ERREUR
    if ($cim) { Remove-CimSession -CimSession $cim -WhatIf:$false }
    exit 1
}

# ---------------------------------------------------------------
# MISSIONS 2 et 3 : provisionnement puis audit
# ---------------------------------------------------------------
try {
    Write-Host "`n--- Mission 2 : comptes Active Directory ---" -ForegroundColor Cyan
    New-AgenceUsers -CsvPath $config.CsvEmployes -DomainDN $config.DomainDN -DomainName $config.DomainName `
                    -Server $config.DomainControllerIP -Credential $cred -WhatIf:$WhatIfPreference

    Write-Host "`n--- Mission 2 : enregistrements DNS ---" -ForegroundColor Cyan
    Add-AgenceDnsRecords -CsvPath $config.CsvServeurs -ZoneName $config.DomainName -CimSession $cim -WhatIf:$WhatIfPreference

    Write-Host "`n--- Mission 3 : audit réseau et système ---" -ForegroundColor Cyan
    $audit = Invoke-AgenceAudit -CsvPath $config.CsvServeurs -DnsServer $config.DomainControllerIP -DomainName $config.DomainName `
                                -Credential $cred -SeuilDisqueGo $config.DiskWarningThresholdGB -ReportDirectory $config.ReportDirectory
    $audit | Format-Table -AutoSize
}
catch {
    Write-AgenceLog -Message "Erreur inattendue : $($_.Exception.Message)" -Niveau ERREUR
    exit 1
}
finally {
    # Fermeture de la CimSession dans tous les cas
    if ($cim) {
        Remove-CimSession -CimSession $cim -WhatIf:$false
        Write-AgenceLog -Message "CimSession fermée"
    }
}

Write-Host "===== Fin du traitement =====" -ForegroundColor Cyan
