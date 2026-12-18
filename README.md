# FinderCmdX 1.4.0

FinderCmdX adds cut and paste for files and folders in Finder.

## Requirements

This build requires an Apple silicon or Intel Mac running macOS 13 Ventura or later. The app is ad hoc signed and has not been notarized by Apple. macOS may block a copy downloaded from the web or received by email or chat.

## Getting started

1. Extract the ZIP and open FinderCmdX.app. Look for the scissors in the menu bar.
2. When macOS requests Accessibility permission, open System Settings and enable FinderCmdX. You can also choose **Open Accessibility Settings** from the scissors menu.
3. Check that the menu shows **Active in Finder**.

The interface follows your macOS language preferences. English, Italian, German, Polish, Spanish, French, Portuguese, and Dutch are available. English is the fallback.

## Shortcuts

- Select a file or folder in Finder and press **⌘X**. The scissors turn orange when the selection is ready to move.
- Open the destination folder and press **⌘V** to move the selection. Finder handles filename conflicts.
- Use **⌘C → ⌘V** to copy as usual. A new copy cancels a pending move.
- In the scissors menu, choose **Shortcuts** and select **Cmd**, **Ctrl**, or **Both**. This controls which shortcut can cut and move files. **Cmd** is the default for new installations. An existing enabled Ctrl option migrates to **Both**. FinderCmdX remembers your choice.

FinderCmdX works while it is running. To quit, choose **Quit FinderCmdX** from the scissors menu.

## Updates

Choose **Check for Updates…** from the scissors menu. If a newer stable GitHub release is available, choose **Download and Install**. FinderCmdX checks the archive against the SHA-256 digest published by GitHub and validates the app bundle before replacing the current copy and relaunching. Install FinderCmdX in a folder your account can modify, such as Applications on a Mac you administer.

## After an update

The signature changes when the app is rebuilt. If the new version is still waiting for Accessibility permission, remove the old FinderCmdX entry from Accessibility settings and add and enable the updated app.

## Build from source

With full Xcode 27.3 or later, run `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ./build.sh`. The build produces a universal binary and compiles the three-layer Liquid Glass icon with `actool`. Earlier macOS versions use the bundled classic icon. The locally signed app is created at `build/FinderCmdX.app`.
