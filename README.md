<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="brand/readme-banner-dark-v2.png">
    <img src="brand/readme-banner-light-v2.png" alt="Wickora. This is your Wikipedia. Rebuilt in a way you actually want to read." width="100%">
  </picture>
</p>

# Wickora

## Wikipedia has the answer. Reading it should not feel like work.

**This is your Wikipedia. Rebuilt in a way you actually want to read.**

**Initial public release** · Android · Free and open source

You open Wikipedia to learn one thing. Ten minutes later you are lost in a
wall of text, pinching to zoom, hunting for the section you came for, and
the back button has taken you somewhere you never chose.

Wickora fixes the reading.

Same Wikipedia. Same articles, live from the official APIs. A page built
for a phone, for your eyes, and for the way people actually read: start
at the top, jump straight to the part you need, stop anywhere, and pick
it up later exactly where you left it. Save it. Read it offline. Hear it
read aloud. Turn it into a clean PDF. Read it in your own language.

No account. No feed pulling at you. Nothing watching you read.

> Wickora is an independent reader. It is not affiliated with, endorsed
> by, or connected to Wikipedia or the Wikimedia Foundation. Article
> content is fetched live from Wikipedia through its official APIs and
> remains available under the
> [Creative Commons Attribution-ShareAlike licence (CC BY-SA)](https://creativecommons.org/licenses/by-sa/4.0/).
> Every article screen links back to its source on Wikipedia.

## Why readers switch

- **Long articles stop being a fight.** A large serif title, a full
  width lead photo, short comfortable lines, and quiet links. The page
  reads like a book, not a desktop site squeezed into a phone.
- **Contents you can actually use.** One labelled black pill opens every
  section and subsection, with thumbnails and a "You are here" marker.
  Tap a row and you land on that exact part. No endless scrolling.
- **Your place is kept.** Stop mid-article. Wickora remembers where you
  were and puts it on Home under Continue reading.
- **It works with no internet.** Save any article offline, organise
  saved reading into folders, and read on a bus, a train, or a flight.
- **Any article becomes a PDF.** Full text, every image with its
  caption, clean A4, no watermark. Built for students, engineers, and
  anyone who collects knowledge.
- **Your language, your call.** Thirty Wikipedia languages, plus a
  primary and secondary article language. Switch one article between
  them with one tap. Nothing else changes.
- **Listen instead.** Text to speech reads the article aloud and
  highlights the paragraph being spoken.
- **Fast where it counts.** Text loads first. Images follow in the
  background. You choose whether images preload on mobile data, Wi-Fi
  only, or any network.
- **Yours, on your phone.** Backup and restore to a file you control.
  Light, sepia, and dark themes. Text size, line spacing, and body font
  are yours to set. An Experimental page holds features still being
  refined, all off by default.

## Features

- **Home:** search right on Home, featured article, most read today, on
  this day, a random article, and Continue reading. Arrange the
  sections in your order.
- **Search:** live Wikipedia search with thumbnails and descriptions,
  search history, and browse categories from Science to Mathematics.
- **Reader:** every image in the article with its caption, find in
  article, link preview on long press, copy with source, share, and
  open in Wikipedia.
- **Saved and Offline:** folders, grid or list, your sort order, and
  full offline copies with their size shown.
- **Download PDF:** Standard or High image quality, your choice of file
  name and download folder.
- **Daily article:** one quiet notification with the featured article,
  at the time you set. Off until you turn it on.

## Screenshots

Real screens from the app.

| Home, light | Home, sepia | Home, dark |
| --- | --- | --- |
| ![Home, light](brand/screenshots/home-light.jpg) | ![Home, sepia](brand/screenshots/home-sepia.jpg) | ![Home, dark](brand/screenshots/home-dark.jpg) |

| Article, light | Article, sepia | Article, dark |
| --- | --- | --- |
| ![Article, light](brand/screenshots/article-light.jpg) | ![Article, sepia](brand/screenshots/article-sepia.jpg) | ![Article, dark](brand/screenshots/article-dark.jpg) |

| Search categories | Saved folders | Settings |
| --- | --- | --- |
| ![Search categories](brand/screenshots/search-categories-dark.jpg) | ![Saved folders](brand/screenshots/saved-folders-dark.jpg) | ![Settings](brand/screenshots/settings-dark.jpg) |

## Install

Download the APK for your device from
[GitHub Releases](https://github.com/AbyBijo/Wickora/releases).
Each file is separate, so you only download the one you need:

| File | For |
| --- | --- |
| `Wickora-arm64-v8a.apk` | Most modern phones (recommended) |
| `Wickora-armeabi-v7a.apk` | Older 32-bit ARM phones |
| `Wickora-x86_64.apk` | Emulators and Chromebooks |
| `Wickora-universal.apk` | Any device; larger, contains every ABI |
| `Wickora-debug.apk` | Testing only; installs side by side as "Wickora Dev" |
| `sha256sums.txt` | Checksums for all five APKs |

Open the downloaded APK and allow installation when Android asks.
The four release APKs are signed with the Wickora release key. The debug
APK is debug signed and meant for testing and development only.

## Build from source

Requirements: Flutter 3.50.3 (stable) and JDK 17.

```sh
git clone https://github.com/AbyBijo/Wickora.git
cd Wickora
./tools/unpack_assets.sh   # fonts and launcher icons
flutter pub get
flutter analyze
flutter test
flutter build apk --debug  # no signing setup needed
```

A release build needs signing configured first. Without it, the build
fails on purpose rather than silently using the debug key.
See [docs/signing.md](docs/signing.md).

## Inspiration

Inspiration from [Mahsa Nasiri](https://www.instagram.com/uidesignmahsa/),
whose Wikipedia redesign concept set the reading principles: line length
around forty characters, quiet underlined links, and a word label for
the main action.

## Developer

Built with Love by **Aby Bijo**.

- GitHub: https://github.com/AbyBijo
- Instagram: https://www.instagram.com/aby_bijo/
- Email: abybijo1978@gmail.com
- Buy Me a Coffee: https://buymeacoffee.com/AbyBijo

## Licence

Wickora's code is free software, licensed under the
[GNU General Public License v3.0](LICENSE). You may use, study, share,
and improve it, and forks must stay open under the same licence.

Copyright © 2027 Aby Bijo.

Article content belongs to its Wikipedia contributors and is available
under [CC BY-SA](https://creativecommons.org/licenses/by-sa/4.0/).
Bundled fonts (Lora, Noto Serif Malayalam, Noto Sans Malayalam) are
under the [SIL Open Font Licence](https://openfontlicense.org/).
Wickora is not affiliated with Wikipedia or the Wikimedia Foundation.

GitHub, Instagram, and Buy Me a Coffee names and logos are trademarks
of their respective owners. They appear in Wickora's About screen only
to link to the developer's own profiles (nominative use); Wickora is
not affiliated with or endorsed by any of them. Logo artwork is from
[Simple Icons](https://simpleicons.org/) (CC0), rendered in black and
white.
