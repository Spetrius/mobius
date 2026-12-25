#!/bin/bash
# Bump claude-desktop to the newest version in Anthropic's apt repo.
# Trust chain: pinned key fingerprint -> signed Release (InRelease or Release.gpg) -> Packages sha256 -> .deb sha256.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
base=https://downloads.claude.ai/claude-desktop
fpr=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

curl -fsSL "$base/key.asc" -o "$tmp/key.asc"
gpg --show-keys --with-colons "$tmp/key.asc" | grep -q "^fpr:::::::::$fpr:" \
  || { echo "signing key fingerprint mismatch" >&2; exit 1; }
gpg --dearmor < "$tmp/key.asc" > "$tmp/key.gpg"

# gpgv accepts a signature from any key in the keyring, and key.asc comes from the same host as the
# index, so a keyring with an extra key in it must not be enough: every valid signature has to be
# made by the pinned primary key (last field of VALIDSIG), and there has to be at least one.
verify() {
    gpgv --status-fd 3 --keyring "$tmp/key.gpg" "$@" 3> "$tmp/status" 2>/dev/null || return 1
    awk -v fpr="$fpr" '$1=="[GNUPG:]" && $2=="VALIDSIG" { n++; if ($NF != fpr) bad=1 }
                       END { exit !(n > 0 && !bad) }' "$tmp/status"
}

# Signed index: InRelease (clearsigned) where it is there and verifies, else Release + detached
# Release.gpg. Anthropic's InRelease has been missing (404) and has failed gpgv while Release.gpg
# for the same index was good, so a bad InRelease is not fatal: the detached pair must verify.
dist="$base/apt/stable/dists/stable"
if curl -fsSL "$dist/InRelease" -o "$tmp/InRelease" 2>/dev/null \
   && verify --output "$tmp/Release" "$tmp/InRelease"; then
    :
else
    rm -f "$tmp/Release"
    curl -fsSL "$dist/Release" -o "$tmp/Release"
    curl -fsSL "$dist/Release.gpg" -o "$tmp/Release.gpg"
    verify "$tmp/Release.gpg" "$tmp/Release" \
      || { echo "Release signature is not a good signature from $fpr" >&2; exit 1; }
fi

curl -fsSL "$base/apt/stable/dists/stable/main/binary-amd64/Packages" -o "$tmp/Packages"
want="$(awk '/^SHA256:/{f=1;next} /^[A-Z]/{f=0} f && $3=="main/binary-amd64/Packages"{print $1}' "$tmp/Release")"
have="$(sha256sum "$tmp/Packages" | cut -d' ' -f1)"
[[ -n "$want" && "$want" == "$have" ]] || { echo "Packages index hash mismatch" >&2; exit 1; }

read -r ver sha < <(awk '
  /^Package:/{p=$2} /^Version:/{v=$2} /^SHA256:/{s=$2}
  /^$/{ if (p=="claude-desktop") print v, s; p=v=s="" }
  END{ if (p=="claude-desktop") print v, s }' "$tmp/Packages" | sort -V | tail -1)

sed -i -e "s/^pkgver=.*/pkgver=$ver/" -e "s/^pkgrel=.*/pkgrel=1/" \
       -e "s/^sha256sums=.*/sha256sums=('$sha')/" "$here/PKGBUILD"
echo "claude-desktop -> $ver ($sha)"
