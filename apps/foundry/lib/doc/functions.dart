// The functions offered while a formula is typed: the ones people use, with
// their arguments as LibreOffice takes them (";" or ",").
const functions = <(String, String)>[
  ('ABS', '(number)'), ('AND', '(logical1; …)'), ('AVERAGE', '(number1; …)'), ('AVERAGEIF', '(range; criteria; average_range)'),
  ('AVERAGEIFS', '(average_range; range1; criteria1; …)'), ('CEILING', '(number; significance)'), ('CHAR', '(number)'),
  ('CHOOSE', '(index; value1; …)'), ('CLEAN', '(text)'), ('CODE', '(text)'), ('COLUMN', '(reference)'), ('COLUMNS', '(array)'),
  ('CONCAT', '(text1; …)'), ('CONCATENATE', '(text1; …)'), ('COUNT', '(value1; …)'), ('COUNTA', '(value1; …)'),
  ('COUNTBLANK', '(range)'), ('COUNTIF', '(range; criteria)'), ('COUNTIFS', '(range1; criteria1; …)'), ('DATE', '(year; month; day)'),
  ('DATEDIF', '(start; end; interval)'), ('DATEVALUE', '(text)'), ('DAY', '(date)'), ('DAYS', '(end; start)'),
  ('EDATE', '(start; months)'), ('EOMONTH', '(start; months)'), ('EXACT', '(text1; text2)'), ('EXP', '(number)'),
  ('FILTER', '(array; include; if_empty)'), ('FIND', '(find_text; text; start)'), ('FLOOR', '(number; significance)'),
  ('FV', '(rate; periods; payment; pv; type)'), ('HLOOKUP', '(value; table; row; sorted)'), ('HOUR', '(time)'),
  ('HYPERLINK', '(url; text)'), ('IF', '(test; then; otherwise)'), ('IFERROR', '(value; if_error)'), ('IFNA', '(value; if_na)'),
  ('IFS', '(test1; value1; …)'), ('INDEX', '(reference; row; column)'), ('INDIRECT', '(reference)'), ('INT', '(number)'),
  ('IRR', '(values; guess)'), ('ISBLANK', '(value)'), ('ISERROR', '(value)'), ('ISNUMBER', '(value)'), ('ISTEXT', '(value)'),
  ('LARGE', '(range; k)'), ('LEFT', '(text; count)'), ('LEN', '(text)'), ('LN', '(number)'), ('LOG', '(number; base)'),
  ('LOOKUP', '(value; search; result)'), ('LOWER', '(text)'), ('MATCH', '(value; range; type)'), ('MAX', '(number1; …)'),
  ('MAXIFS', '(max_range; range1; criteria1; …)'), ('MEDIAN', '(number1; …)'), ('MID', '(text; start; count)'),
  ('MIN', '(number1; …)'), ('MINIFS', '(min_range; range1; criteria1; …)'), ('MINUTE', '(time)'), ('MOD', '(number; divisor)'),
  ('MODE', '(number1; …)'), ('MONTH', '(date)'), ('NETWORKDAYS', '(start; end; holidays)'), ('NOT', '(logical)'), ('NOW', '()'),
  ('NPV', '(rate; value1; …)'), ('OFFSET', '(reference; rows; columns; height; width)'), ('OR', '(logical1; …)'), ('PI', '()'),
  ('PMT', '(rate; periods; pv; fv; type)'), ('POWER', '(base; exponent)'), ('PRODUCT', '(number1; …)'), ('PROPER', '(text)'),
  ('PV', '(rate; periods; payment; fv; type)'), ('QUARTILE', '(range; quart)'), ('RAND', '()'), ('RANDBETWEEN', '(low; high)'),
  ('RANK', '(value; range; order)'), ('RATE', '(periods; payment; pv; fv; type; guess)'), ('REPLACE', '(text; start; count; new)'),
  ('REPT', '(text; times)'), ('RIGHT', '(text; count)'), ('ROUND', '(number; digits)'), ('ROUNDDOWN', '(number; digits)'),
  ('ROUNDUP', '(number; digits)'), ('ROW', '(reference)'), ('ROWS', '(array)'), ('SEARCH', '(find_text; text; start)'),
  ('SECOND', '(time)'), ('SMALL', '(range; k)'), ('SORT', '(range; column; order)'), ('SQRT', '(number)'), ('STDEV', '(number1; …)'),
  ('SUBSTITUTE', '(text; old; new; which)'), ('SUBTOTAL', '(function; range)'), ('SUM', '(number1; …)'), ('SUMIF', '(range; criteria; sum_range)'),
  ('SUMIFS', '(sum_range; range1; criteria1; …)'), ('SUMPRODUCT', '(array1; …)'), ('TEXT', '(value; format)'), ('TEXTJOIN', '(delimiter; skip_empty; text1; …)'),
  ('TIME', '(hour; minute; second)'), ('TODAY', '()'), ('TRIM', '(text)'), ('TRUNC', '(number; digits)'), ('UNIQUE', '(array)'),
  ('UPPER', '(text)'), ('VALUE', '(text)'), ('VAR', '(number1; …)'), ('VLOOKUP', '(value; table; column; sorted)'),
  ('WEEKDAY', '(date; type)'), ('WEEKNUM', '(date; mode)'), ('WORKDAY', '(start; days; holidays)'), ('XLOOKUP', '(value; search; result; if_missing)'),
  ('YEAR', '(date)'),
];

/// The function name being typed just before [cursor], if any.
(int, String)? _word(String text, int cursor) {
  if (!text.startsWith('=') || cursor < 0 || cursor > text.length) return null;
  final m = RegExp(r'[A-Za-z]+$').firstMatch(text.substring(0, cursor));
  if (m == null) return null;
  // Not inside quotes, and not the tail of a reference such as Sheet1.AB.
  if ('"'.allMatches(text.substring(0, m.start)).length.isOdd) return null;
  if (m.start > 0 && RegExp(r'[0-9$.:]').hasMatch(text[m.start - 1])) return null;
  return (m.start, m[0]!.toUpperCase());
}

List<(String, String)> suggest(String text, int cursor) {
  final w = _word(text, cursor);
  if (w == null) return const [];
  return [for (final f in functions) if (f.$1.startsWith(w.$2)) f].take(8).toList();
}

/// [text] with the word at [cursor] replaced by [name] and "(", and where the
/// cursor goes.
(String, int) complete(String text, int cursor, String name) {
  final w = _word(text, cursor);
  final start = w?.$1 ?? cursor;
  final after = text.substring(cursor);
  final added = after.startsWith('(') ? name : '$name(';
  return ('${text.substring(0, start)}$added$after', start + added.length);
}
