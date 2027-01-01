# Wickora design reference

Source of inspiration: Mahsa Nasiri (@uidesignmahsa), Wikipedia article-page
redesign concept reel, 31 Dec 2026.
https://www.instagram.com/reel/Dhn0woGvz9K/

Wickora is an independent reader. It is not affiliated with Wikipedia or the
Wikimedia Foundation. Article content comes from Wikipedia under CC BY-SA.

## Principles taken from the reel

1. **Typography** — a serif in the spirit of the Wikipedia wordmark
   (she used Libertinus). Wickora bundles a serif for article text and
   headings; UI labels stay in a clean sans.
2. **Lead image to the top** — the article photo runs full-bleed to the top
   of the screen; Back / Save buttons float on the image instead of sitting
   in a white bar above it.
3. **Actions get their own place** — nothing sits inside the first paragraph
   cutting the first line short. Title row carries its own actions.
4. **Quiet links** — links are soft underlines in the text colour family,
   never bright blue pulling the eye away. Bigger body text, lines near
   40 characters on a phone.
5. **Contents is the main button** — the bottom bar leads with a word,
   "Contents", because long articles need it most. No row of six thin
   nameless icons.
6. **Contents from the bottom** — the contents panel rises as a bottom sheet
   over the article, within thumb reach.
7. **"You are here"** — the current section is named in words, not shown as
   a tiny dot.
8. **Folded sections with photos** — subsections fold under their section;
   each section can carry a thumbnail so it is found faster.
9. **Find in article** — search inside the article sits at the bottom of the
   contents sheet, next to the thumb.

## Wickora v1 screens

- Home: search, featured article, most read, random article.
- Article: full-bleed lead image with floating Back/Save, serif title,
  ~40-character measure, quiet underlined links, Contents as the main
  bottom action.
- Contents sheet: bottom sheet, "You are here", folded sections,
  find-in-article at the bottom.
- Search, Saved (offline), Settings (light/sepia/dark, text size,
  English/Malayalam).

## Frame details (inspected from the reel, 1 Jan 2027)

- Article: white page, hero photo full-bleed to the top (top ~35-40%),
  fading into the body. Floating dark circular buttons top-left (back, W);
  one dark pill top-right (search, tabs, account/globe). Large serif title,
  grey sans subtitle, pale circular edit button aligned with the title.
  Body ~17-19pt, 1.4-1.5 line height, links near-black with quiet grey
  underline.
- Bottom bar: two floating pills. Left, solid black with list icon and the
  word "Contents". Right, pale grey pill with five unlabelled icons
  (language, bookmark, share, Aa, more).
- Contents sheet: rises over the article, large rounded top corners, grab
  handle, serif "Contents" heading, pale circular close button. Rows carry
  a square rounded thumbnail, bold title, grey subtitle summarising folded
  parts, chevron at right. Current row highlighted pale grey with
  "You are here". Expanded section lists subsections indented to the title
  column. "Find in article" pill pinned at the bottom.
- Reference recreations drawn from these frames:
  reel-reference/reel-reference-1-moon-article.png and
  reel-reference-2-contents-sheet.png. Instagram exposed no direct video
  file, so exact frame grabs were not obtainable from the page; the browser
  inspection above is the source.

Correction from the actual captured frames: the article body text is a
clean sans (bold lead word), with serif reserved for the title and the
Contents heading. Captured frames saved as reel-frame-1-moon-article.png,
reel-frame-2-contents-sheet.png, reel-frame-3-after-pair.png in
reel-reference/ (Instagram's paused play triangle is visible in them).
