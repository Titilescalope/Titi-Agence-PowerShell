# ==========================================================================
# Module   : AgenceTools.psm1
# But      : fonctions métier de l'outil d'automatisation de l'agence
#            (configuration, authentification, AD, DNS, audit)
# Auteur   : Timothé Rousseau - B3 IPI Toulouse
# ==========================================================================


# --------------------------------------------------------------------------
# Journalisation
# --------------------------------------------------------------------------
function Write-AgenceLog {
    <#
    .SYNOPSIS
        Affiche un message horodaté dans la console et l'écrit dans le fichier de log.
    .PARAMETER Message
        Le texte à journaliser.
    .PARAMETER Niveau
        INFO, OK, ALERTE ou ERREUR (change la couleur dans la console).
    .EXAMPLE
        Write-AgenceLog -Message "Utilisateur créé" -Niveau OK
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message,

        [ValidateSet('INFO', 'OK', 'ALERTE', 'ERREUR')]
        [string]$Niveau = 'INFO'
    )

    # Ligne au format : 2026-12-18 14:30:00 [OK] message
    $ligne = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') [$Niveau] $Message"

    # Couleur selon le niveau
    switch ($Niveau) {
        'OK'     { $couleur = 'Green' }
        'ALERTE' { $couleur = 'Yellow' }
        'ERREUR' { $couleur = 'Red' }
        default  { $couleur = 'White' }
    }
    Write-Host $ligne -ForegroundColor $couleur

    # Écriture dans Logs\Agence_AAAAMMJJ.log (dossier créé si besoin)
    # -WhatIf:$false : le journal est écrit même pendant une simulation
    $dossierLogs = Join-Path -Path (Get-Location) -ChildPath 'Logs'
    if (-not (Test-Path -Path $dossierLogs)) {
        New-Item -ItemType Directory -Path $dossierLogs -WhatIf:$false | Out-Null
    }
    $fichierLog = Join-Path -Path $dossierLogs -ChildPath "Agence_$(Get-Date -Format 'yyyyMMdd').log"
    Add-Content -Path $fichierLog -Value $ligne -Encoding UTF8 -WhatIf:$false
}


# --------------------------------------------------------------------------
# Mission 1.1 : chargement et validation de config.json
# --------------------------------------------------------------------------
function Get-AgenceConfig {
    <#
    .SYNOPSIS
        Charge config.json, vérifie son contenu et renvoie la configuration.
    .PARAMETER Path
        Chemin du fichier config.json.
    .EXAMPLE
        $config = Get-AgenceConfig -Path .\config.json
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Path
    )

    # 1. Le fichier doit exister
    if (-not (Test-Path -Path $Path -PathType Leaf)) {
        throw "Fichier de configuration introuvable : $Path"
    }

    # 2. Le fichier doit être lisible et contenir un JSON valide
    try {
        $texte  = Get-Content -Path $Path -Raw -ErrorAction Stop
        $config = $texte | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "config.json illisible ou JSON invalide : $($_.Exception.Message)"
    }

    # 3. Les clés obligatoires doivent être renseignées
    $clesObligatoires = @(
        'DomainControllerIP', 'DomainName', 'DomainDN', 'CredentialFile',
        'CsvEmployes', 'CsvServeurs', 'ReportDirectory', 'DiskWarningThresholdGB'
    )
    foreach ($cle in $clesObligatoires) {
        if ([string]::IsNullOrWhiteSpace([string]$config.$cle)) {
            throw "Clé obligatoire manquante ou vide dans config.json : $cle"
        }
    }

    # 4. Les fichiers CSV doivent exister et ne pas être vides
    foreach ($csv in @($config.CsvEmployes, $config.CsvServeurs)) {
        if (-not (Test-Path -Path $csv -PathType Leaf)) {
            throw "Fichier CSV introuvable : $csv"
        }
        if ((Get-Item -Path $csv).Length -eq 0) {
            throw "Fichier CSV vide : $csv"
        }
    }

    # 5. Le dossier des rapports est créé s'il n'existe pas
    if (-not (Test-Path -Path $config.ReportDirectory)) {
        New-Item -ItemType Directory -Path $config.ReportDirectory -WhatIf:$false | Out-Null
        Write-AgenceLog -Message "Dossier de rapports créé : $($config.ReportDirectory)"
    }

    Write-AgenceLog -Message "Configuration chargée et validée" -Niveau OK
    return $config
}


