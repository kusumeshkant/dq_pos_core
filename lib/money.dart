/// Money helpers in integer paise (19 §4.2.3).
///
/// A port of de_backend `src/utils/money.js`. Every amount is an integer
/// number of paise. Division and allocation use [BigInt] internally, so no
/// float error can move a paisa, on the Dart VM or on the web (where `int`
/// is a JavaScript number). Results must equal the JS helpers exactly;
/// `fixtures/tax_cases.json` checks that through the tax engine.
library;

/// The largest integer a JavaScript number holds exactly (2^53 − 1). Amounts
/// are limited to this range on every platform, as in the JS backend, so a
/// bill gives the same result in the PWA, on Android and on the server.
const int maxSafeInt = 9007199254740991;

/// Thrown for an invalid amount. [code] is always `INVALID_AMOUNT`.
class MoneyError implements Exception {
  MoneyError(this.message);

  final String message;
  String get code => 'INVALID_AMOUNT';

  @override
  String toString() => 'MoneyError: $message';
}

/// [value] as an `int` if it is a whole number within ±[maxSafeInt]
/// (JavaScript `Number.isSafeInteger`), else null. A whole `double` such as
/// `5.0` counts, as it does in JS.
int? asSafeInt(Object? value) {
  int? v;
  if (value is int) {
    v = value;
  } else if (value is double && value.isFinite && value == value.truncateToDouble()) {
    if (value.abs() > maxSafeInt) return null;
    v = value.toInt();
  }
  if (v == null || v > maxSafeInt || v < -maxSafeInt) return null;
  return v;
}

/// True when [value] is a whole number within ±[maxSafeInt].
bool isSafeInt(Object? value) => asSafeInt(value) != null;

/// [value] as an integer number of paise, or a [MoneyError].
int assertInt(Object? value, [String name = 'amount']) {
  final v = asSafeInt(value);
  if (v == null) {
    throw MoneyError('$name must be an integer number of paise, got $value');
  }
  return v;
}

/// [value] as a non-negative integer number of paise, or a [MoneyError].
int assertNonNegInt(Object? value, [String name = 'amount']) {
  final v = assertInt(value, name);
  if (v < 0) throw MoneyError('$name must not be negative, got $value');
  return v;
}

BigInt _toBig(Object value, String name) => value is BigInt ? value : BigInt.from(assertInt(value, name));

/// Exact integer division, rounded half away from zero ("half-up" for the
/// positive amounts the tax engine deals with). Arguments are `int` or
/// [BigInt]; the result must fit in ±[maxSafeInt].
int divRoundHalfUp(Object numerator, Object denominator) {
  final n = _toBig(numerator, 'numerator');
  final d = _toBig(denominator, 'denominator');
  if (d == BigInt.zero) throw MoneyError('division by zero');
  final negative = n.isNegative != d.isNegative;
  final an = n.abs();
  final ad = d.abs();
  final q = (BigInt.two * an + ad) ~/ (BigInt.two * ad);
  return _bigToSafeInt(negative ? -q : q);
}

int _bigToSafeInt(BigInt v) {
  if (v > _maxSafeBig || v < -_maxSafeBig) {
    throw MoneyError('amount too large: $v');
  }
  return v.toInt();
}

final BigInt _maxSafeBig = BigInt.from(maxSafeInt);

final RegExp _amountPattern = RegExp(r'^\s*(-)?(\d*)(?:\.(\d*))?\s*$');

/// Rupees (a `num`, or a decimal string such as `"999.50"`) to integer paise.
/// Strings are parsed digit by digit, so `"0.29"` is 29 paise, not 28.999….
/// More than two decimals are rounded half-up.
int toPaise(Object? rupees) {
  if (rupees is num) {
    if (!rupees.isFinite) throw MoneyError('not a finite amount: $rupees');
    // toStringAsFixed(6) removes binary noise (0.29 → "0.290000") before the
    // exact parse, as JS toFixed(6) does.
    return toPaise(rupees.toStringAsFixed(6));
  }
  if (rupees is! String) throw MoneyError('not an amount: $rupees');
  final m = _amountPattern.firstMatch(rupees);
  final wholeText = m?.group(2) ?? '';
  final fracText = m?.group(3);
  if (m == null || (wholeText.isEmpty && (fracText == null || fracText.isEmpty))) {
    throw MoneyError('not an amount: "$rupees"');
  }
  final sign = m.group(1) != null ? BigInt.from(-1) : BigInt.one;
  final whole = BigInt.parse(wholeText.isEmpty ? '0' : wholeText);
  final frac = (fracText ?? '').padRight(3, '0');
  var paise = whole * BigInt.from(100) + BigInt.parse(frac.substring(0, 2));
  final rest = frac.substring(2);
  if (rest.isNotEmpty && rest.codeUnitAt(0) >= 0x35 /* '5' */ ) {
    paise += BigInt.one;
  }
  final out = sign * paise;
  if (out > _maxSafeBig || out < -_maxSafeBig) {
    throw MoneyError('amount too large: $rupees');
  }
  return out.toInt(); // BigInt zero has no sign, so never -0
}

