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
| Typecast | 41 | 2 | 11 | 54 | 76 % |
| Lattice | 31 | 2 | 10 | 43 | 72 % |
| Showpiece | 16 | 1 | 11 | 28 | 57 % |
| **All** | 88 | 5 | 32 | 125 | **70 %** |

**The 90 % asked for is not reached.** Only "works" is counted.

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
| Typecast | Table of contents | missing | no dialog appeared |
| Typecast | Columns (a section) | works | in .docx, and still there after reopening |
| Typecast | Page size | works | in .docx, and still there after reopening |
| Typecast | Margins | works | in .docx, and still there after reopening |
| Typecast | Paragraph spacing | works | in .docx, and still there after reopening |
| Typecast | Hanging indent | works | in .docx, and still there after reopening |
| Typecast | Spelling check | partly | LibreOffice's dialog opens inside the window; its result not tested |
| Typecast | Symbol | works | in .docx, and still there after reopening |
| Typecast | Export PDF | works | a file was written |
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
| Lattice | Pivot table | missing | no dialog appeared |
| Lattice | Conditional formatting | partly | LibreOffice's dialog opens inside the window; its result not tested |
| Lattice | Cell borders | works | in .xlsx, and still there after reopening |
| Lattice | Fill handle (series) | works | in .xlsx, and still there after reopening |
| Lattice | Export CSV | works | a file was written |
| Lattice | Data validation | missing | no dialog appeared |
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
| Showpiece | Transitions | missing | not in the saved .pptx |
| Showpiece | Animations | missing | not in the saved .pptx |

## The rest

| App | Feature | Result | How we know |
|---|---|---|---|
| Typecast | Mail merge | missing | not built |
| Typecast | Equations | missing | not built |
| Typecast | Shapes and text boxes | missing | not built |
| Typecast | Table borders and shading | missing | not built |
| Typecast | Captions and cross-references | missing | not built |
| Typecast | Format painter | missing | not built |
| Typecast | Paste a picture from the clipboard | missing | not built |
| Typecast | Watermark and page colour | missing | not built |
| Typecast | Navigation by headings | missing | not built |
| Typecast | Change a chart's type or numbers | missing | LibreOffice's chart type and data windows do not open through LibreOfficeKit; a new chart holds sample numbers |
| Typecast | Print | partly | the arguments to `lp` are unit tested; nothing was printed |
| Lattice | Custom number format | missing | not built |
| Lattice | Paste values only | missing | not built |
| Lattice | Named ranges | missing | not built |
| Lattice | Text to columns, remove duplicates | missing | not built |
| Lattice | Hide rows and columns | missing | not built |
| Lattice | Protect a sheet | missing | not built |
| Lattice | Change a chart's type or data range | missing | LibreOffice's chart type and data windows do not open through LibreOfficeKit; delete it, select other cells and insert again |
| Lattice | Print area and page setup | missing | not built |
| Lattice | Column letters and row numbers, resizing | works | by hand: click, drag a column and a row edge, double click to fit |
| Lattice | Print | partly | nothing was printed |
| Showpiece | Present full screen | works | by hand: F5 and the button, arrows, PageDown, Space, click, Esc |
| Showpiece | Change a chart's type or numbers | missing | LibreOffice's chart type and data windows do not open through LibreOfficeKit; a new chart holds sample numbers |
| Showpiece | Presenter view on a second screen | missing | not built |
| Showpiece | Play transitions | missing | not built |
| Showpiece | SmartArt | missing | not built |
| Showpiece | Video and sound | missing | not built |
| Showpiece | Align, distribute and group objects | missing | not built |
| Showpiece | Reorder slides by dragging | missing | not built |
| Showpiece | Themes | missing | not built |
| Showpiece | Master slides | missing | the window painted ordinary slides in master view, so the buttons were removed |
| Showpiece | Print | partly | nothing was printed |

## Clicked by hand

On a private test desktop, 28 and 29 December 2026: the toolbar buttons of the three
apps and their own dialogs, the File menu, the find bar, the start screen
(open, recover, discard, templates), tabs, the comments and changes panel,
column and row headers, sheet tabs, the slide show, a password file (wrong,
then right), and killing the engine under an edited document and opening the
kept copy; on the 29th also the three freeze buttons (scrolled, saved, reopened)
and Chart in all three apps (saved and reopened).

Not clicked: the Report, Meeting notes, Invoice and Showpiece templates; the
spelling button in Lattice and Showpiece; Reply, Resolve and Delete for a
sheet's comment; most choices inside the Spacing, Borders and Layout lists
(one each was picked); Ctrl+C, Ctrl+X and Ctrl+V.

Known faults seen there:

- LibreOffice still paints comments beside a text page, and draws them badly.
- A reply to a comment is followed by LibreOffice's own line quoting it.
- A sheet comment's author reads "Unknown Author".
- Slide comments open in LibreOffice's own small box and are not listed in the
  panel.
- A link put on a slide outside a text box gets a very narrow box of its own.
- A new chart can be moved and resized, but its type and numbers cannot be
  changed here; on a slide or page it can cover what was there.

## Fixed on 29 December

- Saving a file that held a chart or another embedded object dropped it: the
  engine's "no active content" setting also stopped such objects loading.
- The engine was killed at random (exit -9): `bwrap --die-with-parent` fires
  when the thread that started it ends, and the Dart VM retires idle threads.
  30 of 30 runs of `tool/samples.dart` afterwards ended cleanly, and no engine
  was left running.

## Keeping formatting

Every "works" row above passed a save, a reopen and a second save. That shows
the thing made here survives; it does **not** show that a file made in
Microsoft Office comes through unchanged. No file from Microsoft Office was
tried. LibreOffice is known to change some layout and to drop some newer
features of such files.
