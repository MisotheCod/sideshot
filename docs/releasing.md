# Releasing Side Shot

A release needs macOS with Xcode, XcodeGen, Python 3, GitHub CLI access to this repository, and the existing release signing identities. Use a clean checkout of the commit you mean to ship.

1. Set a new version and increasing build number in `project.yml`, and commit them with the intended release changes. Verify the current public release before choosing the next version.
2. Run `./release.sh "Release notes"`. It builds in a fresh, isolated directory, signs the built app and update archive, and checks that the staged ZIP, appcast, and notes agree before creating a new tag and publishing.
3. Confirm the release has all three assets: the ZIP, `appcast.xml`, and the Markdown notes. Verify that the public appcast points to that ZIP and check the new build on a Mac.

The script refuses to reuse or overwrite an existing local or remote tag. If a tag was created but publishing failed, verify the exact tagged commit and staged assets before attempting recovery. Do not move or overwrite a published tag. The script removes its temporary files on exit; prefer a new version over reconstructing assets from an uncertain build.
