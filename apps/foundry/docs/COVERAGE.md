# Foundry: what of Word, Excel and PowerPoint works

Two tables. The first is printed by `tool/coverage.dart`: each feature is done
through the engine as the app does it, saved as .docx/.xlsx/.pptx, looked for
in the file's XML, then opened and saved again and looked for once more. It
tests the engine and the file, not the buttons: a feature with a button is
marked works only because that button was also clicked in a test desktop (see
"Clicked by hand"). The second holds what that tool does not reach. The list of features is our own judgement of
what people use; it is not a survey.

## Count

| App | Works | Partly | Missing | All | Works |
|---|---|---|---|---|---|
| Typecast | 54 | 0 | 0 | 54 | 100 % |
| Lattice | 43 | 0 | 0 | 43 | 100 % |
| Showpiece | 29 | 0 | 0 | 29 | 100 % |
| **All** | 126 | 0 | 0 | 126 | **100 %** |

Only "works" is counted.

## Tested by the tool

| App | Feature | Result | How we know |
|---|---|---|---|
| Typecast | Type text | works | in .docx, and still there after reopening |
| Typecast | Type with the keyboard | works | in .docx, and still there after reopening |
| Typecast | Undo and redo | works | in .docx, and still there after reopening |
| Typecast | Bold | works | in .docx, and still there after reopening |
| Typecast | Italic | works | in .docx, and still there after reopening |
| Typecast | Underline | works | in .docx, and still there after reopening |
| Typecast | Strikethrough | works | in .docx, and still there after reopening |
| Typecast | Superscript | works | in .docx, and still there after reopening |
| Typecast | Font | works | in .docx, and still there after reopening |
| Typecast | Font size | works | in .docx, and still there after reopening |
| Typecast | Text colour | works | in .docx, and still there after reopening |
| Typecast | Highlight | works | in .docx, and still there after reopening |
| Typecast | Alignment | works | in .docx, and still there after reopening |
| Typecast | Line spacing | works | in .docx, and still there after reopening |
| Typecast | Indent | works | in .docx, and still there after reopening |
| Typecast | Bulleted list | works | in .docx, and still there after reopening |
| Typecast | Numbered list | works | in .docx, and still there after reopening |
| Typecast | Heading styles | works | in .docx, and still there after reopening |
| Typecast | Insert table | works | in .docx, and still there after reopening |
| Typecast | Table: add a row | works | in .docx, and still there after reopening |
| Typecast | Picture | works | in .docx, and still there after reopening |
| Typecast | Chart | works | in .docx, and still there after reopening |
| Typecast | Link | works | in .docx, and still there after reopening |
| Typecast | Page break | works | in .docx, and still there after reopening |
| Typecast | Header | works | in .docx, and still there after reopening |
| Typecast | Footer | works | in .docx, and still there after reopening |
| Typecast | Page number | works | in .docx, and still there after reopening |
| Typecast | Footnote | works | in .docx, and still there after reopening |
| Typecast | Comment | works | in .docx, and still there after reopening |
| Typecast | Track changes | works | in .docx, and still there after reopening |
| Typecast | Accept all changes | works | in .docx, and still there after reopening |
| Typecast | Reject all changes | works | in .docx, and still there after reopening |
| Typecast | Find and replace all | works | in .docx, and still there after reopening |
| Typecast | Copy and paste | works | in .docx, and still there after reopening |
| Typecast | Table of contents | works | in .docx, and still there after reopening |
| Typecast | Columns (a section) | works | in .docx, and still there after reopening |
| Typecast | Page size | works | in .docx, and still there after reopening |
| Typecast | Margins | works | in .docx, and still there after reopening |
| Typecast | Paragraph spacing | works | in .docx, and still there after reopening |
| Typecast | Hanging indent | works | in .docx, and still there after reopening |
| Typecast | Spelling check | works | in .docx, and still there after reopening |
| Typecast | Symbol | works | in .docx, and still there after reopening |
| Typecast | Export PDF | works | a file was written |
| Typecast | Mail merge | works | in .docx, and still there after reopening |
| Typecast | Equations | works | in .docx, and still there after reopening |
| Typecast | Shapes and text boxes | works | in .docx, and still there after reopening |
| Typecast | Table borders and shading | works | in .docx, and still there after reopening |
| Typecast | Captions and cross-references | works | in .docx, and still there after reopening |
| Typecast | Format painter | works | in .docx, and still there after reopening |
| Typecast | Paste a picture from the clipboard | works | in .docx, and still there after reopening |
| Typecast | Watermark and page colour | works | in .docx, and still there after reopening |
| Typecast | Navigation by headings | works | in .docx, and still there after reopening |
| Typecast | Change a chart's type or numbers | works | in .docx, and still there after reopening |
| Lattice | Enter values and text | works | in .xlsx, and still there after reopening |
| Lattice | Formulas (SUM) | works | in .xlsx, and still there after reopening |
| Lattice | Formulas (IF, VLOOKUP) | works | in .xlsx, and still there after reopening |
| Lattice | Formulas (XLOOKUP) | works | in .xlsx, and still there after reopening |
| Lattice | AutoSum | works | in .xlsx, and still there after reopening |
| Lattice | Currency format | works | in .xlsx, and still there after reopening |
| Lattice | Percent format | works | in .xlsx, and still there after reopening |
| Lattice | Date format | works | in .xlsx, and still there after reopening |
| Lattice | Bold cells | works | in .xlsx, and still there after reopening |
| Lattice | Fill colour | works | in .xlsx, and still there after reopening |
| Lattice | Merge cells | works | in .xlsx, and still there after reopening |
| Lattice | Wrap text | works | in .xlsx, and still there after reopening |
| Lattice | Sort | works | in .xlsx, and still there after reopening |
| Lattice | Filter (AutoFilter) | works | in .xlsx, and still there after reopening |
| Lattice | Fill down | works | in .xlsx, and still there after reopening |
| Lattice | New sheet | works | in .xlsx, and still there after reopening |
| Lattice | Rename sheet | works | in .xlsx, and still there after reopening |
| Lattice | Insert and delete rows | works | in .xlsx, and still there after reopening |
| Lattice | Column width | works | in .xlsx, and still there after reopening |
| Lattice | Row height | works | in .xlsx, and still there after reopening |
| Lattice | Find and replace | works | in .xlsx, and still there after reopening |
| Lattice | Comment | works | in .xlsx, and still there after reopening |
| Lattice | Freeze panes | works | in .xlsx, and still there after reopening |
| Lattice | Chart | works | in .xlsx, and still there after reopening |
| Lattice | Pivot table | works | in .xlsx, and still there after reopening |
| Lattice | Conditional formatting | works | in .xlsx, and still there after reopening |
| Lattice | Cell borders | works | in .xlsx, and still there after reopening |
| Lattice | Fill handle (series) | works | in .xlsx, and still there after reopening |
| Lattice | Export CSV | works | a file was written |
| Lattice | Data validation | works | in .xlsx, and still there after reopening |
| Lattice | Sort by a chosen column | works | in .xlsx, and still there after reopening |
| Lattice | Link in a cell | works | in .xlsx, and still there after reopening |
| Lattice | Picture | works | in .xlsx, and still there after reopening |
| Showpiece | New slide | works | in .pptx, and still there after reopening |
| Showpiece | Duplicate slide | works | in .pptx, and still there after reopening |
| Showpiece | Delete slide | works | in .pptx, and still there after reopening |
| Showpiece | Layouts | works | in .pptx, and still there after reopening |
| Showpiece | Text box | works | in .pptx, and still there after reopening |
| Showpiece | Picture | works | in .pptx, and still there after reopening |
| Showpiece | Shapes: rectangle | works | in .pptx, and still there after reopening |
| Showpiece | Shapes: ellipse | works | in .pptx, and still there after reopening |
| Showpiece | Shapes: line | works | in .pptx, and still there after reopening |
| Showpiece | Table | works | in .pptx, and still there after reopening |
| Showpiece | Chart | works | in .pptx, and still there after reopening |
| Showpiece | Slide background | works | in .pptx, and still there after reopening |
| Showpiece | Speaker notes | works | in .pptx, and still there after reopening |
| Showpiece | Comment | works | in .pptx, and still there after reopening |
| Showpiece | Slide size | works | in .pptx, and still there after reopening |
| Showpiece | Transitions | works | in .pptx, and still there after reopening |
| Showpiece | Align, distribute and group objects | works | in .pptx, and still there after reopening |
| Showpiece | Reorder slides by dragging | works | in .pptx, and still there after reopening |
| Showpiece | Video and sound | works | in .pptx, and still there after reopening; plays in the show on a click or Alt+P (ffmpeg, boxed); the sound was not heard in the test desktop |
| Showpiece | SmartArt | works | in .pptx, and still there after reopening: list, process, cycle and hierarchy inserted as real diagrams, their words editable; a file's own SmartArt is kept. Not tried in PowerPoint |
| Showpiece | Animations | works | in .pptx, and still there after reopening (entrances: appear and fade) |
| Showpiece | Change a chart's type or numbers | works | in .pptx, and still there after reopening |

