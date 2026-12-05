#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Installs the `liso` CLI from a GitHub release of Liso-Vault/liso on macOS or Linux, after
# checking the download.
#
#   bash install.sh [--version X.Y.Z] [--dir DIR] [--bin-dir DIR] [--require-cosign | --no-cosign]
#                   [--verify-only] [--yes]
#
#   --version X.Y.Z    release to install (default: the newest cli-v* release)
#   --dir DIR          where the bundle goes (default: ${XDG_DATA_HOME:-~/.local/share}/liso)
#   --bin-dir DIR      where the `liso` symlink goes (default: ~/.local/bin)
#   --require-cosign   fail unless cosign is installed and the signature verifies
#   --no-cosign        skip the Sigstore check even when cosign is installed (checksum only)
#   --verify-only      download and verify, then stop without installing
#   --yes              replace an existing install without asking
#
# What it checks:
#   1. SHA256SUMS is signed by this repository's release workflow for exactly that tag
#      (cosign verify-blob, keyless: the certificate identity is
#      https://github.com/Liso-Vault/liso/.github/workflows/release-cli.yml@refs/tags/cli-v<version>,
#      issuer https://token.actions.githubusercontent.com). Needs `cosign` on PATH.
#   2. The archive's SHA-256 matches its line in SHA256SUMS.
#   3. The archive contains only paths under its own top folder.
#   4. On macOS, the code signature of every binary is valid (and shows who signed it).
# Without cosign only steps 2-4 run: that catches a corrupted download, not a forged one.
#
# It talks only to GitHub (api.github.com for the newest version, github.com for the files).
# No telemetry, no sudo, and nothing is changed outside --dir and --bin-dir.
# Environment: LISO_VERSION, LISO_INSTALL_DIR, LISO_BIN_DIR, LISO_REQUIRE_COSIGN=1,
# LISO_APPLE_TEAM_ID (macOS: also require this Developer ID team), and LISO_BASE_URL (a mirror of
# the release files; the signature identity check is unchanged).
set -euo pipefail

REPO="Liso-Vault/liso"
WORKFLOW="release-cli.yml"
OIDC_ISSUER="https://token.actions.githubusercontent.com"

version="${LISO_VERSION:-}"
install_dir="${LISO_INSTALL_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/liso}"
bin_dir="${LISO_BIN_DIR:-$HOME/.local/bin}"
cosign_mode=auto
[[ "${LISO_REQUIRE_COSIGN:-0}" == 1 ]] && cosign_mode=require
verify_only=0
assume_yes=0
base_url="${LISO_BASE_URL:-}"

say() { printf 'liso-install: %s\n' "$*" >&2; }
die() { printf 'liso-install: error: %s\n' "$*" >&2; exit 1; }
usage() { sed -n '7,17p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) version="${2:?--version needs a value}"; shift 2 ;;
    --version=*) version="${1#*=}"; shift ;;
    --dir) install_dir="${2:?--dir needs a value}"; shift 2 ;;
    --dir=*) install_dir="${1#*=}"; shift ;;
    --bin-dir) bin_dir="${2:?--bin-dir needs a value}"; shift 2 ;;
    --bin-dir=*) bin_dir="${1#*=}"; shift ;;
    --require-cosign) cosign_mode=require; shift ;;
    --no-cosign) cosign_mode=skip; shift ;;
    --verify-only) verify_only=1; shift ;;
    --yes | -y) assume_yes=1; shift ;;
    -h | --help) usage 0 ;;
    *) say "unknown option: $1"; usage 2 ;;
  esac
done

version="${version#v}"
version="${version#cli-v}"
if [[ -n "$version" && ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?$ ]]; then
  die "not a version: $version"
fi

# --- platform -----------------------------------------------------------------------------------
os=$(uname -s)
arch=$(uname -m)
case "$os" in
  Darwin) os=macos ext=zip ;;
  Linux) os=linux ext=tar.gz ;;
  *) die "unsupported OS $os (use install.ps1 on Windows)" ;;
esac
case "$arch" in
  x86_64 | amd64) arch=x64 ;;
  arm64 | aarch64) arch=arm64 ;;
  *) die "unsupported CPU $arch" ;;
esac
# An x64 shell under Rosetta on Apple silicon still gets the native build.
if [[ $os == macos && $arch == x64 ]] && [[ "$(sysctl -n sysctl.proc_translated 2>/dev/null || echo 0)" == 1 ]]; then
  arch=arm64
fi
target="$os-$arch"

