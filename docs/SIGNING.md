# Signing, and why permissions stay granted

macOS remembers the permissions you give an app (Accessibility, Full Disk Access, Screen &
System Audio Recording, Automation, Calendars...) together with the app's *designated
requirement*, a rule its signature must meet. Halcyon used to be signed ad-hoc, and an ad-hoc
requirement is the hash of that one build. Every update failed the rule, so macOS treated it as
a new app: the switches in System Settings still looked on, but Halcyon asked again.

Every build is now signed with one self-signed certificate, so the requirement is the same
for all of them:

```
identifier "com.petrbytes.halcyon" and certificate leaf = H"<the certificate's hash>"
```

It's free and needs no Apple Developer account. It doesn't notarize the app, so a downloaded
copy still needs **Open Anyway** on its first launch (updates from inside the app don't).

The fan helper doesn't depend on this: it's installed once and only asks for your password
again when its protocol version (`HelperProtocol.version`) changes.

## Where the certificate lives

- The repository secret `MACOS_SIGNING_P12`: the base64 of `halcyon-signing.p12`
  (password `halcyon`; the secret itself is what keeps the key private).
- CI (`build.yml`) passes it to `scripts/build-release.sh`. Release builds (tags) stop with an
  error if it's missing. Other builds without it sign with a throwaway certificate, which
  tests the signing steps but keeps no permissions.
- `codesign --display --requirements - /Applications/Halcyon.app` shows the requirement. The
  build log prints it too ("Designated requirement:"): the hash must be the same in every build.

Never commit the `.p12`. Anyone with the key could sign an app that macOS treats as Halcyon.
Keep a backup: a new certificate means everyone grants the permissions once more.

## Adding the secret

1. Open the repository's **Settings › Secrets and variables › Actions** and click
   **New repository secret**.
2. Name: `MACOS_SIGNING_P12`. Secret: the whole contents of `halcyon-signing.p12.base64`
   (one long line).
3. Save. The next push or tag signs with it.

To make a new certificate (only if the old one is lost): `scripts/make-signing-cert.sh <dir>`,
then replace the secret.

## After the first signed build

macOS still holds the permissions of the old ad-hoc builds, which the new one doesn't match.
Clear them once, then grant them again when Halcyon asks:

```sh
tccutil reset All com.petrbytes.halcyon
```

(Or remove Halcyon with the minus button in each list under System Settings › Privacy &
Security, then add it again.) From then on, updates keep them.

## Signing a local build

`scripts/build-release.sh` signs ad-hoc unless told otherwise. To sign with the Halcyon
certificate on your Mac, either import the `.p12` into your login keychain and run
`SIGN_IDENTITY="Halcyon Code Signing" ./scripts/build-release.sh`, or pass the base64 in
`MACOS_SIGNING_P12`.
