#!/bin/bash
# Releases Ufolio Browser from this Mac: the same steps as .github/workflows/release.yml.
#
# WHEN TO USE IT
#   Only when GitHub Actions can't: the Release run for a pushed tag sat "queued" and was dropped
#   ("The job was not acquired by Runner of type hosted"), or Actions is unavailable. Normally,
#   pushing the tag is all a release needs (RELEASING.md, section 4).
#
#   1. Put the version in VERSION, commit, tag vX.Y.Z and push main and the tag (as usual).
#   2. Cancel the stuck Release run on GitHub, if there is one.
#   3. From a clean checkout of that tag:  bash scripts/release-local.sh
#
#   bash scripts/release-local.sh                      build, sign, check, publish
#   bash scripts/release-local.sh --dry-run            everything except publishing (no gh release calls)
#   bash scripts/release-local.sh --no-build           use what's already in build/ (from build-app.sh)
#   bash scripts/release-local.sh --dry-run --no-build checks only, plus signing if build/ has the files
#
# NEEDS
#   - Xcode 26 / the macOS 26 SDK (Liquid Glass), as GitHub's runner is set up with.
#   - dmgbuild for the styled installer window (pip3 install --user dmgbuild), as on GitHub.
#   - The update signing key in ~/.hush-update-signing-key (the same key as the HUSH_UPDATE_KEY secret).
#     It is read straight into the signer's environment and never printed, logged or copied.
#   - gh, signed in with permission to publish releases on Ufolio/Ufolio5.
#
# Don't run it while another build is using this checkout's build/ folder: two builds clash there.
set -euo pipefail
cd "$(dirname "$0")/.."

REPO="Ufolio/Ufolio5"
KEY_FILE="$HOME/.hush-update-signing-key"
DRY_RUN=""
NO_BUILD=""
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --no-build) NO_BUILD=1 ;;
    -h|--help) sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg (try --help)" >&2; exit 2 ;;
  esac
done

fail() { echo "✗ $*" >&2; exit 1; }
step() { echo "→ $*"; }

V="$(tr -d '[:space:]' < VERSION)"
[ -n "$V" ] || fail "VERSION is empty."
step "Ufolio Browser $V${DRY_RUN:+ (dry run: nothing will be published)}"

# MARK: Refuse anything that isn't a clean, tagged, unreleased version

# The untracked site/ folder is the website's working copy and doesn't go in a release.
DIRTY="$(git status --porcelain --untracked-files=all | grep -v '^?? site/' || true)"
[ -z "$DIRTY" ] || fail "The working tree has changes. Commit or stash them first:
$DIRTY"

git tag --points-at HEAD | grep -qx "v$V" || fail "HEAD isn't tagged v$V. Tag it (git tag v$V) and push the tag first."
# On GitHub too, at the same commit (an annotated tag is listed twice; its "^{}" line is the commit).
REMOTE_TAG="$(git ls-remote --tags origin "refs/tags/v$V" "refs/tags/v$V^{}" || true)"
[ -n "$REMOTE_TAG" ] || fail "The tag v$V isn't on GitHub yet: git push origin v$V"
REMOTE_COMMIT="$(printf '%s\n' "$REMOTE_TAG" | awk '$2 ~ /\^\{\}$/ {print $1; found=1} END {if (!found) exit 1}' \
  || printf '%s\n' "$REMOTE_TAG" | awk 'NR==1 {print $1}')"
[ "$REMOTE_COMMIT" = "$(git rev-parse "v$V^{commit}")" ] \
  || fail "The tag v$V on GitHub points at a different commit from the local one."

command -v gh >/dev/null || fail "gh isn't installed (brew install gh)."
gh auth status >/dev/null 2>&1 || fail "gh isn't signed in: gh auth login"
# Already published: refused, as release.yml does when run by hand. (A release left without its
# update file, by a cancelled run or made on GitHub's website, is filled in.)
if gh release view "v$V" --repo "$REPO" --json assets -q '.assets[].name' 2>/dev/null \
    | grep -qx -e "UfolioBrowser-$V.zip" -e "HushBrowser-$V.zip"; then
  fail "Ufolio $V is already released (its update zip is on the release)."
