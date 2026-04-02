# Hyper-V-Creator

Outil local pour permettre aux utilisateurs de cette machine de demander la creation d'une VM Hyper-V sans droits Hyper-V directs.

Le systeme impose toujours la creation a partir de la chaine suivante :

- parent : `D:\Hyper-V\Virtual Hard Disks\Windows11_25H2_Parent.vhdx`
- template diff : `D:\Hyper-V\Virtual Hard Disks\Windows11_25H2_Diff.vhdx`

## Composants

- `HyperVCreatorApp.ps1` : interface WinForms utilisateur
- `Process-HyperVRequests.ps1` : worker privilegie Hyper-V
- `Get-VMAutopilotHash.ps1` : export manuel du hardware hash
- `Rebuild-Windows11Template.ps1` : reconstruction du parent 25H2 et du template diff
- `Cleanup-AutopilotHashes.ps1` : purge automatique des CSV/JSON Autopilot de plus d'un jour
- `Install-HyperVCreator.ps1` : installation, ACL et taches planifiees

## Regles imposees

- nom de VM : `<utilisateur>-W11-<suffixe>`
- switch virtuel : `External`
- Secure Boot : active
- vTPM : active
- RAM : minimum 4 Go, maximum 8 Go
- CPU : minimum 2 vCPU
- disque : differencing disk obligatoire depuis le template impose

## Installation

Executer en administrateur :

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-HyperVCreator.ps1
```

L'installation copie les scripts dans `C:\ProgramData\HyperVCreator`, cree les dossiers de travail, publie le raccourci sur `C:\Users\Public\Desktop\Hyper-V Creator.lnk`, et enregistre les taches planifiees :

- `\HyperVCreator-ProcessQueue`
- `\HyperVCreator-CleanupAutopilotHashes`

## Dossiers

- requetes : `C:\ProgramData\HyperVCreator\Requests`
- traitement : `C:\ProgramData\HyperVCreator\Processing`
- resultats : `C:\ProgramData\HyperVCreator\Results`
- archive succes : `C:\ProgramData\HyperVCreator\Processed`
- archive echec : `C:\ProgramData\HyperVCreator\Failed`
- exports Autopilot : `C:\ProgramData\HyperVCreator\AutopilotHashes`

## Flux Autopilot

Pour une nouvelle VM :

1. l'utilisateur cree la demande depuis l'app
2. le worker cree la VM
3. le worker la demarre automatiquement
4. Windows termine son premier demarrage
5. la VM genere automatiquement son `AutopilotHash.csv`
6. le worker rapatrie le CSV sur l'hote et remonte le chemin dans l'app

Le bouton `Exporter hash CSV` reste disponible pour relancer l'export si le CSV n'etait pas encore pret au moment du premier traitement.

## Nettoyage automatique

Le script `Cleanup-AutopilotHashes.ps1` supprime chaque jour a `03:00` les fichiers `*.csv` et `*.json` de plus d'un jour dans `C:\ProgramData\HyperVCreator\AutopilotHashes`.
