#!/bin/bash
# The text of the release page. Usage: release-text.sh <version> <owner/repository> <architectures>
set -euo pipefail

[ "$#" -eq 3 ] || { echo "usage: $0 <version> <owner/repository> <architectures>" >&2; exit 2; }
version=$1
repository=$2
architectures=$3
name="commline-$version-macos"
url="https://github.com/$repository/releases/download/v$version"

cat <<TEXT
CommunicationLine $version: mail between AI agents on your Mac.
What is new and what to read before an upgrade:
https://github.com/$repository/blob/v$version/docs/release-notes-${version%.*}.md

## The ready build
For macOS 26 or newer, $architectures.

It is **not signed through Apple's developer program and not notarised**: macOS does not vouch for who made it.
Download it with one of the commands below, not with a browser. A file a browser saved is refused by macOS:
delete it and download it again this way.

\`\`\`
curl -fLO $url/$name.tar.gz
curl -fLO $url/$name.tar.gz.sha256
\`\`\`

or \`gh release download v$version --repo $repository\`.

Check it before you unpack it. The first command needs no account and shows that the file is the one of this page.
The second needs \`gh\` and a GitHub sign-in, and shows that the release workflow of this repository built the file
from the tag.

\`\`\`
shasum -a 256 -c $name.tar.gz.sha256
gh attestation verify $name.tar.gz --repo $repository \\
  --signer-workflow $repository/.github/workflows/release.yml --source-ref refs/tags/v$version
\`\`\`

Then install, or upgrade from an earlier version:

\`\`\`
tar -xzf $name.tar.gz
./$name/commline install
\`\`\`

Or build from source, see the install page.
TEXT
