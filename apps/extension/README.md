# Liso browser extension

The Liso password manager for Chrome (MV3), Firefox (MV3, 128+), and Safari (MV3, 15.4+). Built
with [WXT](https://wxt.dev) and TypeScript. Sync, crypto and records come from `@liso/sync-ts` and
`@liso/crypto-ts` (libsodium) in this repo.

## Develop

```sh
pnpm install
pnpm --filter @liso/extension dev            # Chrome, with reload
pnpm --filter @liso/extension dev:firefox
pnpm --filter @liso/extension dev:safari
pnpm --filter @liso/extension build          # .output/chrome-mv3, firefox-mv3, safari-mv3
pnpm --filter @liso/extension build:safari
pnpm --filter @liso/extension zip
pnpm --filter @liso/extension zip:safari
pnpm --filter @liso/extension typecheck
pnpm --filter @liso/extension test           # unit tests, plus the wrangler test if wrangler is installed
pnpm --filter @liso/extension lint
```

Load unpacked:

- Chrome: `chrome://extensions`, turn on Developer mode, click "Load unpacked", choose
  `.output/chrome-mv3`.
- Firefox: `about:debugging#/runtime/this-firefox`, click "Load Temporary Add-on", choose
  `.output/firefox-mv3/manifest.json`.
- Safari (macOS/iOS): build `.output/safari-mv3` and convert it into an Xcode project with
  `./scripts/convert-safari.sh` (see [Safari](#safari) below).

## Safari

Safari requires Web Extensions to be packaged inside a macOS/iOS app bundle via Xcode:

```sh
cd apps/extension
pnpm build:safari
./scripts/convert-safari.sh                  # generates .output/safari-xcode/
# Or in one step (pass extra converter flags like --macos-only or --ios-only after --build):
./scripts/convert-safari.sh --build --macos-only
```

Then:

1. Open the generated `.xcodeproj` under `.output/safari-xcode/` in Xcode and run the host app.
2. In Safari on macOS, enable **Safari > Settings > Developer > Allow Unsigned Extensions** (for
   local development builds).
3. Enable **Liso for Safari** in **Safari > Settings > Extensions** and grant access for the sites
   you want autofill on.

## How it works

| Part       | Chrome                                                               | Firefox                   | Safari                                             |
| ---------- | -------------------------------------------------------------------- | ------------------------- | -------------------------------------------------- |
| Background | Service worker                                                       | Event page                | Non-persistent background / service worker         |
| Clipboard  | Offscreen document (`CLIPBOARD` reason), used only for the clipboard | DOM in the event page     | Direct DOM clipboard (`clipboardWrite`, no offscreen) |
| Realtime   | `AccountSocket` while unlocked and active, with a 20 s keepalive     | Same, no keepalive needed | Best-effort socket + wake/alarm/popup catch-up     |

- When locked or idle for 5 minutes, the socket closes. A 1-minute alarm catches up, and opening
  the popup catches up too.
- Unlock runs Argon2id in the background, never in the popup. The unlocked account key lives only in
  `storage.session` (trusted contexts only), so the vault survives a worker restart but not a
  browser restart. Optional local **PIN unlock** wraps the account key with Argon2id +
  XChaCha20-Poly1305 (defaulting to `storage.session` so browser restart still requires the master
  password), enforces progressive backoff and a hard 5-attempt lockout that wipes the PIN key, and
  honors the 14-day master-password freshness rule. An alarm locks the vault after the auto-lock
  delay (default 15 minutes), and it also locks when the OS locks the screen or goes to sleep
  (`chrome.idle` "locked").
- The encrypted cache is in IndexedDB (the `@liso/sync-ts` engine store).
- Setup: sign in with a recovery phrase, or pair with a signed-in device by QR code. Pick Liso Cloud
  or a self-hosted server. A self-hosted server asks for its host permission at that moment.

## Autofill safety

The background decides every fill from the sender that the browser stamps on the message, never
from fields in the message. It refuses:

- fills while the vault is locked
- pages that are not http or https
- cross-origin iframes (the frame host must equal the top frame host; for cards and identities
  the whole origin must match, and the card security code never goes into any subframe)
- invisible fields: opacity (including `filter: opacity()`), display, `content-visibility`,
  visibility, size, off-screen, clipped, masked or covered (checked with `elementFromPoint`)
- a card or identity on a site the item was never used on, until the user confirms it once
  (confirming adds the site to the item); only fields in the same form as the focused one are
  filled
- logins whose site (eTLD+1) does not match the page; IP addresses and local names need an exact
  host and port
- suggestions the user has not confirmed (confirming one adds the page to the item)

It asks before filling on plain http and on IDN homograph hosts. In real browsers, the inline menu
is rendered inside an extension-origin `<iframe>` (`inline-menu.html`, exposed via
`web_accessible_resources` with `use_dynamic_url: true` on Chromium) connected over a per-instance
nonce-authenticated `MessageChannel` so vault titles and usernames never enter the host page's DOM.
Both the iframe host and the closed-shadow-root save bar are mounted as the last child of `<html>`
at the maximum z-index, and open only on focus that follows a real key, pointer or touch input. A
click counts only when it is a trusted gesture and the menu has been shown, in place and
unobstructed for 500 ms: it re-checks every 100 ms for opacity, filter, clip-path, mask and blend
modes on itself and its ancestors, later siblings, `html::after`, top-layer elements and hit-testing
at its corners, uses Intersection Observer v2 occlusion reports where the browser has them
(Chromium), and checks both the press and the click.

## Permissions

| Permission                                                         | Why                                                                                                   |
| ------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------- |
| `storage`                                                          | Settings in `storage.local`; the unlocked key, pending saves and clipboard state in `storage.session` |
| `alarms`                                                           | Catch-up sync every minute, auto-lock, clipboard clear                                                |
| `idle`                                                             | Lock the vault when the OS locks the screen or sleeps                                                 |
| `activeTab`                                                        | Fill the current tab from the popup, shortcut or context menu                                         |
| `contextMenus`                                                     | Fill, generate and lock from the page menu                                                            |
| `clipboardWrite`                                                   | Copy and auto-clear                                                                                   |
| `offscreen` (Chrome only)                                          | Clipboard writes from the service worker                                                              |
| host `https://api.lisovault.com/*`                                      | Liso Cloud                                                                                            |
| optional `https://*/*`, `http://localhost/*`, `http://127.0.0.1/*` | Requested only for the self-hosted server the user enters                                             |

The content script runs on http and https pages in all frames to detect forms. Browsers show this
as access to all websites.

## Limits and status

- There is no `clipboardRead` permission, so auto-clear cannot check what is on the clipboard. It
  clears only if no newer Liso copy happened, but it also clears anything you copied elsewhere in
  the meantime.
- Verified end-to-end in real Chrome (MV3 service worker, offscreen clipboard, autofill, inline
  menu, clickjacking guard, save bar, realtime sync, options, and live Liso Cloud) and real
  Firefox (MV3 event page, content script, and inline menu), in addition to the automated unit and
  integration test suites.
- Locales live in `public/_locales/` (the same 34 languages as the app; `en` is the source).
  Translations are done by people, and a missing string is never filled with English.

## Third-party data

- **Public Suffix List** (https://publicsuffix.org), Mozilla Public License 2.0
  (https://mozilla.org/MPL/2.0/). Bundled from `packages/pack-formats/data/psl.json`, generated
  from the pinned `public_suffix_list.dat` next to it (original notice kept). It decides which
  hosts are the same site for autofill. The list is never downloaded at runtime.