fi

# The key is checked without ever being shown: only its length is looked at.
[ -f "$KEY_FILE" ] || fail "No signing key at $KEY_FILE. Releases must be signed."
KEY_LENGTH="$(tr -d '[:space:]' < "$KEY_FILE" | wc -c | tr -d ' ')"
[ "$KEY_LENGTH" = 44 ] || fail "The key in $KEY_FILE has $KEY_LENGTH characters, but the key is 44."

# MARK: Build (bash scripts/build-app.sh, as on GitHub)

ZIP="build/UfolioBrowser-$V.zip"
OLD_ZIP="build/HushBrowser-$V.zip"
DMG="build/UfolioBrowser-$V.dmg"
FILES=("$DMG" "$ZIP" "$ZIP.sig" "$OLD_ZIP" "$OLD_ZIP.sig")

if [ -z "$NO_BUILD" ]; then
  SDK_VERSION="$(xcrun --show-sdk-version)"
  case "$SDK_VERSION" in
    26*) ;;
    *) fail "The macOS SDK is $SDK_VERSION, but releases need the macOS 26 SDK (Xcode 26). Select it with: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" ;;
  esac
  python3 -c "import dmgbuild" 2>/dev/null \
    || fail "dmgbuild isn't installed, so the installer would be the plain one: pip3 install --user dmgbuild"
  step "Building with the macOS $SDK_VERSION SDK (this takes a while)"
  # The app and zip first; the installer (dmgbuild, whose code runs as you) only after the zip is signed and hashed.
  bash scripts/build-app.sh --no-dmg
else
  step "Not building: using what's in build/"
fi

MISSING=()
for f in "$ZIP" "$OLD_ZIP"; do [ -f "$f" ] || MISSING+=("$f"); done
if [ "${#MISSING[@]}" -gt 0 ]; then
  if [ -n "$DRY_RUN" ] && [ -n "$NO_BUILD" ]; then
    echo "✓ Checks passed. No build in build/ (missing ${MISSING[*]}), so the dry run stops before signing."
    exit 0
  fi
  fail "The build didn't make ${MISSING[*]}"
fi

# MARK: Sign the update

step "Signing the update"
# The key goes from its file into the signer's environment only; it's never echoed or written anywhere.
HUSH_UPDATE_KEY="$(tr -d '[:space:]' < "$KEY_FILE")" swift scripts/sign-update.swift "$ZIP" > "$ZIP.sig" \
  || { rm -f "$ZIP.sig"; fail "Signing failed: the key in $KEY_FILE isn't a valid signing key."; }
[ -s "$ZIP.sig" ] || fail "Signing produced an empty signature."
# HushBrowser-<version>.zip is the same file under its old name (for copies from before the rename).
cmp -s "$ZIP" "$OLD_ZIP" || fail "$ZIP and $OLD_ZIP differ; they must be the same file."
cp "$ZIP.sig" "$OLD_ZIP.sig"
ZIP_SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"

# MARK: The installer, made after signing (and the zip checked unchanged by it)

if [ -z "$NO_BUILD" ] || [ ! -f "$DMG" ]; then
  step "Making the installer"
  INSTALL_DIR="$(mktemp -d)"
  ditto -x -k "$ZIP" "$INSTALL_DIR"
  bash scripts/make-installer.sh "$INSTALL_DIR/Ufolio Browser.app" "$DMG"
  rm -rf "$INSTALL_DIR"
fi
[ "$(shasum -a 256 "$ZIP" | cut -d' ' -f1)" = "$ZIP_SHA" ] || fail "The update zip changed while the installer was made. Nothing was published."
cmp -s "$ZIP" "$OLD_ZIP" || fail "$OLD_ZIP changed while the installer was made. Nothing was published."

# MARK: Check the signature as installed copies will (Sources/Core/Signing.swift's public key)

