# Signing

Wickora release builds are signed with a single release keystore. The
keystore and its passwords are **never committed** to this repository.

## How CI signs

GitHub Actions reads four secrets from the `android-release` environment,
entered by the owner through the GitHub website
(Settings → Environments → android-release → Environment secrets):

- `ANDROID_KEYSTORE_BASE64` — the keystore file, base64-encoded
- `ANDROID_KEYSTORE_PASSWORD` — keystore password
- `ANDROID_KEY_ALIAS` — key alias (`wickora`)
- `ANDROID_KEY_PASSWORD` — key password

The workflows decode the keystore, write `android/key.properties`, and
validate the store with `keytool` before building. If any secret is
missing, the workflow fails before building anything. The release
workflow also verifies that the release APKs do not carry the Android
debug certificate, and that the debug APK does.

## Local release builds

Create `android/key.properties` (git-ignored) pointing at your keystore:

```properties
storePassword=<keystore password>
keyPassword=<key password>
keyAlias=wickora
storeFile=/absolute/path/to/wickora-release.jks
```

Without `android/key.properties`, `flutter build apk --release` fails
with a clear message. It never falls back to debug signing. Debug builds
(`flutter build apk --debug`) need no signing setup and install
side-by-side as "Wickora Dev" (`com.abybijo.wickora.dev`).

## Rules

- Never commit `*.jks`, `*.keystore`, or `android/key.properties`
  (all git-ignored).
- Never paste secret values into chat, issues, or screenshots; the owner
  enters them in GitHub directly.
- Keep an offline backup of the keystore and passwords. Losing them means
  future updates cannot be signed with the same key.
