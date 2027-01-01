# Wickora v1.0.2

- Fixed article taps doing nothing: recent-history bookkeeping threw
  on an unmodifiable list before navigation. Navigation now pushes
  first via a navigator key; history can never block a tap.
- Dedicated article loading page: title, Back, "Loading article…",
  with summary-first progressive loading and a bounded timeout.
- API hardening: central configuration, gzip, typed errors with
  status codes, retry with backoff, in-memory caching for articles,
  search and home feed (stale-while-revalidate).
- Settings > API: live Wikipedia connection test for summary,
  search and feed endpoints with status and timing.
- CI prints the signing certificate SHA-256 fingerprint for
  run-to-run comparison.
- Settings storage-permission button is never silent: it explains
  the status in a dialog, with Open app settings and a
  Test download folder action that writes a proof file to
  Downloads/Wickora via MediaStore.
