![Crumbs](Screenshots/banner-light.png)

# Crumbs

A calm cleaner for your Mac. It shows what's taking up space and what's safe to clear: caches, temporary files, leftovers from apps you've deleted, developer build files, old installers and broken startup items. It also uninstalls apps properly, with the files they leave around your Library.

Nothing is ticked for you, and everything goes to the Trash, so you can put it back.

## Build

You need Xcode or the Command Line Tools (`xcode-select --install`). Then run:

```bash
cd Crumbs
./build.sh
mv build/Crumbs.app /Applications/
```

You can also run `open Package.swift` to open the package in Xcode and press ⌘R.

## Use

1. Pick an app from the sidebar, or drop any `.app` onto the window.
2. Look over what it found:
   - **Checked** items matched by bundle ID or exact app name, so they're safe to remove.
   - **"Check"** items were matched on weaker evidence, such as a generic name or a folder shared by the same developer (for example Microsoft Office's group container, which Word and Excel both use). These start unchecked.
   - **"Admin"** items are owned by root. Finder will ask for your password.
3. Click **Uninstall** (⌘⌫). If the app is running, Crumbs quits it first.

Nothing gets deleted outright. Everything goes to the Trash, so you can put it back.

**Reset App** clears an app's ticked settings and data but keeps the app. The sort button above the app list orders apps by size or by least recently opened.

## Overview

The opening screen. Runs every cleanup tool and shows each thing it found as a crumb, sized by the space it takes. Solid crumbs are safe to clear, faint ones need a look first. Click one to open its tool. Your own large files aren't crumbs, so they only get a row.

## Storage

Shows what's using your disk, by category and by app, with each app's data and cache added in. Open a category to look inside folders and remove your own files. App data, synced files and hidden files are locked here. **Empty** deletes the Trash for good, which is the only thing Crumbs can't undo.

**System Data** opens too, with an explanation for each part. Whatever can't be measured is shown as its own line, so the parts always add up.

## Clean Up tools

Nothing is ticked for you here, and everything goes to the Trash.

- **Caches**: temporary files from apps and tools, plus logs.
- **Temporary Files**: hidden temp files untouched for 3 days, hidden caches and unfinished downloads. Skips anything a program has open.
- **Leftovers**: files whose app seems to be gone.
- **Developer**: Xcode build data, package caches, simulators unused for 90 days, and `node_modules` in projects untouched for 60 days.
- **Large & Old Files**: big files in your home folder, by size and last use.
- **Installers**: disk images, packages and zips in Downloads and on the Desktop.
- **Startup Items**: launch agents and daemons. Removing an agent also stops it.

Every item is marked **Safe**, **Check first** or **Be careful**. Point at the label to see why. Nothing is ticked for you, but **Select Safe** ticks everything marked Safe.

## Permissions

- **Full Disk Access** (System Settings → Privacy & Security): without it, macOS hides some data that belongs to other apps. The button at the bottom of the sidebar takes you there.
- **Automation → Finder**: macOS asks for this the first time Crumbs removes a protected item.

`build.sh` signs with your Apple Development certificate if you have one, so Full Disk Access should survive rebuilds. Without one it signs ad hoc, and macOS may ask again.

## Where it looks

User `~/Library` and system `/Library`: Application Support, Application Scripts, Containers, Group Containers, Preferences (and ByHost), Caches, HTTPStorages, WebKit, Cookies, Saved Application State, Logs, DiagnosticReports, LaunchAgents, LaunchDaemons, PrivilegedHelperTools.

Apple's own apps (`com.apple.*`) are hidden.

## Code map

| File | What it does |
|---|---|
| `AppLibrary.swift` | Lists apps in /Applications and ~/Applications |
| `LeftoverScanner.swift` | Matching rules and search locations. This is where to tune results |
| `Inventory.swift` | Works out which apps are installed |
| `Cleanup.swift` | The Clean Up scanners |
| `Storage.swift`, `StorageView.swift` | Measures the disk, and the Storage screen |
| `Remover.swift` | Moves items to the Trash, with Finder as the fallback for protected items |
| `Store.swift` | App state |
| `ContentView.swift`, `AppDetailView.swift`, `ToolView.swift` | UI |
| `OverviewView.swift` | The Overview screen |
| `CrumbField.swift` | How the crumbs move. Pull, drag and stir strength are in `advance` |
| `Temporary.swift` | Temporary files and the System Data breakdown |
| `Design.swift` | Colours and shared UI parts |
