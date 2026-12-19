# Release checklist

What a release is checked against before its files are published. Every item is a command or a fact that can be
read, not an intention.

1. **The licence travels with the release.** The root file `LICENSE` (the unchanged MIT text) is in the
   repository at the tag, and every file set that is published (source archive, the built programs, the
   installer package, if there is one) carries a copy of it next to the programs. A release without `LICENSE` is
   not published.
2. **No text from another project.** `git grep -niE 'copyright|spdx|licensed under'` over the tree finds only
   `LICENSE` and the words of this checklist. A file or a longer piece of text that came from another project
   is named in the release notes with its terms, or removed.
3. **Clean build and test.** `swift build -Xswiftc -warnings-as-errors`, `swift test`, and
   `swift format lint --strict --recursive Package.swift Sources Tests` end with no warning and no failure on a
   clean copy of the tag (`git archive`), not on a working tree.
4. **Nothing private.** The repository is public: no personal data, no private path, no session identifier, no
   secret in any commit of the release range, checked on every commit and on the tree.
5. **Release notes** exist for the version, say what a person has to do by hand, and promise no date.
6. **The version** printed by every program equals the tag.
