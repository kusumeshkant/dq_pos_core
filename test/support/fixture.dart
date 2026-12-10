// Shared helpers for running fixtures/tax_cases.json (no dart:io here, so the
// same code runs in VM and browser tests).
import 'package:dq_pos_core/tax_engine.dart';

/// The fixture file, decoded.
typedef Fixture = Map<String, Object?>;

List<Map<String, Object?>> casesOf(Fixture f) => (f['cases'] as List).cast<Map<String, Object?>>();

Map<String, Object?> rulesOf(Fixture f) => (f['rules'] as Map).cast<String, Object?>();

/// The case input with each line's rule code swapped for the rule object, as
/// a caller (and the JS test's `hydrate`) does.
Map<String, Object?> hydrate(Fixture f, Map<String, Object?> c) {
  final rules = rulesOf(f);
  final input = Map<String, Object?>.of(c['input'] as Map<String, Object?>);
  input['lines'] = [
    for (final l in (input['lines'] as List).cast<Map<String, Object?>>())
      {...l, 'rule': l['rule'] == null ? null : rules[l['rule']]},
  ];
  return input;
}

/// What the engine does with case [c]: `{'output': …}` or `{'error': code}`.
Map<String, Object?> runCase(Fixture f, Map<String, Object?> c) {
  try {
    return {'output': computeBillJson(hydrate(f, c))};
  } on TaxEngineError catch (e) {
    return {'error': e.code};
  }
}

/// What case [c] expects, in the same shape as [runCase].
Map<String, Object?> expectedOf(Map<String, Object?> c) =>
    c['expectedError'] != null ? {'error': c['expectedError']} : {'output': c['expected']};

/// Deep equality of decoded JSON values (maps compare without key order;
/// numbers by value, so 5 == 5.0 as in JS).
bool jsonEquals(Object? a, Object? b) {
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final k in a.keys) {
      if (!b.containsKey(k) || !jsonEquals(a[k], b[k])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!jsonEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
