// Sheets.
//   pivot.fields         -> the block's address, then its headings
//   pivot.make row column value function
//                        columns by number from 0 (column -1: none); function:
//                        Sum, Count, Average, Max or Min; on a new sheet
#include "uno.h"

#include <com/sun/star/sheet/DataPilotFieldOrientation.hpp>
#include <com/sun/star/sheet/GeneralFunction.hpp>
#include <com/sun/star/sheet/ValidationAlertStyle.hpp>
#include <com/sun/star/sheet/XCellRangeAddressable.hpp>
#include <com/sun/star/sheet/XDataPilotDescriptor.hpp>
#include <com/sun/star/sheet/XDataPilotTables.hpp>
#include <com/sun/star/sheet/XDataPilotTablesSupplier.hpp>
#include <com/sun/star/sheet/XSheetCellCursor.hpp>
#include <com/sun/star/sheet/XSheetCellRange.hpp>
#include <com/sun/star/sheet/XSpreadsheet.hpp>
#include <com/sun/star/sheet/XSpreadsheetDocument.hpp>
#include <com/sun/star/sheet/XSpreadsheetView.hpp>
#include <com/sun/star/sheet/XSpreadsheets.hpp>
#include <com/sun/star/table/CellAddress.hpp>
#include <com/sun/star/table/XCell.hpp>
#include <com/sun/star/table/XCellRange.hpp>
#include <com/sun/star/text/XTextRange.hpp>
#include <com/sun/star/view/XSelectionSupplier.hpp>