# --- downloads ----------------------------------------------------------------------------------
if [[ -n "$base_url" ]]; then
  # Mirrors and tests. Plain http and file:// only on this machine.
  case "$base_url" in
    https://*) proto="=https" ;;
    http://127.0.0.1[:/]* | http://localhost[:/]* | file:///*) proto="=http,https,file" ;;
    *) die "LISO_BASE_URL must be https:// (or http://127.0.0.1, http://localhost, file:// for tests)" ;;
  esac
  [[ -n "$version" ]] || die "LISO_BASE_URL needs --version"
else
  proto="=https"
fi

if command -v curl >/dev/null 2>&1; then
  fetch() { curl --proto "$proto" --tlsv1.2 -fsSL --retry 3 -o "$2" "$1"; }
  fetch_stdout() { curl --proto "$proto" --tlsv1.2 -fsSL --retry 3 -H 'Accept: application/vnd.github+json' "$1"; }
elif command -v wget >/dev/null 2>&1; then
  [[ "$proto" == "=https" ]] || die "wget only supports https here; install curl"
  fetch() { wget -q --https-only -O "$2" "$1"; }
  fetch_stdout() { wget -q --https-only --header 'Accept: application/vnd.github+json' -O - "$1"; }
else
  die "need curl or wget"
fi