# --------------------------------------------------------------------------
# Mission 1.2 : authentification sécurisée
# --------------------------------------------------------------------------
function Get-AgenceCredential {
    <#
    .SYNOPSIS
        Récupère les identifiants admin : depuis le fichier XML chiffré s'il existe,
        sinon avec Get-Credential (avec proposition de sauvegarde).
    .PARAMETER CredentialFile
        Chemin du fichier XML créé par Export-Clixml (chiffré DPAPI).
    .EXAMPLE
        $cred = Get-AgenceCredential -CredentialFile C:\Temp\AdminCreds.xml
    #>
    [CmdletBinding()]
    [OutputType([System.Management.Automation.PSCredential])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$CredentialFile
    )

    # Cas 1 : le fichier existe -> on l'importe
    if (Test-Path -Path $CredentialFile -PathType Leaf) {
        try {
            $cred = Import-Clixml -Path $CredentialFile -ErrorAction Stop
            Write-AgenceLog -Message "Identifiants importés depuis $CredentialFile" -Niveau OK
            return $cred
        }
        catch {
            # Fichier créé par un autre utilisateur / un autre PC : DPAPI refuse
            Write-AgenceLog -Message "Impossible de lire $CredentialFile, saisie manuelle" -Niveau ALERTE
        }
    }

    # Cas 2 : pas de fichier -> saisie manuelle
    $cred = Get-Credential -Message "Compte administrateur du domaine (ex : LAB\Administrator)"
    if ($null -eq $cred) {
        throw "Aucun identifiant saisi"
    }

    # Proposition de sauvegarde (le fichier est chiffré pour cet utilisateur et ce PC)
    $reponse = Read-Host "Sauvegarder ces identifiants dans $CredentialFile ? (O/N)"
    if ($reponse -eq 'O') {
        $dossier = Split-Path -Path $CredentialFile -Parent
        if (-not (Test-Path -Path $dossier)) {
            New-Item -ItemType Directory -Path $dossier | Out-Null
        }
        $cred | Export-Clixml -Path $CredentialFile
        Write-AgenceLog -Message "Identifiants sauvegardés dans $CredentialFile" -Niveau OK
    }

    return $cred
}


# --------------------------------------------------------------------------
# Mission 1.3 : test de connectivité (AD + CimSession)
# --------------------------------------------------------------------------
function Test-AgencePrerequis {
    <#
    .SYNOPSIS
        Vérifie l'accès à Active Directory et ouvre une CimSession vers le DC.
        Renvoie la CimSession ouverte (réutilisée pour le DNS).
    .PARAMETER Server
        Adresse IP du contrôleur de domaine.
    .PARAMETER Credential
        Identifiants administrateur du domaine.
    .EXAMPLE
        $cim = Test-AgencePrerequis -Server 192.168.23.10 -Credential $cred
    #>
    [CmdletBinding()]
    [OutputType([Microsoft.Management.Infrastructure.CimSession])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ [System.Net.IPAddress]::TryParse($_, [ref]$null) })]
        [string]$Server,

        [Parameter(Mandatory = $true)]
        [System.Management.Automation.PSCredential]$Credential
    )

    # 1. Le module ActiveDirectory (RSAT) doit être présent
    try {
        Import-Module ActiveDirectory -ErrorAction Stop
    }
    catch {
        throw "Module ActiveDirectory absent : installez les RSAT (voir README)"
    }

    # 2. Test de l'accès AD
    try {
        $domaine = Get-ADDomain -Server $Server -Credential $Credential -ErrorAction Stop
        Write-AgenceLog -Message "Accès AD OK : domaine $($domaine.DNSRoot)" -Niveau OK
    }
    catch {
        throw "Accès Active Directory impossible sur $Server : $($_.Exception.Message)"
    }

    # 3. Ouverture de la CimSession vers le DC
    try {
        $cim = New-CimSession -ComputerName $Server -Credential $Credential -ErrorAction Stop
        Write-AgenceLog -Message "CimSession ouverte vers $Server" -Niveau OK
    }
    catch {
        throw "CimSession impossible vers $Server (WinRM / TrustedHosts ?) : $($_.Exception.Message)"
    }

    return $cim
}


