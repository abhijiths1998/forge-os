# Step 11: the launcher, exactly as the user's page

The user asked, twice: "use this exact ui/ux and animations for our
search/rofi". Reference: launcher/launcher.html (their page "Rofi launcher
motion", version 1798297522-417c). Sizes, colours, type, constants, shader and
behaviour are copied from it. It replaces the look of today's launcher; where
the two differ, the page wins. ASK.md's search and privacy rules stay.

## Copied

- The bar: up to 700 wide with 32 corners, 64 high, top at 13 % of the screen
  (54 to 110), Inter, 24 px search text. Rows of 50 with 34 px icons, six at
  most, matched letters bold, the group's name on the right.
- The blue selection bar with its two springs (the leading edge is faster).
- Four round buttons beside the bar (Apps, Windows, Run, Files). They melt out
  of the bar's edge when it is empty and back into it when typing starts, and
  the bar widens to take their place. Tab goes to the next one. On a narrow
  screen they sit below.
- Results slide to their new places as the text changes; new ones come in one
  after another; ones that go fade. Its matching order, sums, and "Nothing
  matches. Try fewer letters."
- Open and close: Stretch .62 s, Droplet .95, Pop .34, Slide .46, Unfold .6,
  Zoom .34, Flip .62, Random. Results: Cascade, Flip, Glide, Pop, None, Random.
  Turns round halfway. Bounce 45 %, speed 100 %. Opens with Stretch, closes
  with Pop.
- Looks: Liquid (default, light text), Liquid light (dark text), Frosted.
  Shapes that meet blend like drops, light bends at the edge with a little
  colour split, the rim's light follows the pointer, the desktop dims behind.
- On launch the app's icon flies up, grows and fades.

## Real instead of sample

- Apps: installed apps with their own icons. Windows: open windows, with their
  workspace; Enter goes to one. Run: programs on PATH, with arguments, started
  without a shell; terminal programs open in Forge Terminal. Files: by name,
  then text inside files.
- Ask has no place on the page, so it keeps the page's rows: an "Ask" row last,
  Ctrl+Enter as today, the answer in the list's area in the same type.
- The app starts at once; it never waits for the flying icon. The page's "would
  open here" text, its options panel and its wallpaper are not copied.
- The options go to Forge Themes, on the Motion page, under Launcher: Open,
  Close, Results, Look, Bounce, Speed; and the selection's colour: the page's
  blue (default) or the accent. Kept in theme.json (`launcher`), read live.

## Where

- forge-comp draws the glass and the open and close movement: the page's shader
  over the real backdrop (windows too, not only the wallpaper), with the bar and
  the four circles as one joined shape, sharing the mesh and spring of step 10.
- The shell draws the contents, matched to the glass frame by frame: text must
  never slide against its glass.

## Rules

- Keys typed while it opens are kept, as today. It takes typing at once, not
  after the animation.
- Text stays readable (4.5:1) on every bundled wallpaper and over a white
  window; the glass behind the text darkens or lightens as needed.
- Reduced motion or animations off: no movement. A failed shader: Frosted.
- Under 4 ms a frame at 1080p. Open and still, it draws 0 frames, apart from
  the text cursor.

## Done when

Page and launcher compared side by side, three rounds: each look, each mode,
typing, no match, a sum, and each open and close effect at 0, 20, 40, 60, 80 and
100 %. Interrupted halfway both ways. All of today's launcher tests still pass.
