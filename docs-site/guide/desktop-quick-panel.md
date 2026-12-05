---
title: "Desktop Quick Panel"
description: "Copy 2FA codes, passwords and usernames from the menu bar or system tray on macOS, Windows and Linux with a global shortcut, without opening the full app."
---

# Desktop Quick Panel

The quick panel is a small window for copying 2FA codes, passwords and usernames without opening
the full Liso app. It lives in the macOS menu bar, the Windows notification area or the Linux
system tray, and opens from any app with a keyboard shortcut.

## Availability

| macOS | Windows | Linux | iOS, Android, Web |
|---|---|---|---|
| Menu bar | Notification area | System tray (see [Linux notes](#linux-notes)) | Not available |

## Open the quick panel

- **Shortcut:** **⌘⇧Space** on macOS, **Ctrl+Shift+Space** on Windows and Linux.
- **Icon:** click the Liso icon in the menu bar or tray.
- **Icon menu:** right-click the icon and choose **Quick Panel**. The menu also has **Open Liso**,
  **Lock** and **Quit Liso**, and nothing else. Item names, usernames and codes never appear there.
- **Linux:** the **Quick Panel** action in your app launcher, or run `liso --quick-panel`.

The panel opens next to the icon (on Linux, near the pointer). While it's open the main window is
hidden; it comes back where it was when the panel closes.

## Find and copy

The panel has a search field (empty each time it opens) and four tabs:

| Tab | Shows |
|---|---|
| **Favorites** | Your favorite items |
| **Recent** | Items you copied from the panel since the last unlock, then recently changed items |
| **All** | Every item |
| **2FA** | Every 2FA code, with the live value and a countdown ring |

Typing searches all items (on the 2FA tab, all codes). Each row has **Copy Username**,
**Copy Password** and **Copy Code** buttons, depending on what the item holds.

After a copy, the panel shows **Copied to Clipboard** and closes.

### Keyboard shortcuts

| Action | macOS | Windows, Linux |
|---|---|---|
| Move the selection | ↑ / ↓ | ↑ / ↓ |
| Copy the main value (the code on the 2FA tab, otherwise the password) | Enter | Enter |
| Copy the password | ⌘C | Ctrl+C |
| Copy the username | ⌘B | Ctrl+B |
| Open the item in the main window | ⌘O | Ctrl+O |
| Close the panel | Esc | Esc |

The footer has **Open Liso** and **Lock**.

## Security

The quick panel is part of the same app and uses the same lock.

- **Locked vault:** the panel shows only an unlock view (biometrics, passkey, PIN or master
  password) and no items.
- **Auto-lock** applies as in the app. **Lock** in the panel or the icon menu locks at once.
- **Protected items** show "Protected" instead of the username, never show their code, and ask
  you to authenticate before any copy.
- **Clipboard:** copies get the same protection as the app: cleared after your
  **Clear Clipboard After** time and when the vault locks.
- **Focus:** the panel closes when it loses focus and forgets the search and selection.
- **Screen capture:** on macOS and Windows the panel is hidden from screenshots and screen sharing.
  On Linux it isn't, because the system has no support for it.

## Settings

Open **Settings → Security → Desktop** in the Liso desktop app.

| Setting | What it does | Default |
|---|---|---|
| **Keep Liso in the Menu Bar** (macOS) / **Keep Liso in the System Tray** (Windows, Linux) | Closing the window keeps Liso running in the menu bar or tray. Turn it off to make closing the window quit Liso. | On |
| **Open at Login** | Starts Liso when you sign in to your computer. Windows and Linux start in the tray without a window; macOS opens Liso normally. | Off |
| **Quick Panel Shortcut** | The global shortcut. Click it and press a new combination; it needs ⌘, Ctrl or Alt. **None** turns it off; **Reset to Default** restores ⌘⇧Space / Ctrl+Shift+Space. | ⌘⇧Space / Ctrl+Shift+Space |
| **Require Touch ID to Copy Passwords** (macOS) / **Require Windows Hello to Copy Passwords** (Windows) / **Require Authentication to Copy Passwords** (Linux) | Asks before the quick panel copies a password. 2FA codes and usernames stay one click. | Off |

With **Keep Liso in the Menu Bar / System Tray** on, quit Liso with **Quit Liso** in the icon menu
(or ⌘Q on macOS).

The password-copy check uses Touch ID on a Mac with biometric unlock turned on. Otherwise it uses
your usual unlock methods in order: a passkey (Windows Hello on Windows), then your PIN, then your
master password.

## Plans

On Liso Cloud Free, 2FA codes are Premium. The **2FA** tab shows a lock and **Upgrade** (which
opens the plans in the main window) instead of the code, and rows on other tabs have no
**Copy Code** button. Copying usernames and passwords stays free. On This Device Only and
self-hosted servers, nothing is locked. See [Plans](/guide/plans).

## Linux notes

- **Stock GNOME has no system tray.** Liso then says "No system tray found. On GNOME, install the
  AppIndicator extension to see the Liso icon." Without a tray, closing the window quits Liso, and
  the panel opens with the shortcut or the **Quick Panel** launcher action.
- **Wayland:** your desktop may ask you to allow the global shortcut, or may not support global
  shortcuts at all. Add a custom shortcut in your desktop's keyboard settings that runs
  `liso --quick-panel`. That works everywhere.
- **Screen capture:** the panel can't be hidden from screenshots and screen sharing on Linux.

## Troubleshooting

- **"That shortcut is taken by another app or the system. Choose a different one."** Another app,
  such as an input method or launcher, already uses that combination. Pick another in
  **Quick Panel Shortcut**.
- **The shortcut does nothing on Linux:** see [Wayland](#linux-notes) above, or use the launcher
  action.
- **No Liso icon on Linux:** install the AppIndicator extension on GNOME, or use the shortcut.
- **"Finish setting up Liso in the main window first."** Create or restore your vault in the main
  window, then try the panel again.
- **"Couldn't change the login item. Check your system settings."** Your system blocked
  **Open at Login**. Allow Liso in your system's login items settings.
- **Liso quits when I close the window:** turn on **Keep Liso in the Menu Bar** or
  **Keep Liso in the System Tray**.

## Related

- [Security Settings](/guide/security-settings)
- [Authenticator](/guide/authenticator)
- [Browser Extension](/guide/browser-extension)
- [Autofill and Passkeys](/guide/autofill-and-passkeys)