# --------------------------------------------------------------------------
# Outil : génération d'un mot de passe temporaire complexe
# --------------------------------------------------------------------------
function New-MotDePasseTemporaire {
    <#
    .SYNOPSIS
        Génère un mot de passe aléatoire avec majuscule, minuscule, chiffre et caractère spécial.
    .PARAMETER Longueur
        Nombre de caractères (12 à 32).
    .EXAMPLE
        $mdp = New-MotDePasseTemporaire -Longueur 14
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [ValidateRange(12, 32)]
        [int]$Longueur = 14
    )

    $majuscules = 'ABCDEFGHJKLMNPQRSTUVWXYZ'
    $minuscules = 'abcdefghijkmnopqrstuvwxyz'
    $chiffres   = '23456789'
    $speciaux   = '!@#$%*?-'

    # Au moins un caractère de chaque type
    $caracteres  = @()
    $caracteres += $majuscules.ToCharArray() | Get-Random -Count 1
    $caracteres += $minuscules.ToCharArray() | Get-Random -Count 1
    $caracteres += $chiffres.ToCharArray()   | Get-Random -Count 1
    $caracteres += $speciaux.ToCharArray()   | Get-Random -Count 1

    # Le reste au hasard parmi tous les caractères
    $tous = $majuscules + $minuscules + $chiffres + $speciaux
    $caracteres += $tous.ToCharArray() | Get-Random -Count ($Longueur - 4)

    # On mélange et on assemble
    $melange = $caracteres | Get-Random -Count $caracteres.Count
    return (-join $melange)
}