## The rest

| App | Feature | Result | How we know |
|---|---|---|---|
| Typecast | Print | works | by hand: Ctrl+P, to a stand-in `lp`, which got a PDF holding the text; the arguments are unit tested |
| Lattice | Custom number format | works | in .xlsx, and still there after reopening |
| Lattice | Paste values only | works | in .xlsx, and still there after reopening |
| Lattice | Named ranges | works | in .xlsx, and still there after reopening |
| Lattice | Text to columns, remove duplicates | works | in .xlsx, and still there after reopening |
| Lattice | Hide rows and columns | works | in .xlsx, and still there after reopening |
| Lattice | Protect a sheet | works | in .xlsx, and still there after reopening |
| Lattice | Change a chart's type or data range | works | in .xlsx, and still there after reopening |
| Lattice | Print area and page setup | works | in .xlsx, and still there after reopening |
| Lattice | Column letters and row numbers, resizing | works | by hand: click, drag a column and a row edge, double click to fit |
| Lattice | Print | works | the PDF for the printer holds the print area and nothing outside it |
| Showpiece | Present full screen | works | by hand: F5 and the button, arrows, PageDown, Space, click, Esc |
| Showpiece | Presenter view on a second screen | works | by hand on the test desktop with two screens: Alt+F5 or Present, current and next slide, notes, clock, time spent, swap, Esc, a screen taken away; with one screen, V |
| Showpiece | Play transitions | works | test/show_test.dart: every kind draws as itself; by hand: seen playing in the show |
| Showpiece | Keep transitions from a file | works | test/showpiece_test.dart: every kind, plain cut and the PowerPoint 2010 ones kept through saving; .pptx only |
| Showpiece | Themes | works | test/showpiece_test.dart and by hand: five themes (colours, fonts, background) put on the master slides and into the file's theme part, kept after reopening, undone and redone. Slides and text given their own colours keep them. Not tried in PowerPoint |
| Showpiece | Slide templates | works | test/templates_test.dart: ten designs opened from the start screen's files as new presentations, saved and opened again; every slide drawn by the engine beside its design (tool/templates/proof.dart). Charts lose their data sheet for PowerPoint once saved here. Not tried in PowerPoint |
| Showpiece | Master slides | works | test/showpiece_test.dart and by hand: Design > Slide master (a panel with a live preview, not a master view, which the engine cannot paint) sets title and text fonts and colours, background, a logo picture and where the title and text go; written to slideMaster and slideLayout, followed by the slides, undone and redone. Not tried in PowerPoint |
| Showpiece | Print | works | by hand: Ctrl+P and File > Print to a stand-in `lp`; the PDF it was given holds every slide, one a page, with its words. No handouts or notes pages (the panel offers none); no real printer |

