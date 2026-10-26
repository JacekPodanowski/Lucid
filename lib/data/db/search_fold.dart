/// Folds text for search: lower case, and the Polish letters to plain ASCII
/// (ą→a, ć→c, ę→e, ł→l, ń→n, ó→o, ś→s, ź→z, ż→z). The FTS index applies the
/// same folding (see `AppDatabase`), so "lodz" finds "Łódź".
///
/// Every character maps to exactly one character, so an offset in the result
/// is also an offset in the input (apart from the rare characters whose
/// lower case has a different length).
String foldForSearch(String input) =>
    input.toLowerCase().replaceAllMapped(
        _polishLetter, (m) => _polishFold[m[0]!] ?? m[0]!);

final RegExp _polishLetter = RegExp('[ąćęłńóśźż]');

const Map<String, String> _polishFold = {
  'ą': 'a',
  'ć': 'c',
  'ę': 'e',
  'ł': 'l',
  'ń': 'n',
  'ó': 'o',
  'ś': 's',
  'ź': 'z',
  'ż': 'z',
};