# --------------------------------------------------------------------------
# Mission 2.1 : création des OU et des utilisateurs
# --------------------------------------------------------------------------
function New-AgenceUsers {
    <#
    .SYNOPSIS
        Crée les OU des départements et les comptes utilisateurs listés dans employes.csv.
        Idempotent : une OU ou un compte déjà présent est journalisé puis ignoré.
        Supporte -WhatIf.
    .PARAMETER CsvPath
        Chemin du fichier employes.csv (colonnes Prenom, Nom, Departement, Titre).
    .PARAMETER DomainDN
        DN du domaine, ex : DC=lab,DC=local.
    .PARAMETER DomainName
        Nom DNS du domaine, ex : lab.local (pour l'UPN).
    .PARAMETER Server
        IP du contrôleur de domaine.
    .PARAMETER Credential
        Identifiants administrateur du domaine.
    .EXAMPLE
        New-AgenceUsers -CsvPath .\Data\employes.csv -DomainDN "DC=lab,DC=local" -DomainName lab.local -Server 192.168.23.10 -Credential $cred -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ -PathType Leaf })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [ValidatePattern('^DC=')]
        [string]$DomainDN,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$DomainName,

        [Parameter(Mandatory = $true)]
        [string]$Server,

        [Parameter(Mandatory = $true)]
        [System.Management.Automation.PSCredential]$Credential
    )

    # 1. Lecture du CSV
    $employes = Import-Csv -Path $CsvPath -Encoding UTF8

    # 2. Vérification des colonnes attendues
    $colonnes = $employes[0].PSObject.Properties.Name
    foreach ($colonne in @('Prenom', 'Nom', 'Departement', 'Titre')) {
        if ($colonnes -notcontains $colonne) {
            throw "Colonne manquante dans $CsvPath : $colonne"
        }
    }

    # 3. Traitement de chaque employé
    foreach ($employe in $employes) {

        # 3.1 Identifiant pnom : 1re lettre du prénom + nom, en minuscules
        $login = ($employe.Prenom.Substring(0, 1) + $employe.Nom).ToLower()
        $cheminOU = "OU=$($employe.Departement),$DomainDN"

        # 3.2 Création de l'OU si elle n'existe pas
        try {
            $ou = Get-ADOrganizationalUnit -Filter "Name -eq '$($employe.Departement)'" -SearchBase $DomainDN -SearchScope OneLevel -Server $Server -Credential $Credential -ErrorAction Stop
            if ($ou) {
                Write-AgenceLog -Message "OU $($employe.Departement) déjà présente"
            }
            elseif ($PSCmdlet.ShouldProcess($cheminOU, "Créer l'OU")) {
                New-ADOrganizationalUnit -Name $employe.Departement -Path $DomainDN -Server $Server -Credential $Credential -ErrorAction Stop
                Write-AgenceLog -Message "OU $($employe.Departement) créée" -Niveau OK
            }
        }
        catch {
            Write-AgenceLog -Message "Erreur sur l'OU $($employe.Departement) : $($_.Exception.Message)" -Niveau ERREUR
            continue
        }

        # 3.3 Création de l'utilisateur s'il n'existe pas
        try {
            $user = Get-ADUser -Filter "SamAccountName -eq '$login'" -Server $Server -Credential $Credential -ErrorAction Stop
            if ($user) {
                Write-AgenceLog -Message "Utilisateur $login déjà présent, ignoré"
                continue
            }

            if ($PSCmdlet.ShouldProcess($login, "Créer l'utilisateur dans $cheminOU")) {
                # Mot de passe temporaire généré (jamais écrit dans un fichier)
                $mdpClair  = New-MotDePasseTemporaire
                $mdpSecure = ConvertTo-SecureString -String $mdpClair -AsPlainText -Force

                New-ADUser -Name "$($employe.Prenom) $($employe.Nom)" `
                           -GivenName $employe.Prenom `
                           -Surname $employe.Nom `
                           -SamAccountName $login `
                           -UserPrincipalName "$login@$DomainName" `
                           -Title $employe.Titre `
                           -Department $employe.Departement `
                           -Path $cheminOU `
                           -AccountPassword $mdpSecure `
                           -ChangePasswordAtLogon $true `
                           -Enabled $true `
                           -Server $Server `
                           -Credential $Credential `
                           -ErrorAction Stop

                Write-AgenceLog -Message "Utilisateur $login créé dans $cheminOU" -Niveau OK
                # Affiché à l'écran seulement, pour le transmettre à l'utilisateur
                Write-Host "    Mot de passe temporaire de $login : $mdpClair" -ForegroundColor Cyan
            }
        }
        catch {
            Write-AgenceLog -Message "Erreur sur l'utilisateur $login : $($_.Exception.Message)" -Niveau ERREUR
        }
    }
}


# --------------------------------------------------------------------------
# Mission 2.2 : enregistrements DNS A
# --------------------------------------------------------------------------
function Add-AgenceDnsRecords {
    <#
    .SYNOPSIS
        Crée les enregistrements A de serveurs.csv dans la zone DNS, via la CimSession.
        Idempotent : un enregistrement existant n'est pas recréé. Supporte -WhatIf.
    .PARAMETER CsvPath
        Chemin du fichier serveurs.csv (colonnes Nom, IP).
    .PARAMETER ZoneName
        Zone DNS, ex : lab.local.
    .PARAMETER CimSession
        CimSession ouverte vers le contrôleur de domaine (Mission 1).
    .EXAMPLE
        Add-AgenceDnsRecords -CsvPath .\Data\serveurs.csv -ZoneName lab.local -CimSession $cim
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ -PathType Leaf })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ZoneName,

        [Parameter(Mandatory = $true)]
        [Microsoft.Management.Infrastructure.CimSession]$CimSession
    )

    $serveurs = Import-Csv -Path $CsvPath -Encoding UTF8

    foreach ($serveur in $serveurs) {
        try {
            # 1. L'enregistrement existe-t-il déjà ?
            $existant = Get-DnsServerResourceRecord -CimSession $CimSession -ZoneName $ZoneName -Name $serveur.Nom -RRType A -ErrorAction SilentlyContinue

            if ($existant) {
                Write-AgenceLog -Message "DNS : $($serveur.Nom).$ZoneName existe déjà"
                continue
            }

            # 2. Création de l'enregistrement A
            if ($PSCmdlet.ShouldProcess("$($serveur.Nom).$ZoneName -> $($serveur.IP)", "Créer l'enregistrement A")) {
                Add-DnsServerResourceRecordA -CimSession $CimSession -ZoneName $ZoneName -Name $serveur.Nom -IPv4Address $serveur.IP -ErrorAction Stop
                Write-AgenceLog -Message "DNS : $($serveur.Nom).$ZoneName -> $($serveur.IP) créé" -Niveau OK
            }
        }
        catch {
            Write-AgenceLog -Message "DNS : erreur sur $($serveur.Nom) : $($_.Exception.Message)" -Niveau ERREUR
        }
    }
}


# --------------------------------------------------------------------------
# Mission 3 : audit réseau et système
# --------------------------------------------------------------------------
function Invoke-AgenceAudit {
    <#
    .SYNOPSIS
        Teste chaque serveur (DNS, ping, ports 5985 et 3389), récupère à distance l'espace
        libre sur C: et l'état des services DNS et NTDS, puis exporte un rapport CSV horodaté.
    .PARAMETER CsvPath
        Chemin du fichier serveurs.csv (colonnes Nom, IP).
    .PARAMETER DnsServer
        IP du DNS à interroger (le contrôleur de domaine).
    .PARAMETER DomainName
        Nom du domaine, ajouté au nom du serveur pour la résolution DNS.
    .PARAMETER Credential
        Identifiants pour le remoting (Invoke-Command).
    .PARAMETER SeuilDisqueGo
        Seuil d'alerte en Go pour l'espace libre sur C:.
    .PARAMETER ReportDirectory
        Dossier où écrire le rapport.
    .EXAMPLE
        Invoke-AgenceAudit -CsvPath .\Data\serveurs.csv -DnsServer 192.168.23.10 -DomainName lab.local -Credential $cred -SeuilDisqueGo 15 -ReportDirectory .\Reports
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ -PathType Leaf })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [string]$DnsServer,

        [Parameter(Mandatory = $true)]
        [string]$DomainName,

        [Parameter(Mandatory = $true)]
        [System.Management.Automation.PSCredential]$Credential,

        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 1000)]
        [int]$SeuilDisqueGo,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ -PathType Container })]
        [string]$ReportDirectory
    )

    $serveurs = Import-Csv -Path $CsvPath -Encoding UTF8
    $resultats = @()

    foreach ($serveur in $serveurs) {
        Write-AgenceLog -Message "Audit de $($serveur.Nom) ($($serveur.IP))"

        # 1. Résolution DNS en interrogeant le DC
        try {
            $nomComplet = "$($serveur.Nom).$DomainName"
            $dns = Resolve-DnsName -Name $nomComplet -Server $DnsServer -Type A -ErrorAction Stop
            $resolutionDns = $dns[0].IPAddress
        }
        catch {
            $resolutionDns = 'ECHEC'
        }

        # 2. Ping
        $ping = Test-Connection -ComputerName $serveur.IP -Count 1 -Quiet

        # 3. Ports WinRM (5985) et RDP (3389)
        $portWinRM = Test-NetConnection -ComputerName $serveur.IP -Port 5985 -InformationLevel Quiet -WarningAction SilentlyContinue
        $portRDP   = Test-NetConnection -ComputerName $serveur.IP -Port 3389 -InformationLevel Quiet -WarningAction SilentlyContinue

        # 4. Audit système à distance, seulement si WinRM répond
        $disqueLibreGo = 'N/A'
        $statutDisque  = 'N/A'
        $serviceDNS    = 'N/A'
        $serviceNTDS   = 'N/A'

        if ($portWinRM) {
            $session = $null
            try {
                $session = New-PSSession -ComputerName $serveur.IP -Credential $Credential -ErrorAction Stop

                $infos = Invoke-Command -Session $session -ErrorAction Stop -ScriptBlock {
                    # Espace libre sur C: en Go
                    $disque = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='C:'"
                    $libre  = [math]::Round($disque.FreeSpace / 1GB, 2)

                    # État des services (Absent si le rôle n'est pas installé)
                    $dns  = Get-Service -Name DNS  -ErrorAction SilentlyContinue
                    $ntds = Get-Service -Name NTDS -ErrorAction SilentlyContinue

                    [PSCustomObject]@{
                        LibreGo = $libre
                        DNS     = if ($dns)  { $dns.Status.ToString() }  else { 'Absent' }
                        NTDS    = if ($ntds) { $ntds.Status.ToString() } else { 'Absent' }
                    }
                }

                $disqueLibreGo = $infos.LibreGo
                $serviceDNS    = $infos.DNS
                $serviceNTDS   = $infos.NTDS

                # Alerte si l'espace libre est sous le seuil
                if ($infos.LibreGo -lt $SeuilDisqueGo) {
                    $statutDisque = 'ALERTE'
                    Write-AgenceLog -Message "$($serveur.Nom) : seulement $($infos.LibreGo) Go libres sur C:" -Niveau ALERTE
                }
                else {
                    $statutDisque = 'OK'
                }
            }
            catch {
                Write-AgenceLog -Message "Remoting impossible sur $($serveur.Nom) : $($_.Exception.Message)" -Niveau ERREUR
            }
            finally {
                # Fermeture de la session dans tous les cas
                if ($session) { Remove-PSSession -Session $session -WhatIf:$false }
            }
        }

        # 5. Une ligne de rapport par serveur
        $resultats += [PSCustomObject]@{
            Serveur        = $serveur.Nom
            IP             = $serveur.IP
            ResolutionDNS  = $resolutionDns
            Ping           = $ping
            Port5985_WinRM = $portWinRM
            Port3389_RDP   = $portRDP
            DisqueC_LibreGo = $disqueLibreGo
            StatutDisque   = $statutDisque
            Service_DNS    = $serviceDNS
            Service_NTDS   = $serviceNTDS
        }
    }

    # 6. Export du rapport horodaté
    $nomRapport = "Audit_Agence_$(Get-Date -Format 'yyyyMMdd_HHmm').csv"
    $cheminRapport = Join-Path -Path $ReportDirectory -ChildPath $nomRapport
    $resultats | Export-Csv -Path $cheminRapport -NoTypeInformation -Encoding UTF8 -Delimiter ';' -WhatIf:$false

    Write-AgenceLog -Message "Rapport d'audit exporté : $cheminRapport" -Niveau OK
    return $resultats
}



# Fonctions rendues disponibles par le module
Export-ModuleMember -Function Write-AgenceLog, Get-AgenceConfig, Get-AgenceCredential, Test-AgencePrerequis, New-MotDePasseTemporaire, New-AgenceUsers, Add-AgenceDnsRecords, Invoke-AgenceAudit
