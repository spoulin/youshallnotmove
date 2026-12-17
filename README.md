<p align="center">
  <img src="Icon/AppIcon.png" width="200" alt="YouShallNotMove icon: a gnarled staff nailing a window by its title bar">
</p>

# YouShallNotMove

[![Buy Me a Coffee](https://img.shields.io/badge/Buy%20Me%20a%20Coffee-support-FFDD00?logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/stephanepoulin)

[![Download YouShallNotMove for macOS](https://img.shields.io/badge/Download-YouShallNotMove%20for%20macOS-4B3A9A?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/spoulin/youshallnotmove/releases/latest/download/YouShallNotMove.dmg)

For macOS 13 or later, on Apple silicon and Intel Macs. See [Install](#install).

A macOS menu bar app that keeps your windows where you put them.

A click on a title bar with a shaky hand moves the window by one or two pixels.
YouShallNotMove saves a place for each app's windows, puts them there when the app starts,
and blocks window drags while a window is at its saved place, unless you hold a modifier key
(⌘ by default). Away from its saved place, a window moves freely.

## How it works

- A window is locked only when it is exactly at its saved place (4 px of tolerance).
  A window away from its saved place, or of an app without one, moves freely.
- An event tap watches left mouse clicks and drags.
- Click on a native title bar or an empty toolbar area: the mouse-down is held back.
  - Released within 4 px: the click is replayed, so the window still activates.
  - Dragged further: the drag is cancelled.
- Elsewhere (window background drags, custom title bars like Chrome's tab strip):
  - As soon as the window moves, a mouse-up ends the window server drag.
  - The window goes back to its original frame.
  - A one-pixel glitch can remain.
- Hold the modifier key when you click to move the window normally.
- Resizing from an edge, double-clicking a title bar and the green button are not blocked.

## Install

1. Click **Download** above to get `YouShallNotMove.dmg`, then open it.
2. Drag YouShallNotMove onto Applications.

   <img src="Resources/install-dmg.png" width="440" alt="The YouShallNotMove disk image: drag YouShallNotMove onto Applications">

3. Open YouShallNotMove from Applications. The first time, macOS says it can't check it, because
   it doesn't come from the App Store or from a developer known to Apple. Click **Done**, not
   Move to Trash.

   <img src="Resources/install-not-opened.png" width="260" alt="macOS: YouShallNotMove.app Not Opened, with Move to Trash and Done">

4. Open **System Settings › Privacy & Security**, scroll down to **Security**, and click
   **Open Anyway** next to the message about YouShallNotMove. Confirm with your password or
   Touch ID, then click **Open Anyway** once more.

   <img src="Resources/install-open-anyway.png" width="440" alt="System Settings, Privacy & Security: YouShallNotMove.app was blocked to protect your Mac, Open Anyway">

5. YouShallNotMove asks for Accessibility access, which it needs to see and stop window drags:
   allow it in **System Settings › Privacy & Security › Accessibility**.

Steps 3 and 4 are needed once only. Clicked Move to Trash by mistake? Open the disk image again,
drag the app onto Applications, and start over at step 3.

To update, choose **Check for Updates…** in the menu bar menu: it opens the page of the latest
version. Download it and drag it onto Applications again, replacing the old one. Every release is
signed with the same certificate, so the Accessibility access stays.

## Build and install

Requires the Xcode command line tools.
Get the `Vendor/SharedMacKit` submodule first: `git submodule update --init` (or clone with
`--recurse-submodules`).

```bash
./build.sh
```

The script builds `YouShallNotMove.app`, signs it, installs it in `~/Applications` and launches it.

- It signs with `SIGN_ID` when set, else your first "Apple Development" identity, else ad hoc.
- A stable identity keeps the Accessibility permission across rebuilds.

On first launch, allow YouShallNotMove in System Settings › Privacy & Security › Accessibility.

### Releases

A version tag publishes a release: the Release workflow (`.github/workflows/release.yml`) builds
YouShallNotMove for Apple silicon and Intel, signs it, makes `YouShallNotMove.dmg` and attaches
it to a GitHub release, which the Download link above always points to.

```bash
git tag v1.0.0
git push origin v1.0.0
```

- Releases are signed with a self-signed certificate, "YouShallNotMove Release Signing", kept in
  the repository secrets `SIGNING_P12` and `SIGNING_P12_PASSWORD`. It isn't tied to an Apple
  account, so macOS asks to Open Anyway the first time; but it stays the same from one version
  to the next, so macOS keeps the Accessibility access after an update.
- To make the disk image on your Mac: `pip3 install dmgbuild`, then
  `UNIVERSAL=1 NO_INSTALL=1 ./build.sh` and
  `NAME=YouShallNotMove tools/make-dmg.sh build/YouShallNotMove.app YouShallNotMove.dmg`.

## Menu

- **You shall not move!**: turn the lock on or off.
- **Toggle shortcut**: a shortcut that turns the lock on or off from any app, ⌃⌥⌘L by default.
  - **Change…** opens a small window: press the new shortcut, or Esc to cancel.
  - It needs ⌘, ⌥ or ⌃ with a key, or a function key alone.
  - A short sound tells whether the lock is now on (Tink) or off (Pop).
- **Block during the drag**: block as described above, or only snap the window back on release.
- **Windows and Saved Places…**: a window with all the screens to scale and every open window
  on them, in their stacking order, and the list of these windows.
  - Each window shows whether it is **In place, locked**, **Moved**, without a saved place, or
    whether its saved place's screen is missing. Hover a moved window to see its saved place.
  - Check windows, then **Save** keeps their current position as their saved place.
    **Check Moved Windows** checks those that moved.
  - **Put Back** puts one window back at its saved place, where it is locked again; the button at
    the bottom puts all the moved windows back.
  - Opening YouShallNotMove again from the Finder or Spotlight also shows this window.
- **Saved Places**:
  - **Save the Place of “App”**: the current position of the last app's window becomes its saved place.
  - **Put “App” Back in Place**, **Put All Windows Back in Place**.
  - The open apps without a saved place are listed last: click one to save the place of its window.
  - One submenu per saved place:
    - **At App Launch Only** (the default) or **Every New Window**: when the place is applied.
    - **Skip When “Screen” Is Not Connected**: without that screen, the window opens where macOS
      puts it. Unchecked, it goes to another screen with the same proportions.
    - **Filter by Window Title…**: only windows whose title contains a text, for apps whose
      windows each need their own place.
    - **Put Back Now**, **Replace with Current Position**, **Delete**.
  - An app that isn't in a bundle, like the Android emulator, is known in this file by its
    executable's name (`qemu-system-aarch64`). All emulators share it: filter by title to give each one its place.
  - Places are stored as fractions of the screen's usable area, with the screen's name, in
    `~/Library/Application Support/YouShallNotMove/placements.json` (**Edit Saved Places File…**).
    The places of Placeur, the app this comes from, are imported on first launch.
- **Move key**: ⌘, ⌥, ⌃ or ⇧. Moving a window at its saved place with this key frees it, until it
  is back at its saved place.
- **Always free apps**: the windows of a checked app move freely, without the move key, even at
  their saved place.
- **Always locked apps**: the windows of a checked app stay locked even away from their saved place,
  or without one.
  - Both menus list the open apps, and the checked apps that are not open.
  - An app is in one list at most: checking it in one list unchecks it in the other.
- **Refusal sound**: the sound played when a move is refused, and its volume. Choosing one plays it.
- **Keep Windows Away from Screen Edges**: maximized and tiled windows stay a margin away from the
  screen edges, chosen in **Margin** (8 to 40 px, 12 by default). Off by default.
  - **Margins On**: only the screen with the Dock (the default), or all screens. Each screen
    keeps the margin from its own menu bar, and from the Dock when it shows there.
  - Windows are moved through Accessibility once the mouse button is up, so it never fights a drag.
  - It comes from the WindowMargins module of `Vendor/SharedMacKit`. When another app with margins
    on has a higher priority, it handles them and the menu says so.
  - It also keeps clear the zones other apps share, such as Solpaper's text, even from the
    App Store version of Solpaper, which can't move windows itself.
- **Open at login**: launch at login.

The menu is in English, or in French when macOS is in French.
The French texts are in `Resources/fr.lproj/Localizable.strings`.

## Sounds

- `Sounds/make-sounds.py` synthesizes the sci-fi beeps as WAV files, which `build.sh` copies into the app.
- Change `PITCH` in it to make them deeper or higher.
- The other choices are macOS system sounds.

## Icon

- `Icon/make-icon.swift` draws the icon with Core Graphics: a gnarled staff nailing a window by its title bar.
- It also draws two earlier designs: `swift Icon/make-icon.swift out.png staff` or `seal`.
- `Icon/make-icns.sh` turns it into `Icon/AppIcon.icns`, which `build.sh` copies into the app.
- `Icon/AppIcon.png` is a 512 px copy for this README.

## Debugging

- Log: `~/Library/Logs/YouShallNotMove.log`.
- `YouShallNotMove --probe <file>` writes the Accessibility roles found at the top of each visible window.
  Run it through `open -n -a YouShallNotMove --args --probe <file>` so it gets the app's permission.

## Support

If YouShallNotMove saves your windows (and your nerves), you can buy me a coffee.

<a href="https://buymeacoffee.com/stephanepoulin"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me a Coffee" height="40"></a>

Made by [Stéphane Poulin](https://www.stephanepoulin.com).
