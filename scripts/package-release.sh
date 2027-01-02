#!/bin/bash
# Packs the programs of a release build into the archive of a release, with its checksum.
# Usage: package-release.sh <folder of the built programs> <output folder> <version>
set -euo pipefail

[ "$#" -eq 3 ] || { echo "usage: $0 <build folder> <output folder> <version>" >&2; exit 2; }
build=$1
out=$2
version=$3
root=$(cd "$(dirname "$0")/.." && pwd)
name="commline-$version-macos"

programs=(commline commline-agent commline-service commline-starter agent-mail mail-settings mail-flip mail-status mail-retire
  mail-hook mail-wake commline-notifier)
bundle=CommunicationLine_CommunicationLineStore.bundle

for item in "${programs[@]}" "$bundle"; do
  [ -e "$build/$item" ] || { echo "$build/$item is not there" >&2; exit 1; }
done

mkdir -p "$out"
staging=$(mktemp -d "${TMPDIR:-/tmp}/commline-pack.XXXXXX")
trap 'rm -rf "$staging"' EXIT
folder="$staging/$name"
mkdir "$folder"
for item in "${programs[@]}"; do
  cp "$build/$item" "$folder/$item"
  chmod 755 "$folder/$item"
  # The program a sandbox rule runs outside the sandbox takes nothing from the environment into
  # its process.
  flags=()
  if [ "$item" = commline-agent ]; then flags=(--options runtime); fi
  codesign --force ${flags[@]+"${flags[@]}"} --sign - "$folder/$item"
done
cp -R "$build/$bundle" "$folder/$bundle"
cp "$root/LICENSE" "$folder/LICENSE"

# No resource forks, extended attributes or names of the account that packed.
COPYFILE_DISABLE=1 tar --no-xattrs --no-mac-metadata --uid 0 --gid 0 --uname '' --gname '' \
  --numeric-owner -czf "$staging/$name.tar.gz" -C "$staging" "$name"

# What leaves this machine is looked at: the names, no links, and no home folder but the one of
# the account that built, which on a release is the one of the runner.
expected=$(printf '%s\n' "${programs[@]}" "$bundle" LICENSE | LC_ALL=C sort)
packed=$(tar -tzf "$staging/$name.tar.gz" | awk -F/ '$2 != "" { print $2 }' | LC_ALL=C sort -u)
[ "$packed" = "$expected" ] || { echo "the archive does not hold exactly: $expected" >&2; exit 1; }
listing=$(tar -tvzf "$staging/$name.tar.gz")
if awk '$3 != 0 || $4 != 0' <<<"$listing" | grep -q .; then
  echo "the archive names an owner" >&2
  exit 1
fi
if grep -q '^[lh]' <<<"$listing"; then echo "the archive holds a link" >&2; exit 1; fi
if tar -tzf "$staging/$name.tar.gz" | grep -q '/\._'; then
  echo "the archive holds a resource fork" >&2
  exit 1
fi
homes=$(dirname "$HOME")
foreign=$(grep -rhaoE "$homes/[A-Za-z0-9._-]+" "$folder" | sort -u | grep -vxF "$HOME" || true)
if [ -n "$foreign" ]; then
  echo "the programs name another home folder: $foreign" >&2
  exit 1
fi

mv "$staging/$name.tar.gz" "$out/$name.tar.gz"
(cd "$out" && shasum -a 256 "$name.tar.gz" >"$name.tar.gz.sha256")
echo "$out/$name.tar.gz"
