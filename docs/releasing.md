# Releasing Side Shot

Use a clean checkout of the commit you mean to ship. A release needs macOS with Xcode, XcodeGen, Python 3, GitHub CLI access to this repository, and the existing signing identities.

1. Set a new version and increasing build number in `project.yml`, and commit them with the intended changes. Verify the current public release before choosing the new version.
2. Run `./release.sh "Release notes"`. This uses a fresh build directory, signs the app and archive, validates the ZIP, appcast and notes, and verifies the Ed25519 signature against the public key in the archived app. It then pushes a new, non-forced tag and stages a **draft** release. It does not publish the update.
3. Review the draft in GitHub and verify it contains the ZIP, `appcast.xml`, and Markdown notes for the intended tag. Download the draft assets for a final installation and update smoke test. Publish only after these checks pass (`gh release edit <tag> -R MisotheCod/sideshot --draft=false`).
4. Once published, verify the public appcast points to the new ZIP and that the GitHub release serves all three assets.

The script refuses to reuse or overwrite an existing local or remote tag. If a tag was pushed but asset upload failed, verify the commit and the exact validated artifacts before recovery. Do not rewrite a tag. The script removes its temporary files on exit, so prefer a new version over reconstructing assets from an uncertain build.