if [[ -z "$version" ]]; then
  say "looking up the newest liso CLI release"
  # The repository has other releases too (apps); take the newest non-prerelease cli-v* tag.
  # Field order in the API response is tag_name, ..., prerelease.
  version=$(fetch_stdout "https://api.github.com/repos/$REPO/releases?per_page=100" | awk '
    /"tag_name":/ { tag = $0; sub(/.*"tag_name":[[:space:]]*"/, "", tag); sub(/".*/, "", tag) }
    # No early exit: closing the pipe makes curl print "Failure writing output" (error 56).
    /"prerelease":[[:space:]]*false/ { if (!found && tag ~ /^cli-v/) { sub(/^cli-v/, "", tag); print tag; found = 1 } }
    /"prerelease":[[:space:]]*true/ { tag = "" }
  ') || true
  [[ -n "$version" ]] || die "could not find a cli-v* release; pass --version"
fi

tag="cli-v$version"
name="liso-$version-$target"
archive="$name.$ext"
base_url="${base_url:-https://github.com/$REPO/releases/download/$tag}"
base_url="${base_url%/}"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/liso-install.XXXXXX")
cleanup() { rm -rf "$tmp"; }
trap cleanup EXIT INT TERM

say "downloading liso $version for $target"
fetch "$base_url/$archive" "$tmp/$archive" || die "download failed: $base_url/$archive"
fetch "$base_url/SHA256SUMS" "$tmp/SHA256SUMS" || die "download failed: $base_url/SHA256SUMS"

# --- 1. Sigstore signature of SHA256SUMS ---------------------------------------------------------
identity="https://github.com/$REPO/.github/workflows/$WORKFLOW@refs/tags/$tag"
if [[ $cosign_mode != skip ]] && command -v cosign >/dev/null 2>&1; then
  fetch "$base_url/SHA256SUMS.sigstore.json" "$tmp/SHA256SUMS.sigstore.json" ||
    die "this release has no SHA256SUMS.sigstore.json; refusing (use --no-cosign to accept checksum-only)"
  if ! cosign verify-blob --bundle "$tmp/SHA256SUMS.sigstore.json" \
    --certificate-identity "$identity" --certificate-oidc-issuer "$OIDC_ISSUER" \
    "$tmp/SHA256SUMS" >"$tmp/cosign.log" 2>&1; then
    cat "$tmp/cosign.log" >&2
    die "Sigstore signature of SHA256SUMS did NOT verify for $identity"
  fi
  say "signature ok: SHA256SUMS was signed by $identity"
elif [[ $cosign_mode == require ]]; then
  die "cosign is not installed (https://docs.sigstore.dev/cosign/system_config/installation/)"
elif [[ $cosign_mode == skip ]]; then
  say "warning: --no-cosign: checking the SHA-256 only (integrity, not authenticity)"
else
  say "warning: cosign is not installed: checking the SHA-256 only (integrity, not authenticity)."
  say "         Install cosign, or verify by hand (dart/cli/README.md, \"Verify a download\")."
fi

# --- 2. checksum ---------------------------------------------------------------------------------
expected=$(awk -v f="$archive" '$2 == f || $2 == "*" f { print $1; exit }' "$tmp/SHA256SUMS")
[[ "$expected" =~ ^[0-9a-f]{64}$ ]] || die "$archive is not listed in SHA256SUMS"
if command -v sha256sum >/dev/null 2>&1; then
  actual=$(sha256sum "$tmp/$archive" | awk '{print $1}')
elif command -v shasum >/dev/null 2>&1; then
  actual=$(shasum -a 256 "$tmp/$archive" | awk '{print $1}')
else
  die "need sha256sum or shasum"
fi
[[ "$actual" == "$expected" ]] || die "SHA-256 mismatch for $archive (expected $expected, got $actual)"
say "checksum ok: $actual"

# --- 3. unpack -----------------------------------------------------------------------------------
if [[ $ext == zip ]]; then
  command -v unzip >/dev/null 2>&1 || die "need unzip"
  entries=$(unzip -Z1 "$tmp/$archive") || die "not a zip archive"
else
  entries=$(tar -tzf "$tmp/$archive") || die "not a tar.gz archive"
fi
while IFS= read -r entry; do
  case "$entry" in
    "$name" | "$name/" | "$name"/*) ;;
    *) die "unexpected path in archive: $entry" ;;
  esac
  case "/$entry/" in */../*) die "unsafe path in archive: $entry" ;; esac
done <<<"$entries"
mkdir "$tmp/x"
if [[ $ext == zip ]]; then
  unzip -q "$tmp/$archive" -d "$tmp/x"
else
  tar -xzf "$tmp/$archive" -C "$tmp/x"
fi
new="$tmp/x/$name"
[[ -f "$new/bin/liso" && -x "$new/bin/liso" ]] || die "archive has no bin/liso"
links=$(find "$new" -type l)
[[ -z "$links" ]] || die "archive contains symbolic links"

# --- 4. macOS code signature ---------------------------------------------------------------------
if [[ $os == macos ]]; then
  while IFS= read -r -d '' f; do
    [[ "$(file -b "$f")" == *Mach-O* ]] || continue
    codesign --verify --strict "$f" 2>/dev/null || die "invalid code signature: ${f#"$tmp/x/"}"
  done < <(find "$new" -type f -print0)
  info=$(codesign -dv --verbose=2 "$new/bin/liso" 2>&1 || true)
  signer=$(awk '/^Authority=/ && !seen { seen = 1; print substr($0, 11) }' <<<"$info")
  if [[ "$signer" == "Developer ID Application:"* ]]; then
    say "code signature ok: $signer"
    if [[ -n "${LISO_APPLE_TEAM_ID:-}" && $'\n'"$info"$'\n' != *$'\n'"TeamIdentifier=$LISO_APPLE_TEAM_ID"$'\n'* ]]; then
      die "signed by another team than LISO_APPLE_TEAM_ID=$LISO_APPLE_TEAM_ID"
    fi
  else
    say "warning: this release is not Developer ID signed (an UNSIGNED build)"
  fi
fi

if [[ $verify_only == 1 ]]; then
  say "verified $archive; --verify-only, not installing"
  exit 0
fi

# --- install -------------------------------------------------------------------------------------
if [[ -e "$install_dir" ]]; then
  [[ -f "$install_dir/bin/liso" ]] || die "$install_dir exists and is not a liso install; choose another --dir"
  if [[ $assume_yes != 1 ]]; then
    if [[ -t 0 ]]; then
      printf 'liso-install: replace the liso install in %s? [y/N] ' "$install_dir" >&2
      read -r answer
      [[ "$answer" == y || "$answer" == Y || "$answer" == yes ]] || die "cancelled"
    else
      die "$install_dir already exists; pass --yes to replace it"
    fi
  fi
fi
link="$bin_dir/liso"
if [[ -e "$link" && ! -L "$link" ]]; then
  die "$link exists and is not a symlink; remove it or choose another --bin-dir"
fi
mkdir -p "$(dirname "$install_dir")" "$bin_dir"
staging="$install_dir.new.$$"
old="$install_dir.old.$$"
rm -rf "$staging"
cp -R "$new" "$staging"
if [[ -e "$install_dir" ]]; then mv "$install_dir" "$old"; fi
if ! mv "$staging" "$install_dir"; then
  [[ -e "$old" ]] && mv "$old" "$install_dir"
  die "could not move the new version into $install_dir"
fi
rm -rf "$old"

ln -sfn "$install_dir/bin/liso" "$link"

installed=$("$link" --version 2>/dev/null) || die "installed, but $link --version failed"
say "installed liso $installed: $link -> $install_dir/bin/liso"
case ":$PATH:" in
  *":$bin_dir:"*) ;;
  *) say "add $bin_dir to your PATH, e.g. echo 'export PATH=\"$bin_dir:\$PATH\"' >> ~/.profile" ;;
esac
