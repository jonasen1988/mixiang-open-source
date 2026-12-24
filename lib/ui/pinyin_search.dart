import '../vault/vault.dart';

bool matchesPinyin(String text, String query) {
  final needle = query.trim().toLowerCase();
  return needle.isEmpty ||
      text.toLowerCase().contains(needle) ||
      vaultSearchTerms(text).any((s) => s.contains(needle));
}

/// The cache is scoped to the unlocked view. No credential fields are indexed.
class LibrarySearch {
  final _terms = <String, List<String>>{};
  bool matches(String value, String query) {
    if (query.isEmpty || value.toLowerCase().contains(query)) return true;
    if (!RegExp('[a-z]').hasMatch(query)) return false;
    return (_terms[value] ??= vaultSearchTerms(
      value,
    )).any((s) => s.contains(query));
  }

  void clear() => _terms.clear();
}