/// Integer paise to rupees as a `double` (display or legacy float fields only).
double fromPaise(Object? paise) => assertInt(paise, 'paise') / 100;

/// Integer paise to a fixed two-decimal string: 95143 → `"951.43"`.
String formatPaise(Object? paise) {
  final p = assertInt(paise, 'paise');
  final sign = p < 0 ? '-' : '';
  final abs = p.abs();
  return '$sign${abs ~/ 100}.${(abs % 100).toString().padLeft(2, '0')}';
}

/// Integer paise to rupees with Indian digit grouping (lakh, crore):
/// 12345600 → `"₹1,23,456.00"`, −4900 → `"-₹49.00"`. Pass `symbol: false`
/// to leave out the ₹ sign.
String formatInr(Object? paise, {bool symbol = true}) {
  final p = assertInt(paise, 'paise');
  final abs = p.abs();
  final rupees = (abs ~/ 100).toString();
  final String grouped;
  if (rupees.length <= 3) {
    grouped = rupees;
  } else {
    final head = rupees.substring(0, rupees.length - 3);
    final tail = rupees.substring(rupees.length - 3);
    final pairs = <String>[];
    for (var end = head.length; end > 0; end -= 2) {
      pairs.insert(0, head.substring(end - 2 < 0 ? 0 : end - 2, end));
    }
    grouped = '${pairs.join(',')},$tail';
  }
  final cents = (abs % 100).toString().padLeft(2, '0');
  return '${p < 0 ? '-' : ''}${symbol ? '₹' : ''}$grouped.$cents';
}

/// Split [total] paise over [weights] in proportion to each weight, by the
/// largest-remainder method. The shares always sum to exactly [total]. Ties
/// on the remainder go to the earlier index. A weight of 0 gets 0.
///
/// Example (04 T5): `allocateProportionally(10000, [100000, 50000, 100])`
/// → `[6662, 3331, 7]`.
List<int> allocateProportionally(Object? total, List<Object?> weights) {
  final t = assertNonNegInt(total, 'total');
  final ws = <int>[for (var i = 0; i < weights.length; i++) assertNonNegInt(weights[i], 'weights[$i]')];
  if (ws.isEmpty) {
    if (t != 0) throw MoneyError('cannot allocate a non-zero total over no weights');
    return <int>[];
  }
  final sum = ws.fold<BigInt>(BigInt.zero, (a, w) => a + BigInt.from(w));
  if (sum == BigInt.zero) {
    if (t != 0) throw MoneyError('cannot allocate a non-zero total over zero weights');
    return List<int>.filled(ws.length, 0);
  }
  final bt = BigInt.from(t);
  final shares = <BigInt>[];
  final remainders = <({int i, BigInt r})>[];
  var allocated = BigInt.zero;
  for (var i = 0; i < ws.length; i++) {
    final product = bt * BigInt.from(ws[i]);
    final share = product ~/ sum;
    shares.add(share);
    remainders.add((i: i, r: product.remainder(sum)));
    allocated += share;
  }
  var left = (bt - allocated).toInt(); // always < weights.length
  remainders.sort((a, b) {
    final byRemainder = b.r.compareTo(a.r);
    return byRemainder != 0 ? byRemainder : a.i.compareTo(b.i);
  });
  for (var k = 0; left > 0; k++, left--) {
    shares[remainders[k].i] += BigInt.one;
  }
  return [for (final s in shares) s.toInt()];
}

/// Round paise to the nearest rupee, half-up (…49 down, …50 up).
int roundToRupee(Object? paise) => divRoundHalfUp(assertInt(paise, 'paise'), 100) * 100;

/// A percentage as integer basis points (5 → 500, 0.25 → 25, 12.5 → 1250).
/// Rates and discounts use basis points so that all tax maths stays integer.
/// At most two decimals are allowed.
int percentToBasisPoints(Object? percent, [String name = 'percent']) {
  if (percent is! num || !percent.isFinite || percent < 0) {
    throw MoneyError('$name must be a non-negative number, got $percent');
  }
  final scaled = percent * 100;
  final bp = scaled.round();
  if ((bp - scaled).abs() > 1e-6) {
    throw MoneyError('$name may have at most two decimals, got $percent');
  }
  return bp;
}