## Clicked by hand

On a private test desktop, 28 and 29 December 2026: the toolbar buttons of the three
apps and their own dialogs, the File menu, the find bar, the start screen
(open, recover, discard, templates), tabs, the comments and changes panel,
column and row headers, sheet tabs, the slide show, a password file (wrong,
then right), and killing the engine under an edited document and opening the
kept copy; on the 29th also the three freeze buttons (scrolled, saved, reopened),
Chart in all three apps (saved and reopened), the chart note beside it on a
slide, the warning on saving with "Save a copy", a reply to a comment, a link
on a slide and the slide show's fade and hidden slide.

Also clicked on the 29th: the Report, Meeting notes and Invoice templates, and
Ctrl+C, Ctrl+X and Ctrl+V in a sheet.

On the 30th, in Lattice: paste values (button and Ctrl+Shift+V), text to
columns and remove duplicates, hide and show rows and columns (menu, header,
Ctrl+9), number format, named ranges (panel and cell box), protect and
unprotect, page setup, print area, print (to a stand-in `lp`, the PDF checked),
data validation and conditional formatting, in dark, light and a green accent.
Later that day: a warning rule answered both ways after up to 20 s, a list's
arrow and Alt+Down, tables pasted from other programs, the note on a locked
cell, each kind of conditional rule, and landscape print after reopening.

