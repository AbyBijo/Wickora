# Wickora

Current version: **1.6.11 — Sandpaper**.

**Wikipedia, made calm to read.**

Wickora is an independent Wikipedia reader for Android, built with Flutter.
It keeps what matters on a reading screen: lines near forty characters,
quiet underlined links that do not rely on colour alone, and a word label
on the action that matters most — **Contents**.

> Wickora is an independent app. It is not affiliated with, endorsed by, or
> connected to Wikipedia or the Wikimedia Foundation. Article content is
> fetched live from Wikipedia through its official app API
(page summary + mobile-html) and remains available under the
> [Creative Commons Attribution-ShareAlike licence (CC BY-SA)](https://creativecommons.org/licenses/by-sa/4.0/);
> every article screen links back to its source on Wikipedia.

## Features

- **Home** — search right on Home, featured article, most read today,
  and a random article.
- **Search** — live Wikipedia search with thumbnails, plus browse
  categories (Science, History, Geography and more) that open
  their articles with thumbnails.
- **Article reader** — the lead image runs full-bleed to the top of the
  screen with the buttons floating on it; a large serif title; bigger body
  text at a comfortable measure; links as soft underlines in the text
  colour, never bright blue.
- **Contents** — the main bottom action is a labelled black pill. It opens
  a bottom sheet over the article: folded sections with thumbnails, the
  current section marked "You are here", and *Find in article* pinned at
  thumb reach.
- **Saved** — save articles to read offline, organise them into
  folders, grid or list, sorted your way. Saved articles stay on the
  phone; there is no account and no cloud.
- **Download PDF** — any article as a clean A4 PDF in
  Downloads/Wickora: full text, every image with its caption, no
  watermark. Image quality (Standard / High) lives in Settings.
- **Settings** — each category (Appearance, Reading, Home, Language
  with thirty Wikipedia languages, Saved, Downloads, Storage,
  Experimental, About) opens its own page. Experimental sits just
  above About, everything off by default. About carries licences,
  the design inspiration credit and a named changelog.
- **Bell additions** — reading position memory with Continue
  reading, optional auto theme by time, image quality, offline
  articles in their own Saved tab, daily article notification,
  home layout order, search history, link preview, backup and
  restore, per-article language pair, and listen with text to
  speech and paragraph highlighting.

## Design credit

Inspiration from Mahsa Nasiri, whose Wikipedia redesign concept
set the reading principles — line length around forty characters,
quiet underlined links, and a word label for the main action:
https://www.instagram.com/uidesignmahsa/

## Download

Releases are published on GitHub Releases. Pick the APK for your device —
each file is separate, so you only download the one you need:

| File | For |
| --- | --- |
| `Wickora-arm64-v8a.apk` | Most modern phones (recommended) |
| `Wickora-armeabi-v7a.apk` | Older 32-bit ARM phones |
| `Wickora-x86_64.apk` | Emulators and Chromebooks |
| `Wickora-universal.apk` | Any device; larger, contains every ABI |
| `Wickora-debug.apk` | Testing only; installs side-by-side as "Wickora Dev" |
| `sha256sums.txt` | Checksums for all five APKs |

The four release APKs are signed with the Wickora release key. The debug
APK is debug-signed and is for testing and development only.

## Building

Requirements: Flutter 3.50.3 (stable) and JDK 17.

```sh
flutter pub get
flutter analyze
flutter test
flutter build apk --debug          # no signing setup needed
```

A release build needs signing configured first — without it, the build
fails on purpose rather than silently using the debug key. See
[docs/signing.md](docs/signing.md).

## Project layout

- `lib/` — the Flutter app (Dart).
- `android/` — Android shell; a small platform channel provides the
  app-private files directory, opening URLs, and sharing text.
- `docs/design-reference.md` — the design principles the UI follows.
- `.github/workflows/ci.yml` — signed CI builds, arm64-v8a artifact only.
  Full all-ABI builds happen in the release workflow.
- `.github/workflows/release.yml` — tag-driven GitHub Release pipeline.
