# Smoke test: the macOS app

The AppKit glue that has no unit test (the status items, the popover, the Settings window, the login
item, notifications) is checked here by hand on a real Mac. Run it after any change under
`Sources/DiskyBar/App/`, after a change to a view, and before a release.

Every check has **Steps** and **Expected**; it fails when any expected line does not hold.

## Setup

1. Build both flavours: `scripts/macos.sh build` (Debug, with the launch hooks, in
   `tmp/target-xcode/Build/Products/Debug/DiskyBar.app`) and `scripts/macos.sh app` (Release, in
   `tmp/app/DiskyBar.app`; fails if the Release binary holds a Debug-only hook).
2. A **scratch state**, never the person's own: a throwaway defaults suite and snapshot folder, and
   no login item:

   ```sh
   SCRATCH=$(mktemp -d "$PWD/tmp/smoke.XXXXXX")
   open -n --env DISKYBAR_DEFAULTS_SUITE=diskybar-smoke --env DISKYBAR_STORE="$SCRATCH/snapshots" \
        --env DISKYBAR_SKIP_LOGIN_ITEM=1 tmp/target-xcode/Build/Products/Debug/DiskyBar.app
   ```

   `--env DISKYBAR_TEST_OPEN_POPOVER=2` opens the popover of the second status item one second after
   launch (for a UI driver that cannot click an item hidden by a menu-bar manager).
3. A menu-bar manager (Ice, Bartender) may hide new items: move them into the visible section.
4. When done: quit from the popover, `defaults delete diskybar-smoke`, remove `$SCRATCH`.

Never point a scan at the person's real folders from this test: use Settings › Folders to scan to
choose a generated tree under `tmp/`.

## 1. The status items

- [ ] **One item per watched disk.** Steps: launch with a fresh suite. Expected: an item for the
      startup disk and one for every disk that has a volume mounted inside the home folder (here:
      `HD` and `SSD`); no window opens, no Dock icon.
- [ ] **Bar and text.** Expected: a thin (3 pt) vertical bar filled from the bottom by the used share and,
      beside it, the disk's short name over the free space as a bare number in condensed bold (`545`,
      `7.4` below 10 GB, never TB, no unit). The numbers match Finder's "Get Info" of the disk's volume
      (± a refresh, rounded down).
- [ ] **Tooltip.** Steps: hover an item (any style). Expected: `HD — 545 GB free of 995 GB (45 % used)` (Russian with
      the system language); VoiceOver reads the disk's name, the free space and the percentage.
- [ ] **As narrow as possible.** Expected: the item is as wide as its image (about 23 pt for `HD 545`, 21 pt
      for `SSD 7.4`, 26 pt for `HD 45%`, 3 pt for the bar alone) with nothing clipped at either end and
      the bar not squeezed. If the image is clipped or scaled, raise `DiskGlyphRenderer.itemPadding`.
- [ ] **Light and dark menu bar.** Steps: switch the system appearance, and a wallpaper that makes
      the bar light/dark. Expected: bar and text stay readable; a coloured (orange/red) item too.
- [ ] **No jitter.** Steps: watch an item while free space changes (copy a big file). Expected: the
      item keeps its width and position while the number of digits stays the same.
- [ ] **10 s refresh.** Steps: free or fill a few GB. Expected: the item follows within ~10 s; it
      also updates at once after mounting or unmounting a disk and after wake from sleep.
- [ ] **Low space.** Steps: Settings › Low space: set a warning threshold above the current free
      space. Expected: the bar turns orange (red for critical), one notification is posted, and no
      second one while the disk stays low.
