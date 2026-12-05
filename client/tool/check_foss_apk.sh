#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-only
# Checks that a `foss` APK carries no proprietary Google code (F-Droid; LICENSING.md):
# no Play services, ML Kit, Firebase, Play Billing or RevenueCat classes, no ML Kit native
# libraries, and no Play services manifest entries. Open source Google libraries (Tink, ZXing,
# Guava, Gson) are fine and not checked.
#
#   tool/check_foss_apk.sh build/app/outputs/flutter-apk/app-foss-release.apk
set -euo pipefail
apk=${1:?usage: $0 <app-foss-release.apk>}
[[ -f $apk ]] || { echo "no such file: $apk" >&2; exit 2; }

banned='Lcom/google/android/gms/|Lcom/google/mlkit/|Lcom/google/firebase/|Lcom/google/android/datatransport/|Lcom/google/android/odml/|Lcom/google/android/libraries/identity/googleid/|Lcom/android/billingclient/|Lcom/revenuecat/|Landroidx/credentials/playservices/'
fail=0

hits=$(unzip -Z1 "$apk" 'classes*.dex' | while read -r dex; do
  unzip -p "$apk" "$dex" | LC_ALL=C grep -aoE "($banned)[A-Za-z0-9_/\$]*" || true
done | sed -E 's#^(L[^/]+/[^/]+/[^/]+/[^/]+).*#\1#' | sort | uniq -c)
if [[ -n $hits ]]; then
  echo "proprietary Google classes found (package prefix, count):" >&2
  echo "$hits" >&2
  fail=1
fi

libs=$(unzip -Z1 "$apk" | grep -E '^lib/.*(barhopper|mlkit|gms)' || true)
if [[ -n $libs ]]; then
  echo "proprietary native libraries found:" >&2
  echo "$libs" >&2
  fail=1
fi

if unzip -p "$apk" AndroidManifest.xml | LC_ALL=C tr -d '\0' | grep -aqE 'com\.google\.android\.gms|com\.google\.firebase|com\.android\.vending\.BILLING'; then
  echo "AndroidManifest.xml mentions Play services, Firebase or Play Billing" >&2
  fail=1
fi

if [[ $fail -ne 0 ]]; then exit 1; fi
echo "foss APK check passed: no proprietary Google code in $(basename "$apk")"
