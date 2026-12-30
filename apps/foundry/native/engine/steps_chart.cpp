// Charts, in all three apps.
//   chart.get            -> type, the cells shown (a sheet's) or "", then the
//                           table: a line a row, tabs between, headings first
//   chart.set type range table
//                        type: Column, Bar, Line, Area, Pie or Scatter; range:
//                        a sheet's cells ("A1:C4") or ""; table: as chart.get
//                        gave it, lines joined by "\n", or ""
//   chart.theme a… o…    every slide's chart: a series (a pie's slice) in one
//                        of the colours o gets the accent a (six) at the same
//                        place; -> "slide shape series point was is" each
//   chart.paint line…    "slide shape series point colour" given back
#include "uno.h"

#include <com/sun/star/chart/XChartDataArray.hpp>
#include <com/sun/star/chart/XChartDocument.hpp>
#include <com/sun/star/chart/XDiagram.hpp>
#include <com/sun/star/chart2/XChartDocument.hpp>
#include <com/sun/star/chart2/XChartTypeContainer.hpp>
#include <com/sun/star/chart2/XCoordinateSystemContainer.hpp>
#include <com/sun/star/chart2/XDataSeriesContainer.hpp>
#include <com/sun/star/document/XEmbeddedObjectSupplier.hpp>
#include <com/sun/star/document/XEmbeddedObjectSupplier2.hpp>
#include <com/sun/star/lang/XComponent.hpp>
#include <com/sun/star/drawing/XDrawPage.hpp>
#include <com/sun/star/drawing/XDrawPages.hpp>
#include <com/sun/star/drawing/XDrawPagesSupplier.hpp>
#include <com/sun/star/drawing/XDrawView.hpp>
#include <com/sun/star/embed/XEmbeddedObject.hpp>
#include <com/sun/star/embed/EmbedStates.hpp>
#include <com/sun/star/sheet/XSpreadsheet.hpp>
#include <com/sun/star/sheet/XSpreadsheetView.hpp>
#include <com/sun/star/table/CellRangeAddress.hpp>
#include <com/sun/star/table/XCellRange.hpp>
#include <com/sun/star/sheet/XCellRangeAddressable.hpp>
#include <com/sun/star/table/XTableChart.hpp>
#include <com/sun/star/table/XTableCharts.hpp>
#include <com/sun/star/table/XTableChartsSupplier.hpp>
#include <com/sun/star/text/XTextEmbeddedObjectsSupplier.hpp>
#include <com/sun/star/util/XModifiable.hpp>
#include <com/sun/star/view/XSelectionSupplier.hpp>

#include <cfloat>
#include <cmath>
#include <cstdio>

