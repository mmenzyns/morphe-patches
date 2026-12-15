#!/usr/bin/env bash
# Checks APKMirror for newer versions of the apps the patches target.
#
# Reads the supported version of each app from Constants.kt (the non-null
# `AppTarget(version = "...")` of each `Compatibility`), fetches the app's
# APKMirror RSS feed and compares the newest stable release with it.
#
# Output: one status line per app on stdout.
# If UPDATES_FILE is set, each newer version is appended to it as
#   <app name>\t<newest version>\t<supported version>
#
# Exit status: 0 when every feed was read (whether or not updates exist),
# 1 when a feed could not be read (blocked, HTTP error, non-XML response).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONSTANTS="$ROOT/patches/src/main/kotlin/app/template/patches/shared/Constants.kt"
USER_AGENT='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'

# Package name -> APKMirror RSS feed (the app's APKMirror page + "feed/").
# Every Compatibility in Constants.kt is checked; a new app only needs its line here.
# Missing or empty = the app is not on APKMirror and is skipped with a warning.
declare -A FEEDS=(
    [cz.alza.eshop]='https://www.apkmirror.com/apk/alza-cz-a-s/alza/feed/'
    [com.krischase.peptiq]=''
)

# Prints "<name>\t<package>\t<version>" for each Compatibility in Constants.kt.
read_targets() {
    awk '
        /Compatibility\(/ { name = ""; pkg = ""; version = "" }
        /^[[:space:]]*name = "/ { split($0, a, "\""); name = a[2] }
        /^[[:space:]]*packageName = "/ { split($0, a, "\""); pkg = a[2] }
        /^[[:space:]]*version = "/ { split($0, a, "\""); if (version == "") version = a[2] }
        /^[[:space:]]*\)[[:space:]]*$/ && name != "" && pkg != "" && version != "" {
            print name "\t" pkg "\t" version; name = ""
        }
    ' "$CONSTANTS"
}

# Prints the newest stable version in an APKMirror feed (read from stdin).
# Item titles look like "Alza 2026.25.0 by Alza.cz a.s."; beta/alpha/RC builds are skipped.
newest_version() {
    tr -d '\n' \
        | grep -oE '<item>[[:space:]]*<title>[^<]*</title>' \
        | sed -E 's/.*<title>([^<]*)<\/title>/\1/; s/ by .*$//' \
        | grep -viE '\b(alpha|beta|rc)\b' \
        | grep -oE '[0-9]+(\.[0-9]+)+' \
        | head -n 1
}

failed=0
updates=0
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT

targets="$(read_targets)"
if [[ -z "$targets" ]]; then
    echo "ERROR: no supported versions found in $CONSTANTS" >&2
    exit 1
fi

while IFS=$'\t' read -r name pkg supported; do
    if [[ ! -v "FEEDS[$pkg]" || -z "${FEEDS[$pkg]}" ]]; then
        echo "WARNING: $name ($pkg): no APKMirror feed known, skipped (supported $supported)"
        continue
    fi
    feed="${FEEDS[$pkg]}"

    status="$(curl -sS -L --max-time 30 -A "$USER_AGENT" \
        -H 'Accept: application/rss+xml, application/xml;q=0.9, */*;q=0.8' \
        -o "$tmp" -w '%{http_code} %{content_type}' "$feed" || echo "000 curl-failed")"
    code="${status%% *}"
    type="${status#* }"
    if [[ "$code" != 200 || "$type" != *xml* ]] || ! grep -q '<rss' "$tmp"; then
        echo "ERROR: $name ($pkg): APKMirror feed not readable (HTTP $code, $type) - likely blocked by Cloudflare: $feed" >&2
        failed=1
        continue
    fi

    latest="$(newest_version < "$tmp" || true)"
    if [[ -z "$latest" ]]; then
        echo "ERROR: $name ($pkg): no version found in feed $feed" >&2
        failed=1
        continue
    fi

    if [[ "$latest" == "$supported" ]]; then
        echo "OK: $name $supported is the newest version on APKMirror"
    elif [[ "$(printf '%s\n%s\n' "$supported" "$latest" | sort -V | tail -n 1)" == "$latest" ]]; then
        echo "UPDATE: $name $latest is available (patches target $supported)"
        updates=$((updates + 1))
        if [[ -n "${UPDATES_FILE:-}" ]]; then
            printf '%s\t%s\t%s\n' "$name" "$latest" "$supported" >> "$UPDATES_FILE"
        fi
    else
        echo "OK: $name patches target $supported, newer than APKMirror's $latest"
    fi
done <<< "$targets"

echo "Done: $updates update(s) found."
exit "$failed"
