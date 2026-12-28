# Foundry: what of Word, Excel and PowerPoint works

Two tables. The first is printed by `tool/coverage.dart`: each feature is done
through the engine as the app does it, saved as .docx/.xlsx/.pptx, looked for
in the file's XML, then opened and saved again and looked for once more. It
tests the engine and the file, **not the toolbar buttons**. The second holds
what that tool does not reach. The list of features is our own judgement of
what people use; it is not a survey.

## Count

| App | Works | Partly | Missing | All | Works |
|---|---|---|---|---|---|
| Typecast | 40 | 2 | 10 | 52 | 77 % |
| Lattice | 28 | 4 | 10 | 42 | 67 % |
| Showpiece | 14 | 4 | 9 | 27 | 52 % |
| **All** | 82 | 10 | 29 | 121 | **68 %** |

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
| Lattice | Freeze panes | works | in .xlsx, and still there after reopening |
| Lattice | Fill down | works | in .xlsx, and still there after reopening |
| Lattice | New sheet | works | in .xlsx, and still there after reopening |
| Lattice | Rename sheet | works | in .xlsx, and still there after reopening |
| Lattice | Insert and delete rows | works | in .xlsx, and still there after reopening |
| Lattice | Column width | works | in .xlsx, and still there after reopening |
| Lattice | Row height | works | in .xlsx, and still there after reopening |
| Lattice | Find and replace | works | in .xlsx, and still there after reopening |
| Lattice | Comment | works | in .xlsx, and still there after reopening |
| Lattice | Chart | missing | not in the saved .xlsx |
| Lattice | Pivot table | missing | no dialog appeared |
| Lattice | Conditional formatting | partly | LibreOffice's dialog opens inside the window; its result not tested |
| Lattice | Cell borders | works | in .xlsx, and still there after reopening |
| Lattice | Fill handle (series) | partly | the engine fills and saves a series; there is no handle to drag in the window |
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
| Showpiece | Chart | missing | not in the saved .pptx |
| Showpiece | Slide background | works | in .pptx, and still there after reopening |
| Showpiece | Speaker notes | partly | the engine writes them; the window cannot show or edit the notes page |
| Showpiece | Comment | works | in .pptx, and still there after reopening |
| Showpiece | Master slides | works | in .pptx, and still there after reopening |
| Showpiece | Slide size | works | in .pptx, and still there after reopening |
| Showpiece | Transitions | partly | saved in .pptx; Foundry's own show does not play them |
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
| Typecast | Print | partly | the arguments to `lp` are unit tested; nothing was printed |
| Lattice | Custom number format | missing | not built |
| Lattice | Paste values only | missing | not built |
| Lattice | Named ranges | missing | not built |
| Lattice | Text to columns, remove duplicates | missing | not built |
| Lattice | Hide rows and columns | missing | not built |
| Lattice | Protect a sheet | missing | not built |
| Lattice | Print area and page setup | missing | not built |
| Lattice | Column letters and row numbers, resizing | partly | seen in a screenshot; clicking and dragging not tested |
| Lattice | Print | partly | nothing was printed |
| Showpiece | Present full screen | partly | F5 filled a test desktop with the first slide (screenshot); moving through slides was not tried |
| Showpiece | Presenter view on a second screen | missing | not built |
| Showpiece | Play transitions | missing | not built |
| Showpiece | SmartArt | missing | not built |
| Showpiece | Video and sound | missing | not built |
| Showpiece | Align, distribute and group objects | missing | not built |
| Showpiece | Reorder slides by dragging | missing | not built |
| Showpiece | Themes | missing | not built |
| Showpiece | Print | partly | nothing was printed |

## Keeping formatting

Every "works" row above passed a save, a reopen and a second save. That shows
the thing made here survives; it does **not** show that a file made in
Microsoft Office comes through unchanged. No file from Microsoft Office was
tried. LibreOffice is known to change some layout and to drop some newer
features of such files.
