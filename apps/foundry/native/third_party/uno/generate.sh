#!/bin/sh
# Rewrites include/ from the SDK of the installed LibreOffice's version
# (Arch: libreoffice-fresh-sdk, installed or unpacked). Arch's libreoffice-fresh
# ships these headers empty, so the ones the engine needs are kept here (MPL-2.0,
# as LibreOffice). $1: the folder holding the SDK's usr/.
set -e
here=$(cd "$(dirname "$0")" && pwd)
sdk=${1:-/}
program=/usr/lib/libreoffice/program
types="
beans.NamedValue beans.PropertyValue beans.XPropertySet
container.XEnumeration container.XEnumerationAccess container.XIndexAccess container.XNameAccess container.XNameContainer container.XNamed
document.XEmbeddedObjectSupplier document.XEmbeddedObjectSupplier2
frame.XComponentLoader frame.XDesktop2 frame.XModel frame.XController
lang.Locale lang.XComponent lang.XMultiComponentFactory lang.XMultiServiceFactory lang.XServiceInfo lang.IllegalArgumentException
uno.XComponentContext uno.XInterface uno.RuntimeException uno.Exception uno.XWeak uno.XAdapter uno.XReference uno.XAggregation lang.XTypeProvider
text.XTextDocument text.XTextViewCursorSupplier text.XTextViewCursor text.XText text.XTextContent text.XTextRange
text.XTextCursor text.XParagraphCursor text.ControlCharacter text.XDocumentIndex text.XDocumentIndexesSupplier
text.XTextFieldsSupplier text.XDependentTextField text.XTextEmbeddedObjectsSupplier text.TextContentAnchorType
text.SetVariableType text.ReferenceFieldSource text.ReferenceFieldPart text.WrapTextMode text.XTextTable text.XTextTablesSupplier
view.XSelectionSupplier
style.XStyleFamiliesSupplier style.XStyle style.NumberingType
util.XRefreshable util.XReplaceable util.XReplaceDescriptor util.XModifiable
linguistic2.XLinguServiceManager2 linguistic2.XSpellChecker1 linguistic2.XSpellAlternatives
chart.XChartDocument chart.XChartDataArray chart.XDiagram
table.XTableChartsSupplier table.XTableCharts table.XTableChart table.CellRangeAddress table.CellAddress table.XCellRange table.XCell table.CellContentType
sheet.XSpreadsheetDocument sheet.XSpreadsheets sheet.XSpreadsheet sheet.XSpreadsheetView sheet.XDataPilotTablesSupplier
sheet.XDataPilotTables sheet.XDataPilotDescriptor sheet.XCellRangeAddressable sheet.XSheetCellRange sheet.XSheetCellCursor
sheet.XUsedAreaCursor sheet.DataPilotFieldOrientation sheet.GeneralFunction sheet.ValidationAlertStyle
drawing.XDrawPagesSupplier drawing.XDrawPages drawing.XDrawPage drawing.XShape drawing.XShapes drawing.XDrawView
drawing.FillStyle drawing.LineStyle
embed.XEmbeddedObject embed.EmbedStates chart2.XChartDocument chart2.XChartTypeContainer chart2.XCoordinateSystemContainer chart2.XDataSeriesContainer
awt.Size awt.Point awt.XCallback awt.XRequestCallback
animations.XAnimationNodeSupplier animations.XAnimationNode animations.XTimeContainer animations.XAnimateSet
animations.XTransitionFilter animations.Timing animations.AnimationFill animations.TransitionType animations.TransitionSubType
presentation.EffectNodeType presentation.EffectPresetClass
lang.XSingleServiceFactory script.XInvocation script.XTypeConverter script.CannotConvertException
reflection.theCoreReflection reflection.XIdlReflection reflection.XIdlClass reflection.XIdlField2
document.XUndoManagerSupplier document.XUndoManager document.XUndoAction
reflection.InvocationTargetException uno.DeploymentException
"
list=$(for t in $types; do printf 'com.sun.star.%s;' "$t"; done)
rm -rf "$here/include"
mkdir -p "$here/include"
cp -r "$sdk/usr/include/libreoffice/." "$here/include/"
rm -rf "$here/include/LibreOfficeKit"
LD_LIBRARY_PATH="$program:$sdk/usr/lib/libreoffice/sdk/lib" "$sdk/usr/lib/libreoffice/sdk/bin/cppumaker" \
  -O "$here/include" -T "$list" "$program/types.rdb" "$program/types/offapi.rdb"