namespace foundry {
namespace {

std::string columnName(int n) {
  std::string out;
  do {
    out.insert(out.begin(), static_cast<char>('A' + n % 26));
    n = n / 26 - 1;
  } while (n >= 0);
  return out;
}

/// The selection, or the block of data round a single selected cell.
Reference<css::table::XCellRange> block(Call& c) {
  Reference<css::view::XSelectionSupplier> sel(c.doc->getCurrentController(), UNO_QUERY_THROW);
  Reference<css::table::XCellRange> picked(sel->getSelection(), UNO_QUERY);
  Reference<css::sheet::XCellRangeAddressable> where(picked, UNO_QUERY);
  if (!where.is()) fail("select one block of cells first");
  css::table::CellRangeAddress r = where->getRangeAddress();
  if (r.StartColumn == r.EndColumn && r.StartRow == r.EndRow) {
    Reference<css::sheet::XSpreadsheetView> view(c.doc->getCurrentController(), UNO_QUERY_THROW);
    Reference<css::sheet::XSheetCellRange> cell(picked, UNO_QUERY_THROW);
    Reference<css::sheet::XSheetCellCursor> cursor = view->getActiveSheet()->createCursorByRange(cell);
    cursor->collapseToCurrentRegion();
    picked.set(cursor, UNO_QUERY_THROW);
  }
  return picked;
}

void fields(Call& c) {
  Reference<css::table::XCellRange> b = block(c);
  css::table::CellRangeAddress r = Reference<css::sheet::XCellRangeAddressable>(b, UNO_QUERY_THROW)->getRangeAddress();
  c.out.push_back(columnName(r.StartColumn) + std::to_string(r.StartRow + 1) + ":" + columnName(r.EndColumn) +
                  std::to_string(r.EndRow + 1));
  for (sal_Int32 i = 0; i <= r.EndColumn - r.StartColumn; ++i) {
    Reference<css::text::XTextRange> text(b->getCellByPosition(i, 0), UNO_QUERY_THROW);
    c.out.push_back(s(text->getString()));
  }
}

void pivot(Call& c) {
  using css::sheet::DataPilotFieldOrientation_COLUMN;
  using css::sheet::DataPilotFieldOrientation_DATA;
  using css::sheet::DataPilotFieldOrientation_ROW;
  Reference<css::table::XCellRange> b = block(c);
  css::table::CellRangeAddress source = Reference<css::sheet::XCellRangeAddressable>(b, UNO_QUERY_THROW)->getRangeAddress();
  int wide = source.EndColumn - source.StartColumn + 1;
  int row = c.num(0), column = c.num(1), value = c.num(2);
  if (source.EndRow == source.StartRow || row < 0 || row >= wide || column >= wide || value < 0 || value >= wide)
    fail("a pivot table needs headings, data and a column for each of its parts");
  if (row == value || column == row || column == value) fail("each part of a pivot table takes a column of its own");

  Reference<css::sheet::XSpreadsheetDocument> book(c.doc, UNO_QUERY_THROW);
  Reference<css::sheet::XSpreadsheets> sheets = book->getSheets();
  int n = 1;
  while (sheets->hasByName(u("Pivot" + std::to_string(n)))) ++n;
  std::string name = "Pivot" + std::to_string(n);
  Reference<css::container::XIndexAccess> byIndex(sheets, UNO_QUERY_THROW);
  sheets->insertNewByName(u(name), static_cast<sal_Int16>(byIndex->getCount()));
  Reference<css::sheet::XSpreadsheet> target(sheets->getByName(u(name)), UNO_QUERY_THROW);

  Reference<css::sheet::XDataPilotTables> tables =
      Reference<css::sheet::XDataPilotTablesSupplier>(target, UNO_QUERY_THROW)->getDataPilotTables();
  Reference<css::sheet::XDataPilotDescriptor> d = tables->createDataPilotDescriptor();
  d->setSourceRange(source);
  Reference<css::container::XIndexAccess> f = d->getDataPilotFields();
  set(at<css::uno::XInterface>(f, row), "Orientation", DataPilotFieldOrientation_ROW);
  if (column >= 0) set(at<css::uno::XInterface>(f, column), "Orientation", DataPilotFieldOrientation_COLUMN);
  set(at<css::uno::XInterface>(f, value), "Orientation", DataPilotFieldOrientation_DATA);
  const std::string how = c.arg(3);
  css::sheet::GeneralFunction fn = how == "Count"     ? css::sheet::GeneralFunction_COUNT
                                   : how == "Average" ? css::sheet::GeneralFunction_AVERAGE
                                   : how == "Max"     ? css::sheet::GeneralFunction_MAX
                                   : how == "Min"     ? css::sheet::GeneralFunction_MIN
                                                      : css::sheet::GeneralFunction_SUM;
  set(at<css::uno::XInterface>(f, value), "Function", fn);
  Reference<css::sheet::XCellRangeAddressable> page(target, UNO_QUERY_THROW);
  css::table::CellAddress where(page->getRangeAddress().Sheet, 0, 2);
  tables->insertNewByName(u(name), where, d);
  Reference<css::sheet::XSpreadsheetView>(c.doc->getCurrentController(), UNO_QUERY_THROW)->setActiveSheet(target);
  c.out.push_back(name);
}

/// The entry rule of the cell the cursor is on, as its box would say it:
/// style, title, words, then where the cell is (sheet, column, row) and what it
/// holds. Nothing if the cell has no rule that refuses.
void box(Call& c) {
  if (!c.isSheet()) return;
  Reference<css::view::XSelectionSupplier> sel(c.doc->getCurrentController(), UNO_QUERY_THROW);
  Reference<css::table::XCellRange> picked(sel->getSelection(), UNO_QUERY);
  if (!picked.is()) return;
  auto rule = get<Reference<css::beans::XPropertySet>>(picked->getCellByPosition(0, 0), "Validation");
  if (!rule.is() || !get<bool>(rule, "ShowErrorMessage")) return;
  auto style = get<css::sheet::ValidationAlertStyle>(rule, "ErrorAlertStyle");
  if (style == css::sheet::ValidationAlertStyle_MACRO) return;
  c.out.push_back(style == css::sheet::ValidationAlertStyle_STOP      ? "stop"
                  : style == css::sheet::ValidationAlertStyle_WARNING ? "warning"
                                                                      : "information");
  c.out.push_back(s(get<OUString>(rule, "ErrorTitle")));
  c.out.push_back(s(get<OUString>(rule, "ErrorMessage")));
  Reference<css::table::XCell> cell = picked->getCellByPosition(0, 0);
  Reference<css::sheet::XCellRangeAddressable> where(picked, UNO_QUERY_THROW);
  css::table::CellRangeAddress at = where->getRangeAddress();
  c.out.push_back(std::to_string(at.Sheet));
  c.out.push_back(std::to_string(at.StartColumn));
  c.out.push_back(std::to_string(at.StartRow));
  c.out.push_back(s(cell->getFormula()));
}

/// What the cell at sheet, column, row holds.
void cellHolds(Call& c) {
  Reference<css::sheet::XSpreadsheetDocument> doc(c.doc, UNO_QUERY_THROW);
  Reference<css::container::XIndexAccess> sheets(doc->getSheets(), UNO_QUERY_THROW);
  Reference<css::table::XCellRange> sheet = at<css::table::XCellRange>(sheets, c.num(0));
  c.out.push_back(s(sheet->getCellByPosition(c.num(1), c.num(2))->getFormula()));
}

}  // namespace

bool sheetStep(const std::string& name, Call& c) {
  if (name == "box")
    box(c);
  else if (name == "box.cell")
    cellHolds(c);
  else if (name == "pivot.fields")
    fields(c);
  else if (name == "pivot.make")
    pivot(c);
  else
    return false;
  return true;
}

}  // namespace foundry
