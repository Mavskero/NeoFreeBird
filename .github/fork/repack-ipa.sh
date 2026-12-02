#!/usr/bin/env bash
# Mavskero fork: put this fork's tweak into upstream's released sideload IPA.
#
#   repack-ipa.sh <upstream.ipa> <BHTwitter.dylib> <BHTwitter.bundle> <fork version> <out.ipa>
#
# Upstream's NeoFreeBird-sideloaded-X_<version>_<X version>.ipa already holds the
# decrypted X app with everything cyan injected (FLEX, zxPluginsInject,
# CallessKit, CydiaSubstrate.framework, the Safari extension). Only the tweak
# itself and its resource bundle change in the fork, so swap those two and set
# CFBundleVersion to the fork version (CFBundleShortVersionString stays X's
# version, so SideStore shows e.g. "12.46.1 (7.4.0-mav.1)").
set -euo pipefail

base=${1:?upstream ipa}
dylib=${2:?BHTwitter.dylib}
bundle=${3:?BHTwitter.bundle}
version=${4:?fork version}
out=${5:?output ipa}

base=$(cd "$(dirname "$base")" && pwd)/$(basename "$base")
dylib=$(cd "$(dirname "$dylib")" && pwd)/$(basename "$dylib")
bundle=$(cd "$bundle" && pwd)
out_dir=$(cd "$(dirname "$out")" && pwd)
out="$out_dir/$(basename "$out")"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unzip -Z1 "$base" > "$work/listing"

info=$(grep -E '^Payload/[^/]+\.app/Info\.plist$' "$work/listing" || true)
[[ $(printf '%s\n' "$info" | grep -c .) == 1 ]] || { echo "expected one Payload/*.app in $base" >&2; exit 1; }
app=$(dirname "$info")
grep -qx "$app/Frameworks/BHTwitter.dylib" "$work/listing" \
  || { echo "$base has no $app/Frameworks/BHTwitter.dylib; is it a NeoFreeBird sideload IPA?" >&2; exit 1; }
mkdir -p "$work/$app/Frameworks"

# The tweak as built links CydiaSubstrate at its jailbreak path; inside the IPA
# it is the bundled framework (what cyan rewrote it to upstream).
cp "$dylib" "$work/$app/Frameworks/BHTwitter.dylib"
target="$work/$app/Frameworks/BHTwitter.dylib"
while read -r dep; do
  case $dep in
    @rpath/CydiaSubstrate.framework/CydiaSubstrate) ;;
    *CydiaSubstrate*|*libsubstrate*|*ElleKit*|*libellekit*)
      install_name_tool -change "$dep" @rpath/CydiaSubstrate.framework/CydiaSubstrate "$target" ;;
  esac
done < <(otool -L "$target" | tail -n +2 | awk '{print $1}')

# Everything the tweak links outside the OS has to be in the app.
missing=0
while read -r dep; do
  case $dep in
    /System/*|/usr/lib/*|/Library/MobileSubstrate/DynamicLibraries/BHTwitter.dylib) ;;
    @rpath/*)
      rel=${dep#@rpath/}
      grep -qx "$app/Frameworks/$rel" "$work/listing" || { echo "missing in IPA: $dep" >&2; missing=1; } ;;
    *) echo "unexpected dependency: $dep" >&2; missing=1 ;;
  esac
done < <(otool -L "$target" | tail -n +2 | awk '{print $1}')
[[ $missing == 0 ]] || exit 1

if command -v ldid >/dev/null 2>&1; then ldid -S "$target"; else codesign -f -s - "$target"; fi

rm -rf "$work/$app/BHTwitter.bundle"
cp -R "$bundle" "$work/$app/BHTwitter.bundle"
find "$work/$app/BHTwitter.bundle" -name .DS_Store -delete

unzip -q -p "$base" "$app/Info.plist" > "$work/$app/Info.plist"
plutil -replace CFBundleVersion -string "$version" "$work/$app/Info.plist"

cp "$base" "$out"
zip -q -d "$out" "$app/BHTwitter.bundle/*"
# X ships an ExtensionKit crash reporter in Extensions/. SideStore only rewrites
# the bundle IDs of PlugIns/*.appex, so iOS refuses the install ("Failed to set
# app extension placeholders ... com.atebits.Tweetie2.CrashReporterExtension").
# It only sends crash logs to X; drop it.
if grep -q "^$app/Extensions/" "$work/listing"; then
  zip -q -d "$out" "$app/Extensions/*"
fi
(cd "$work" && zip -q -r -X "$out" "$app/Frameworks/BHTwitter.dylib" "$app/Info.plist" "$app/BHTwitter.bundle")

# Read it back.
unzip -q -p "$out" "$app/Info.plist" > "$work/check.plist"
got=$(plutil -extract CFBundleVersion raw "$work/check.plist")
[[ $got == "$version" ]] || { echo "CFBundleVersion is $got, expected $version" >&2; exit 1; }
cmp -s <(unzip -p "$out" "$app/Frameworks/BHTwitter.dylib") "$target" \
  || { echo "BHTwitter.dylib in $out is not the new build" >&2; exit 1; }
unzip -Z1 "$out" > "$work/out-listing"
if grep -q "^$app/Extensions/" "$work/out-listing"; then
  echo "$out still has $app/Extensions/" >&2; exit 1
fi
echo "$out: $(plutil -extract CFBundleShortVersionString raw "$work/check.plist") ($got)"