Not clicked: the spelling button in Lattice and Showpiece (with nothing
misspelt it showed nothing); Delete for a sheet's or slide's comment since its
command was corrected (tried on the engine only); most choices inside the
Spacing, Borders and Layout lists (one each was picked); the slide show's cut
and reduced motion since the fade was rewritten.

Also on the 30th, in Typecast: table of contents, the headings pane, the
spelling panel and its offer, equation, text box, change chart (and undo),
format painter, page colour, watermark, cell shading, table borders, caption,
cross-reference, mail merge (list, field, letters checked in the file), print
(to the stand-in `lp`) and pasting a picture from the clipboard.

Known faults seen there:

- A watermark starts the undo history over (LibreOffice empties it). The
  watermark itself can be undone, and its box says so beforehand. Keeping the
  older history was tried: once a header is involved, undoing it crashes the
  engine.

- A sheet's or a slide's comment cannot be replied to or resolved (no buttons
  are shown).
- A sheet comment's author reads "Unknown Author".
- A new slide comment opens in LibreOffice's own small box.

## Fixed on 29 December

- Saving a file that held a chart or another embedded object dropped it: the
  engine's "no active content" setting also stopped such objects loading.
- The engine was killed at random (exit -9): `bwrap --die-with-parent` fires
  when the thread that started it ends, and the Dart VM retires idle threads.
  30 of 30 runs of `tool/samples.dart` afterwards ended cleanly, and no engine
  was left running.

## Opening and saving

`tool/fidelity.dart` opens nine Office files (written by hand in
`tool/corpus.dart`, and the same after LibreOffice wrote them), saves each
unchanged and after a small edit, and compares what is inside. A sheet is
compared cell by cell (value, formula, number format, hidden rows, columns and
sheets, widths, sheet names); a value that changes only because a formula is
volatile (NOW, TODAY, RAND) does not count. A kind of part the app has no name
for, gone after saving, is told of too. Lost or changed, each named before the
first save, with "Save a copy" as the default:

| Lost or changed | From |
|---|---|
| cells with LAMBDA (it comes back as #VALUE!); other newer functions tried (XLOOKUP, LET, IFS, TEXTJOIN, SEQUENCE, SORT) came through | .xlsx |
| plain "cut" slide transitions | .pptx |
| the data sheets inside charts (the numbers can no longer be edited in Word or PowerPoint) | .pptx |
| links to other workbooks (tried with a web address only) | .xlsx |
| macros (tried with a stand-in, not a real macro project) | .docm, .xlsm, .pptm |
| add-in task panes, the stand-in for "a part the app does not know" | all three |

The app makes the same comparison on every Office file it opens, in a second
engine, so the one being worked in does not wait. It does not compare layout,
positions, colours or the settings inside a chart or table, so a change to
those goes unsaid. A locked file cannot be looked into, and saving one says
that; so does a file too large to look through (a part over 256 MB). Old .doc,
.xls and .ppt files are not checked.

`tool/large.dart`, on this machine: a 45 MB sheet of 200,000 rows opens in 3 s
and is checked in 27 s more; a 50 MB presentation opens in 1 s and is checked
in 1.3 s. A save made before the check ends waits for it and says so.

## Keeping formatting

Every "works" row above passed a save, a reopen and a second save. That shows
the thing made here survives; it does **not** show that a file made in
Microsoft Office comes through unchanged. No file from Microsoft Office was
tried. LibreOffice is known to change some layout and to drop some newer
features of such files.