step "Checking the signature against the app's public key"
CHECK_DIR="$(mktemp -d)"
trap 'rm -rf "$CHECK_DIR"' EXIT
cat > "$CHECK_DIR/main.swift" <<'SWIFT'
import Foundation
let args = CommandLine.arguments
guard args.count == 3,
      let file = FileManager.default.contents(atPath: args[1]),
      let text = try? String(contentsOfFile: args[2], encoding: .utf8),
      let signature = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
    FileHandle.standardError.write(Data("couldn't read the file or its signature\n".utf8)); exit(2)
}
exit(Signing.isSigned(file, signature: signature) ? 0 : 1)
SWIFT
swiftc -sdk "$(xcrun --show-sdk-path)" Sources/Core/Signing.swift "$CHECK_DIR/main.swift" -o "$CHECK_DIR/check-signature" \
  || fail "Couldn't build the signature checker."
for f in "$ZIP" "$OLD_ZIP"; do
  "$CHECK_DIR/check-signature" "$f" "$f.sig" \
    || fail "$f.sig doesn't match Signing.swift's public key: installed copies would refuse this update."
done
echo "  ✓ both update files are correctly signed"

# MARK: Publish (as release.yml's "Publish the release" step)

# A test build ("0.50.0-beta.1") is published as a pre-release.
PRE=""; case "$V" in *-*) PRE="--prerelease" ;; esac
NOTES="$(awk -v v="## $V" '$0==v || index($0, v":")==1 {f=1;next} /^## /{f=0} f' CHANGELOG.md | sed '1{/^$/d;}'; echo; sed "s/VERSION/$V/g" .github/release-notes.md)"
case "$V" in
  [1-9]*.0.0-beta.1) TITLE="V${V%%.*} Beta Release" ;;
  [1-9]*.0.0-beta.*) TITLE="V${V%%.*} Beta Release ${V##*-beta.}" ;;
  *-beta.*) TITLE="v${V%%-beta.*}-beta${V##*-beta.}" ;;
  *-exp.*) TITLE="v${V%%-exp.*}-exp${V##*-exp.}" ;;
  *)
    # The Nth stable release of this major.minor version: 0.59.0 → stable1, 0.59.1 → stable2.
    MM="$(echo "$V" | cut -d. -f1-2)"
    N=$(git ls-remote --tags origin | sed 's#.*refs/tags/##; s#\^{}##' | sort -u \
        | grep -E "^v${MM//./\\.}(\.[0-9]+)*$" | { cat; echo "v$V"; } | sort -uV | awk -v t="v$V" '$0==t{exit} {print}' | wc -l | tr -d ' ')
    TITLE="v$V-stable$((N + 1))" ;;
esac

if gh release view "v$V" --repo "$REPO" >/dev/null 2>&1; then EXISTS=1; else EXISTS=""; fi

if [ -n "$DRY_RUN" ]; then
  echo
  if [ -n "$EXISTS" ]; then ACTION="upload to the existing"; else ACTION="create the"; fi
  echo "Dry run: would $ACTION release v$V on $REPO"
  echo "  title:  $TITLE ${PRE:+(pre-release)}"
  echo "  files:  ${FILES[*]}"
  echo "  notes:"
  printf '%s\n' "$NOTES" | sed 's/^/    /'
  exit 0
fi

step "Publishing v$V on $REPO"
if [ -n "$EXISTS" ]; then
  # Already there but without its files: until they're attached, no copy of Ufolio can install it.
  gh release upload "v$V" "${FILES[@]}" --repo "$REPO" --clobber
  gh release edit "v$V" --repo "$REPO" $PRE --title "$TITLE" --notes "$NOTES"
else
  gh release create "v$V" --repo "$REPO" --verify-tag $PRE "${FILES[@]}" \
    --title "$TITLE" --notes "$NOTES"
fi
echo "✓ Released: https://github.com/$REPO/releases/tag/v$V"
echo "  Crash-log symbols for this build are in build/Hush-symbols: keep a copy (GitHub kept them for 90 days)."
