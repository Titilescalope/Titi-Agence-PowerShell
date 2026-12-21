# Outil d'automatisation PowerShell – Nouvelle agence

Outil exécuté depuis un poste d'administration **Windows 11 hors domaine**. Il pilote le contrôleur de domaine **DC01** (domaine `lab.local`) à distance et réalise trois missions :

1. **Vérifications** : configuration, identifiants, accès AD et CimSession vers le DC.
2. **Provisionnement** : OU et comptes utilisateurs AD, enregistrements DNS A.
3. **Audit** : DNS, ping, ports 5985 et 3389, espace disque C:, services DNS et NTDS, avec un rapport CSV horodaté.

## Arborescence

```
Main.ps1                   Script orchestrateur (appelle les fonctions, aucun traitement métier)
Modules/AgenceTools.psm1   Fonctions métier
config.json                Configuration externe
Data/employes.csv          Employés à créer
Data/serveurs.csv          Serveurs de l'agence (DNS + audit)
.gitignore                 Exclut identifiants, logs et rapports
```

Créés à l'exécution et **non versionnés** : `Logs/`, `Reports/` et le fichier d'identifiants `C:\Temp\AdminCreds.xml`.

## Prérequis sur le poste Windows 11

Toutes les commandes sont à lancer dans PowerShell **en administrateur**.

### 1. RSAT (modules ActiveDirectory et DnsServer)

```powershell
Add-WindowsCapability -Online -Name "Rsat.ActiveDirectory.DS-LDS.Tools~~~~0.0.1.0"
Add-WindowsCapability -Online -Name "Rsat.Dns.Tools~~~~0.0.1.0"
```

Vérification :

```powershell
Get-Module -Name ActiveDirectory, DnsServer -ListAvailable
```

### 2. WinRM et TrustedHosts

Le poste n'est pas dans le domaine, donc le DC doit être déclaré comme hôte de confiance pour le remoting (CimSession et Invoke-Command) :

```powershell
Start-Service WinRM
Set-Item WSMan:\localhost\Client\TrustedHosts -Value "192.168.23.10" -Force
```

Sur DC01, WinRM est activé par défaut sur Windows Server. Sinon : `Enable-PSRemoting -Force`.

### 3. Réseau

Le poste doit joindre l'IP du DC (`DomainControllerIP` dans `config.json`), sur les ports 5985 (WinRM) et 9389 (AD Web Services).

## Configuration

Adaptez `config.json` à votre lab :

| Clé | Rôle |
|---|---|
| `DomainControllerIP` | IP du DC (DNS, AD, remoting) |
| `DomainName` / `DomainDN` | `lab.local` / `DC=lab,DC=local` |
| `CredentialFile` | Fichier XML chiffré des identifiants (hors dépôt) |
| `CsvEmployes` / `CsvServeurs` | Fichiers d'entrée |
| `ReportDirectory` | Dossier des rapports (créé automatiquement) |
| `DiskWarningThresholdGB` | Seuil d'alerte d'espace libre sur C: |

## Exécution

```powershell
cd <dossier du dépôt>
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force

# Simulation : rien n'est modifié dans AD ni dans le DNS
.\Main.ps1 -WhatIf

# Exécution réelle
.\Main.ps1
```

Au premier lancement, l'outil demande les identifiants (`LAB\Administrator`) et propose de les enregistrer dans `C:\Temp\AdminCreds.xml`. Ce fichier est chiffré avec DPAPI : il ne fonctionne que pour cet utilisateur Windows sur ce poste.

Les mots de passe temporaires des nouveaux comptes sont générés aléatoirement et affichés une seule fois à l'écran. Ils ne sont jamais écrits dans un fichier.

En cas d'échec d'un prérequis (config, identifiants, AD ou CimSession), le script s'arrête avec le code de sortie `1`.

## Résultats

- `Logs/Agence_AAAAMMJJ.log` : journal de chaque action.
- `Reports/Audit_Agence_AAAAMMJJ_HHmm.csv` : rapport d'audit, une ligne par serveur.

Le script est **idempotent** : relancé, il ne recrée ni les OU, ni les comptes, ni les enregistrements DNS déjà présents.

## Sécurité

- Aucun mot de passe en clair dans le dépôt.
- Les fichiers `*.xml` (identifiants), les logs et les rapports sont exclus par `.gitignore`.