namespace foundry {
namespace {

using css::chart::XChartDocument;

Reference<css::sheet::XSpreadsheet> activeSheet(Call& c) {
  Reference<css::sheet::XSpreadsheetView> view(c.doc->getCurrentController(), UNO_QUERY_THROW);
  return view->getActiveSheet();
}

/// A pie tells its slices apart by colour; every other type tells the series
/// apart, and a chart that was a pie would go on colouring by point, both by
/// that setting and by the colour it gave each point ([wasPie] clears those).
void varyColours(const Reference<XChartDocument>& chart, bool byPoint, bool wasPie) {
  Reference<css::chart2::XChartDocument> two(chart, UNO_QUERY);
  if (!two.is()) return;
  Reference<css::chart2::XCoordinateSystemContainer> systems(two->getFirstDiagram(), UNO_QUERY_THROW);
  for (const auto& system : systems->getCoordinateSystems()) {
    Reference<css::chart2::XChartTypeContainer> types(system, UNO_QUERY_THROW);
    for (const auto& type : types->getChartTypes()) {
      Reference<css::chart2::XDataSeriesContainer> all(type, UNO_QUERY_THROW);
      for (const auto& series : all->getDataSeries()) {
        Reference<css::beans::XPropertySet> look(series, UNO_QUERY_THROW);
        set(look, "VaryColorsByPoint", byPoint);
        if (wasPie && !byPoint) series->resetAllDataPoints();
      }
    }
  }
}

/// A text or slide document keeps a picture of each chart and paints that:
/// it is made anew after a change.
void redraw(const Reference<css::uno::XComponentContext>& context, const Reference<XChartDocument>& chart,
            const Reference<css::uno::XInterface>& holder) {
  Reference<css::util::XModifiable> m(chart, UNO_QUERY);
  if (m.is()) m->setModified(true);
  // Text keeps its own drawing of the chart, and makes it anew only when the
  // object has been opened and shut.
  Reference<css::document::XEmbeddedObjectSupplier2> e(holder, UNO_QUERY);
  if (!e.is()) return;
  Reference<css::embed::XEmbeddedObject> object = e->getExtendedControlOverEmbeddedObject();
  if (!object.is()) return;
  onLibreOffice(context, [object] {
    try {
      object->changeState(css::embed::EmbedStates::UI_ACTIVE);
      object->changeState(css::embed::EmbedStates::RUNNING);
    } catch (const css::uno::Exception&) {  // the saved file is right either way
    }
  });
}

Reference<XChartDocument> ofObject(const Reference<css::uno::XInterface>& object) {
  Reference<css::document::XEmbeddedObjectSupplier2> e(object, UNO_QUERY);
  if (e.is()) return Reference<XChartDocument>(e->getEmbeddedObject(), UNO_QUERY);
  // A sheet's charts offer only the older one.
  Reference<css::document::XEmbeddedObjectSupplier> older(object, UNO_QUERY);
  if (!older.is()) return {};
  return Reference<XChartDocument>(older->getEmbeddedObject(), UNO_QUERY);
}

Reference<css::table::XTableCharts> sheetCharts(Call& c) {
  Reference<css::table::XTableChartsSupplier> supplier(activeSheet(c), UNO_QUERY_THROW);
  return supplier->getCharts();
}

/// The chart picked, or else the last one in view; in a text, [holder] is the
/// object on the page that shows it.
Reference<XChartDocument> theChart(Call& c, Reference<css::uno::XInterface>* holder = nullptr) {
  Reference<XChartDocument> found;
  if (c.isText()) {
    Reference<css::view::XSelectionSupplier> sel(c.doc->getCurrentController(), UNO_QUERY_THROW);
    Reference<css::uno::XInterface> picked(sel->getSelection(), UNO_QUERY);
    found = ofObject(picked);
    if (found.is()) {
      if (holder) *holder = picked;
      return found;
    }
    Reference<css::text::XTextEmbeddedObjectsSupplier> supplier(c.doc, UNO_QUERY_THROW);
    Reference<css::container::XIndexAccess> all(supplier->getEmbeddedObjects(), UNO_QUERY_THROW);
    for (sal_Int32 i = 0; i < all->getCount(); ++i) {
      Reference<XChartDocument> chart = ofObject(at<css::uno::XInterface>(all, i));
      if (!chart.is()) continue;
      found = chart;
      if (holder) *holder = at<css::uno::XInterface>(all, i);
    }
  } else if (c.isSheet()) {
    Reference<css::container::XIndexAccess> all(sheetCharts(c), UNO_QUERY_THROW);
    if (all->getCount() > 0) found = ofObject(at<css::uno::XInterface>(all, all->getCount() - 1));
  } else {
    Reference<css::drawing::XDrawView> view(c.doc->getCurrentController(), UNO_QUERY_THROW);
    Reference<css::container::XIndexAccess> page(view->getCurrentPage(), UNO_QUERY_THROW);
    for (sal_Int32 i = 0; i < page->getCount(); ++i) {
      Reference<css::beans::XPropertySet> shape = at<css::beans::XPropertySet>(page, i);
      Reference<css::lang::XServiceInfo> info(shape, UNO_QUERY);
      if (!info.is() || !info->supportsService(u("com.sun.star.drawing.OLE2Shape"))) continue;
      Reference<XChartDocument> chart(get<Reference<css::frame::XModel>>(shape, "Model"), UNO_QUERY);
      if (chart.is()) found = chart;
    }
  }
  if (!found.is()) fail("there is no chart here");
  return found;
}

std::string columnName(int n) {
  std::string out;
  do {
    out.insert(out.begin(), static_cast<char>('A' + n % 26));
    n = n / 26 - 1;
  } while (n >= 0);
  return out;
}

const struct {
  const char* name;
  const char* service;
} kTypes[] = {
    {"Column", "com.sun.star.chart.BarDiagram"}, {"Bar", "com.sun.star.chart.BarDiagram"},
    {"Line", "com.sun.star.chart.LineDiagram"},  {"Area", "com.sun.star.chart.AreaDiagram"},
    {"Pie", "com.sun.star.chart.PieDiagram"},    {"Scatter", "com.sun.star.chart.XYDiagram"},
};

std::vector<std::string> cut(const std::string& text, char by) {
  std::vector<std::string> out{""};
  for (char ch : text) {
    if (ch == by)
      out.emplace_back();
    else
      out.back() += ch;
  }
  return out;
}

std::string number(double v) {
  if (v == -DBL_MAX || std::isnan(v)) return "";
  char b[32];
  snprintf(b, sizeof b, "%.10g", v);
  return b;
}

void chartGet(Call& c) {
  Reference<XChartDocument> chart = theChart(c);
  Reference<css::chart::XDiagram> diagram = chart->getDiagram();
  std::string service = s(diagram->getDiagramType()), type = "Other";
  for (const auto& t : kTypes)
    if (service == t.service) {
      type = t.name;
      break;
    }
  if (type == "Column" && get<bool>(diagram, "Vertical")) type = "Bar";
  c.out.push_back(type);
  std::string range;
  if (c.isSheet()) {
    Reference<css::container::XIndexAccess> all(sheetCharts(c), UNO_QUERY_THROW);
    Sequence<css::table::CellRangeAddress> r = at<css::table::XTableChart>(all, all->getCount() - 1)->getRanges();
    if (r.getLength() > 0)
      range = columnName(r[0].StartColumn) + std::to_string(r[0].StartRow + 1) + ":" + columnName(r[0].EndColumn) +
              std::to_string(r[0].EndRow + 1);
  }
  c.out.push_back(range);
  Reference<css::chart::XChartDataArray> data(chart->getData(), UNO_QUERY_THROW);
  Sequence<OUString> rows = data->getRowDescriptions(), columns = data->getColumnDescriptions();
  Sequence<Sequence<double>> values = data->getData();
  std::string line;
  for (const OUString& h : columns) line += "\t" + s(h);
  c.out.push_back(line);
  for (sal_Int32 i = 0; i < values.getLength(); ++i) {
    line = i < rows.getLength() ? s(rows[i]) : "";
    for (double v : values[i]) line += "\t" + number(v);
    c.out.push_back(line);
  }
}

/// All of a chart that chart.set can change.
struct Look {
  OUString type;
  bool vertical = false;
  Sequence<OUString> rows, columns;
  Sequence<Sequence<double>> values;
  Sequence<css::table::CellRangeAddress> ranges;
};

void showType(const Reference<XChartDocument>& chart, const OUString& type) {
  if (chart->getDiagram()->getDiagramType() == type) return;
  Reference<css::lang::XMultiServiceFactory> f(chart, UNO_QUERY_THROW);
  chart->setDiagram(Reference<css::chart::XDiagram>(f->createInstance(type), UNO_QUERY_THROW));
}

Look lookOf(const Reference<XChartDocument>& chart, const Reference<css::table::XTableChart>& cells) {
  Look l;
  l.type = chart->getDiagram()->getDiagramType();
  if (l.type == u("com.sun.star.chart.BarDiagram")) l.vertical = get<bool>(chart->getDiagram(), "Vertical");
  if (cells.is()) {
    l.ranges = cells->getRanges();
  } else {
    Reference<css::chart::XChartDataArray> data(chart->getData(), UNO_QUERY_THROW);
    l.rows = data->getRowDescriptions();
    l.columns = data->getColumnDescriptions();
    l.values = data->getData();
  }
  return l;
}

void restore(const Reference<css::uno::XComponentContext>& context, const Reference<XChartDocument>& chart, const Reference<css::table::XTableChart>& cells,
             const Reference<css::uno::XInterface>& holder, const Look& l) {
  if (cells.is()) {
    cells->setRanges(l.ranges);
  } else {
    Reference<css::chart::XChartDataArray> data(chart->getData(), UNO_QUERY_THROW);
    data->setData(l.values);
    data->setRowDescriptions(l.rows);
    data->setColumnDescriptions(l.columns);
  }
  const OUString pie = u("com.sun.star.chart.PieDiagram");
  const bool wasPie = chart->getDiagram()->getDiagramType() == pie;
  showType(chart, l.type);
  varyColours(chart, l.type == pie, wasPie);
  if (l.type == u("com.sun.star.chart.BarDiagram")) set(chart->getDiagram(), "Vertical", l.vertical);
  redraw(context, chart, holder);
}

void chartSet(Call& c) {
  Reference<css::uno::XInterface> holder;
  Reference<XChartDocument> chart = theChart(c, &holder);
  Reference<css::table::XTableChart> cells;
  if (c.isSheet()) {
    Reference<css::container::XIndexAccess> all(sheetCharts(c), UNO_QUERY_THROW);
    cells = at<css::table::XTableChart>(all, all->getCount() - 1);
  }
  const Look before = lookOf(chart, cells);
  const std::string type = c.arg(0), range = c.arg(1), table = c.arg(2);
  if (!range.empty() && c.isSheet()) {
    Reference<css::table::XCellRange> sheet(activeSheet(c), UNO_QUERY_THROW);
    Reference<css::sheet::XCellRangeAddressable> cells(sheet->getCellRangeByName(u(range)), UNO_QUERY_THROW);
    Reference<css::container::XIndexAccess> all(sheetCharts(c), UNO_QUERY_THROW);
    css::table::CellRangeAddress shown = cells->getRangeAddress();
    at<css::table::XTableChart>(all, all->getCount() - 1)->setRanges(Sequence<css::table::CellRangeAddress>(&shown, 1));
  }
  if (!table.empty()) {
    std::vector<std::string> lines = cut(table, '\n');
    while (!lines.empty() && lines.back().empty()) lines.pop_back();
    if (lines.size() < 2) fail("a chart needs a row and a column of numbers");
    std::vector<std::string> head = cut(lines[0], '\t');
    if (head.size() < 2) fail("a chart needs a row and a column of numbers");
    sal_Int32 wide = head.size() - 1, high = lines.size() - 1;
    Sequence<OUString> columns(wide), rows(high);
    Sequence<Sequence<double>> values(high);
    for (sal_Int32 j = 0; j < wide; ++j) columns.getArray()[j] = u(head[j + 1]);
    for (sal_Int32 i = 0; i < high; ++i) {
      std::vector<std::string> parts = cut(lines[i + 1], '\t');
      rows.getArray()[i] = u(parts[0]);
      Sequence<double> row(wide);
      for (sal_Int32 j = 0; j < wide; ++j) {
        std::string v = j + 1 < static_cast<sal_Int32>(parts.size()) ? parts[j + 1] : "";
        char* end = nullptr;
        double n = strtod(v.c_str(), &end);
        if (!v.empty() && *end) fail("a chart's cells hold numbers only");
        row.getArray()[j] = v.empty() ? -DBL_MAX : n;
      }
      values.getArray()[i] = row;
    }
    Reference<css::chart::XChartDataArray> data(chart->getData(), UNO_QUERY_THROW);
    data->setData(values);
    data->setRowDescriptions(rows);
    data->setColumnDescriptions(columns);
  }
  for (const auto& t : kTypes) {
    if (type != t.name) continue;
    if (s(chart->getDiagram()->getDiagramType()) != t.service) {
      Reference<css::lang::XMultiServiceFactory> f(chart, UNO_QUERY_THROW);
      const bool wasPie = chart->getDiagram()->getDiagramType() == u("com.sun.star.chart.PieDiagram");
      chart->setDiagram(Reference<css::chart::XDiagram>(f->createInstance(u(t.service)), UNO_QUERY_THROW));
      varyColours(chart, type == "Pie", wasPie);
    }
    if (type == "Column" || type == "Bar") set(chart->getDiagram(), "Vertical", type == "Bar");
    break;
  }
  redraw(c.context, chart, holder);
  const Look after = lookOf(chart, cells);
  remember(
      c, "Change chart",
      [context = c.context, chart, cells, holder, before] { restore(context, chart, cells, holder, before); },
      [context = c.context, chart, cells, holder, after] { restore(context, chart, cells, holder, after); });
}

/// The chart in shape [shape] of slide [slide], or nothing.
Reference<XChartDocument> chartAt(Call& c, sal_Int32 slide, sal_Int32 shape) {
  Reference<css::drawing::XDrawPagesSupplier> doc(c.doc, UNO_QUERY_THROW);
  Reference<css::container::XIndexAccess> page(doc->getDrawPages()->getByIndex(slide), UNO_QUERY_THROW);
  if (shape >= page->getCount()) return {};
  Reference<css::beans::XPropertySet> look = at<css::beans::XPropertySet>(page, shape);
  Reference<css::lang::XServiceInfo> info(look, UNO_QUERY);
  if (!info.is() || !info->supportsService(u("com.sun.star.drawing.OLE2Shape"))) return {};
  return Reference<XChartDocument>(get<Reference<css::frame::XModel>>(look, "Model"), UNO_QUERY);
}

std::vector<Reference<css::chart2::XDataSeries>> seriesOf(const Reference<XChartDocument>& chart) {
  std::vector<Reference<css::chart2::XDataSeries>> out;
  Reference<css::chart2::XChartDocument> two(chart, UNO_QUERY);
  if (!two.is()) return out;
  Reference<css::chart2::XCoordinateSystemContainer> systems(two->getFirstDiagram(), UNO_QUERY_THROW);
  for (const auto& system : systems->getCoordinateSystems()) {
    Reference<css::chart2::XChartTypeContainer> types(system, UNO_QUERY_THROW);
    for (const auto& type : types->getChartTypes()) {
      Reference<css::chart2::XDataSeriesContainer> all(type, UNO_QUERY_THROW);
      for (const auto& series : all->getDataSeries()) out.push_back(series);
    }
  }
  return out;
}

void chartTheme(Call& c) {
  if (c.a.size() < 6) fail("a theme needs six accents");
  std::vector<sal_Int32> colours;
  for (const std::string& a : c.a) colours.push_back(sal_Int32(strtoul(a.c_str(), nullptr, 16)));
  Reference<css::drawing::XDrawPagesSupplier> doc(c.doc, UNO_QUERY_THROW);
  Reference<css::container::XIndexAccess> pages(doc->getDrawPages(), UNO_QUERY_THROW);
  for (sal_Int32 slide = 0; slide < pages->getCount(); ++slide) {
    Reference<css::container::XIndexAccess> page(pages->getByIndex(slide), UNO_QUERY_THROW);
    for (sal_Int32 shape = 0; shape < page->getCount(); ++shape) {
      Reference<XChartDocument> chart = chartAt(c, slide, shape);
      if (!chart.is()) continue;
      Reference<css::chart::XChartDataArray> data(chart->getData(), UNO_QUERY_THROW);
      const sal_Int32 rows = data->getData().getLength();
      bool changed = false;
      sal_Int32 n = 0;
      for (const auto& series : seriesOf(chart)) {
        Reference<css::beans::XPropertySet> whole(series, UNO_QUERY_THROW);
        const bool slices = get<bool>(whole, "VaryColorsByPoint");
        for (sal_Int32 point = slices ? 0 : -1; point < (slices ? rows : 0); ++point) {
          Reference<css::beans::XPropertySet> look = point < 0 ? whole : series->getDataPointByIndex(point);
          const sal_Int32 was = get<sal_Int32>(look, "Color");
          for (size_t k = 6; k < colours.size(); ++k) {
            if (colours[k] != was) continue;
            const sal_Int32 is = colours[(k - 6) % 6];
            if (is != was) {
              set(look, "Color", is);
              char line[96];
              snprintf(line, sizeof line, "%d %d %d %d %d %d", slide, shape, n, point, was, is);
              c.out.push_back(line);
              changed = true;
            }
            break;
          }
        }
        ++n;
      }
      if (changed) redraw(c.context, chart, {});
    }
  }
}

void chartPaint(Call& c) {
  for (const std::string& line : c.a) {
    int slide, shape, n, point, colour;
    if (sscanf(line.c_str(), "%d %d %d %d %d", &slide, &shape, &n, &point, &colour) != 5) continue;
    Reference<XChartDocument> chart = chartAt(c, slide, shape);
    if (!chart.is()) continue;
    auto all = seriesOf(chart);
    if (n >= static_cast<int>(all.size())) continue;
    Reference<css::beans::XPropertySet> look =
        point < 0 ? Reference<css::beans::XPropertySet>(all[n], UNO_QUERY_THROW) : all[n]->getDataPointByIndex(point);
    set(look, "Color", sal_Int32(colour));
    redraw(c.context, chart, {});
  }
}

}  // namespace

bool chartStep(const std::string& name, Call& c) {
  if (name == "chart.get")
    chartGet(c);
  else if (name == "chart.set")
    chartSet(c);
  else if (name == "chart.theme")
    chartTheme(c);
  else if (name == "chart.paint")
    chartPaint(c);
  else
    return false;
  return true;
}

}  // namespace foundry
