# WoW WTF Backup

The `WTF` folder is where WoW keeps your keybinds, macros, UI layout, chat settings, and addon settings/SavedVariables. Here's some scripts to help you backup your stuff, since doing it manually is so 1999.

> [!TIP]
> Log out of WoW (or type `/reload`) before backing up. WoW only saves addon settings when you log out or reload, so recent changes might otherwise be missing.

## How to win at the backup game

### Windows

Open **PowerShell** and run:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Ghostopheles/wow-backup-scripts/refs/heads/master/backup-wtf.ps1)))
```

### macOS, Linux, or Git Bash (🤓) on Windows

Open a terminal and paste:

```bash
curl -fsSL https://raw.githubusercontent.com/Ghostopheles/wow-backup-scripts/refs/heads/master/backup-wtf.sh | bash
```

## Parameters

| What | PowerShell | Bash |
|---|---|---|
| Back up every game version | `-All` | `--all` |
| Back up only some versions | `-Flavors retail,classic` | `--flavors retail,classic` |
| Backup destination | `-Destination "D:\WoW Backups"` | `--destination ~/WoW-Backups` |
| WoW install path | `-InstallPath "C:\Games\World of Warcraft"` | `--install-path "/Applications/World of Warcraft"` |

**Windows example:** back up everything to `D:\WoW Backups` without any questions:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Ghostopheles/wow-backup-scripts/refs/heads/master/backup-wtf.ps1))) -All -Destination "D:\WoW Backups"
```

**macOS / Linux example:** back up only Retail to `~/WoW-Backups`:

```bash
curl -fsSL https://raw.githubusercontent.com/Ghostopheles/wow-backup-scripts/refs/heads/master/backup-wtf.sh | bash -s -- --flavors retail --destination ~/WoW-Backups
```

## Running a downloaded copy

If you'd rather download the script and keep it:

```powershell
powershell -ExecutionPolicy Bypass -File .\backup-wtf.ps1
```

```bash
bash backup-wtf.sh
```

## Restoring a backup

1. Close WoW.
2. Open your WoW folder, then the game flavor you're restoring settings for (like `_retail_`, etc.).
3. Rename the existing `WTF` folder to `WTF.old`, just in case.
4. Extract the backup zip. It contains a `WTF` folder, which goes right next to `Interface`, `Logs`, `Errors`, etc.
5. Start WoW, if nothing blows up, then you can probably delete the `WTF.old` folder (unless you're really paranoid).