- [ ] **Styles.** Steps: Settings › Menu bar: pick each preset in turn (Bar only, Number only, Compact,
      Vorssaint, Text, Wide). Expected: every row shows a live preview of the watched disks drawn like
      the real items, with its width in pt (narrowest to widest); the real items change at once, are as
      wide as the preview says and nothing is clipped. In **Vorssaint** the name stands left of the bar,
      one letter under another (at most 3 letters tiny, a 4-letter name smaller, all inside the bar's height).
- [ ] **Custom.** Steps: change the bar width (2–8 pt), switch the bar off, choose another name placement
      or value. Expected: the Custom row is selected and its preview follows; the last visible component
      cannot be switched off (the bar comes back); choosing a preset sets the controls again.
- [ ] **Without a bar.** Steps: a style without a bar (Number only, Text), then a disk below the warning
      threshold. Expected: the number turns orange, then red.
- [ ] **Order and disks.** Steps: Settings › Disks: move a disk up/down, switch one off/on.
      Expected: the items follow the list order, left to right, and disappear/appear.
- [ ] **Disconnected disk.** Steps: eject the SSD; with "Show disks that are not connected" on, then
      off. Expected: its item is greyed with `–` (only the greyed bar when the text mode is None), then gone; it returns when the disk is mounted.

## 2. The popover

Each step starts from the popover closed.

- [ ] **A click opens the popover under that item, for that disk.** Steps: click the `SSD` item.
      Expected: the panel opens under it, arrow included, on **Overview** with the SSD's chip selected.
- [ ] **Left and right click do the same.** Steps: right-click an item. Expected: it opens, then closes.
- [ ] **A second click closes it, and does not reopen it.** Steps: click the same item twice.
      Expected: open, closed, and it stays closed.
- [ ] **Another item moves it.** Steps: with the panel open under `HD`, click `SSD`. Expected: the
      panel is now under `SSD` with that disk selected; `HD`'s item is not left highlighted.
- [ ] **Chips switch the disk.** Steps: click the other chip. Expected: Disk usage, Last scan and
      Snapshots show that disk.
- [ ] **Escape / outside click / another app.** Expected: each closes it; no item stays highlighted.
- [ ] **Look.** Expected: the layout of the reference screenshot — brand mark, rounded tab bar with
      the selected tab on an orange-tinted square, small-caps title with the sliders button,
      one card with hairline-separated sub-sections, wide **Settings** and **Quit** buttons.
- [ ] **Height cap.** Steps: on a short display, or with many scan roots. Expected: only the card
      scrolls; the tab bar and footer stay.
- [ ] **Sliders button and Settings.** Expected: both close the popover and open the Settings window
      in front.
- [ ] **Quit.** Expected: the app exits; a running scan is cancelled and its `.partial.db` file is
      gone (`ls "$SCRATCH/snapshots/*/"`).

## 3. Scans

- [ ] **Scan now.** Steps: in Settings choose a small generated folder as the SSD's only scan root;
      press **Scan now**. Expected: progress (files, bytes) with a spinner, then "just now · … files ·
      … GB"; Snapshots shows 1 stored scan.
- [ ] **One at a time.** Steps: press **Scan now** on a disk with several roots. Expected: the first
      root scans, the others say "Waiting for another scan".
- [ ] **Cancel.** Steps: start a scan of a large folder, press **Cancel**. Expected: the scan stops
      within a few seconds, no new snapshot, no `.partial.db` left, no error banner.
- [ ] **Periodic scan.** Steps: with `Daily` and the newest snapshot older than 24 h (or none),
      relaunch. Expected: the scan starts by itself (only on the power adapter when so set; unplug to
      check).
- [ ] **disky missing.** Steps: Settings › disky: Choose… a non-disky file. Expected: Overview says
      disky was not found/unsupported with an **Open Settings** button; **Detect again** recovers.

## 4. Settings and system

- [ ] **Persistence.** Expected: every setting survives a relaunch with the same suite.
- [ ] **Login item.** Steps: launch the Release app from `tmp/app`. Expected: "Open at login" is off
      and disabled with the explanation. Copy the app to `/Applications` (`scripts/macos.sh install`),
      launch it without `DISKYBAR_SKIP_LOGIN_ITEM`: it registers itself once (macOS shows its notice);
      Settings shows it on; switching it off removes it from System Settings › Login Items.
- [ ] **Full Disk Access.** Steps: press **Open Privacy Settings**. Expected: the Full Disk Access pane.
- [ ] **Russian.** Steps: launch with `-AppleLanguages "(ru)"`. Expected: popover, Settings and
      notification texts are Russian.

## 5. The tabs (Folders, Files, Types, Growth, Cleanup) and the Review sheet

Use the scratch scan root (a generated tree under `tmp/` with `node_modules`, `target`, big files),
never the person's folders. Scan it twice, with a change in between, for Growth.

- [ ] **No scan yet.** Steps: open each of tabs 2–6 on a disk that was never scanned. Expected: "No scan
      yet" with **Scan now** (or "Scanning…" while it runs), no error.
- [ ] **Overview "Scanned".** Expected: "Scanned: X of Y used is in the scanned folders" under the usage
      numbers once a scan exists; X is the size of the scanned tree.
- [ ] **Folders.** Expected: the root's children, largest first, with bars; a click on a folder opens it
      and the breadcrumb shows the path; a crumb goes back; ⌥-click and the context menu reveal in Finder.
- [ ] **Files / Types.** Expected: the 15 largest files, the 12 largest extensions (`no extension` for
      files without one); a file row reveals it in Finder; the context menu offers Reveal and Copy Path.
- [ ] **Growth.** Steps: after the second scan. Expected: changed folders with new / gone / grew / shrank
      badges, `+4 MB`, a rate per day, drill-down like Folders. With one scan: "Growth needs two scans".
- [ ] **Cleanup list.** Expected: the candidates grouped by category with totals, nothing checked; a
      folder on another disk (a mounted volume inside the root) is not listed.
- [ ] **Move to Trash… (scratch tree only).** Steps: check one `node_modules`, press **Move to Trash…**.
      Expected: a confirmation with the full path, size, total, the scan's age and the Trash text;
      **Cancel** is the default button; **Move to Trash** moves the folder into the Trash of the volume
      the tree is on (`.Trashes/<uid>` on an external volume), the result says "Moved to the Trash" and
      the freed size; **Rescan** starts a scan.
- [ ] **Old scan.** Steps: make the newest snapshot older than 24 h (set the clock or wait). Expected:
      the confirmation offers **Rescan this folder** instead of **Move to Trash**.
- [ ] **Review…** Steps: scan until there are more scans than "Keep the last N". Expected: Overview
      shows "N old, X"; **Review…** lists those scans (never the newest); **Delete** removes only the
      checked ones and the list updates.
- [ ] **Growth alert.** Steps: add more than the threshold (Settings default 10 GB; lower it for the
      test) to the scratch tree, scan. Expected: one notification "SSD: +N GB since …" naming the
      folder; a click opens that disk's popover on **Growth**.
