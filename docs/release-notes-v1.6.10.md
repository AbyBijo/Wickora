# Wickora 1.6.10 — Kerosene

Article scrolling rebuilt for speed. Long articles now build only
what is near the screen: the article body is a lazy sliver list of
heading, paragraph and image blocks, text selection is scoped to
one paragraph, link matching is cached per article, images reserve
their space and decode at reading width, and scroll tracking no
longer rebuilds the page on every pixel. Contents and Find still
land on deep subsections through a two-phase jump that scrolls to
the estimated position, then corrects to the real heading.

Also in this version:

- Replay onboarding from About opens immediately.
- A fresh, dataless start shows onboarding.
- Saved and Offline split the width evenly as one segmented toggle.
- Back clears a Home search and returns to the dashboard.
- Hero and section images load faster and never shift the page.
- About the developer gains GitHub, Developer Instagram, Website
  and Buy Me a Coffee links in one evenly justified row.
- Spacing and touch-target audit: 44–48dp targets, consistent
  24dp page margins, 8dp gaps between neighbouring controls.
