# disky-bar

A macOS menu-bar app for [disky](https://github.com/biliboss/disky), the disk analyzer and
cleanup CLI: the disk at a glance in the status item's popover, scans, the largest folders and
the cleanup candidates, without a terminal.

**Status: 0.2.0: search in the last scan.**

The app is a client of the `disky` CLI (its JSON output); disky itself is installed separately
(`cargo install disky`, 0.11 or newer).

## What it does

- **One status item per watched disk**: a vertical bar filled by the used share, and the free space
  in GB; six styles from a bare bar (3 pt) to a wide one with the name and unit, or your own (Settings). It turns orange, then red, when the disk runs low, and posts one notification per crossing.
  Free space is re-read every 10 s.
- **A popover per disk** (click an item): the disks, the selected disk's usage, its last scan per
  folder (Scan now / progress / Cancel) and its stored scans.
- **Search** in the last scan by name: a substring or a glob (`*.pdf`, `IMG_????.jpg`), all words
  must match; case-sensitive on or off; the whole disk or one folder (also "Search Here" from the
  Folders tab); files, folders or both; seven orders. A click reveals the item in Finder; an item
  gone since the scan is marked. Nothing is deleted from search.
- **Tabs**: the largest folders (with a drill-down), files and file types of the scanned folders; what
  grew between the last two scans; and cleanup candidates (`node_modules`, `target`, …) that move to the
  Trash only after a confirmation that lists every folder. A growth alert names what filled the disk.
- **Scans** run one at a time in the background, daily by default (weekly or off), on the power
  adapter. Each scan is a snapshot file the app owns; disky's own data folder is never touched.
- **Settings**: which disks are watched, their short names and order, the folders to scan, the
  schedule, retention, menu-bar text, low-space thresholds, the disky binary, open at login.
- English and Russian, by the system language.

## Install

Download `DiskyBar-0.2.0.zip` from the [Releases](https://github.com/tapyard/disky-bar/releases)
page, unzip, and move `DiskyBar.app` to `/Applications` (or `~/Applications`). The app is ad-hoc signed, not notarized:
on the first launch macOS refuses to open it — Control-click the app, choose **Open**, then **Open**
again (or allow it in System Settings › Privacy & Security). Install disky first
(`cargo install disky`). The app registers itself to open at login when it runs from
`/Applications` or `~/Applications`; Settings turns that off.

## Build

Requires macOS 14.2+, Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
scripts/macos.sh test      # swift test of DiskyKit (headless)
scripts/macos.sh build     # Debug app, tmp/target-xcode/Build/Products/Debug/DiskyBar.app
scripts/macos.sh app       # Release app, tmp/app/DiskyBar.app (ad-hoc signed)
scripts/macos.sh install   # Release app copied to /Applications and ready to open at login
scripts/macos.sh icon      # regenerate AppBundle/AppIcon.icns
```

`SMOKE_TEST.md` lists the hand checks of the AppKit glue.

## Layout

- `Sources/DiskyKit/` — everything that is not an AppKit scene: the disky client (`Disky/`),
  snapshot storage and settings (`Storage/`), disks and volumes (`System/`) and the `@MainActor`
  features (`Features/`: `AppModel`, scan queue, schedule, low-space monitor, glyph geometry).
- `Sources/DiskyBar/` — the app: status items, popover, Settings window.
- `project.yml` — the XcodeGen spec (the generated `.xcodeproj` is not committed).
