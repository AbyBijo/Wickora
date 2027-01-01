# Wickora v1.0.1 — Wikipedia, made calm to read

Fixes from the first phone test, plus the official Wikipedia app API.

- **Splash screen** — the W mark on white (dark in night mode) while
  the app starts.
- **Articles open reliably** — article body now comes from the same
  official endpoints the Wikipedia app uses (`page/summary` +
  `page/mobile-html`): full text, exact in-text links, and every
  image with its caption inside the article. Requests retry once,
  and errors show the real reason with a Try again button.
- **Search on Home** — typing in the Home search field shows results
  right there; tapping one opens the article. The Search tab stays.
- **Download PDF, complete** — the PDF now includes every section
  image with its caption, still with no watermark.
- **Settings > Downloads** — PDF image quality (Standard / High),
  download location (Downloads/Wickora), and a storage-permission
  row. Modern Android needs no permission for Downloads; older
  versions can grant it there.
- **Faster CI** — non-release builds produce only the arm64-v8a APK.
  Releases still build every ABI.

Wickora is an independent reader, not affiliated with Wikipedia or
the Wikimedia Foundation. Article content is available under CC BY-SA.
