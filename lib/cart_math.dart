/// Cart maths for the counter and scan-and-go screens (19 §4.2.3): turning a
/// discount the cashier types into paise, and previewing how a discount is
/// spread over lines.
///
/// These helpers use exactly the rounding and allocation the tax engine uses
/// ([computeBill]), so what the screen shows before pricing equals what the
/// engine (and the server's `quoteCart`) then charges. They never compute
/// tax: totals with tax come only from the engine.
library;

import 'money.dart';
import 'tax_engine.dart' show computeBill;

/// `qty × unitPricePaise`, checked to stay an exact integer on every platform.
int lineGrossPaise(int qty, int unitPricePaise) {
  if (asSafeInt(qty) == null || qty < 0) throw MoneyError('qty must be a non-negative integer, got $qty');
  assertNonNegInt(unitPricePaise, 'unitPricePaise');
  final gross = BigInt.from(qty) * BigInt.from(unitPricePaise);
  if (gross > BigInt.from(maxSafeInt)) throw MoneyError('amount too large: $gross');
  return gross.toInt();
}

/// [percent] (up to two decimals) of [amountPaise], rounded half-up to a
/// paisa: the rule the engine uses for a percentage bill discount.
/// `percentOfPaise(279900, 15)` → 41985 (04 T3).
int percentOfPaise(int amountPaise, num percent) {
  final a = assertNonNegInt(amountPaise, 'amountPaise');
  final bp = percentToBasisPoints(percent);
  if (bp > 10000) throw MoneyError('percent must not be more than 100, got $percent');
  return divRoundHalfUp(BigInt.from(a) * BigInt.from(bp), 10000);
}

/// Spreads [discountPaise] over lines in proportion to each line's value
/// (largest remainder, ties to the earlier line), keyed like [valueByKey]
/// and in its order. The shares sum to exactly [discountPaise]. This is how
/// the engine spreads offers and bill discounts (POS-TAX-005).
///
/// Throws [MoneyError] when the discount is more than the lines' total value.
Map<String, int> allocateDiscount(int discountPaise, Map<String, int> valueByKey) {
  final d = assertNonNegInt(discountPaise, 'discountPaise');
  final keys = valueByKey.keys.toList(growable: false);
  final values = [for (final k in keys) assertNonNegInt(valueByKey[k], 'value of $k')];
  final pool = values.fold<int>(0, (a, v) => a + v);
  if (d > pool) throw MoneyError('discount $d is more than the lines\' value $pool');
  final shares = allocateProportionally(d, values);
  return {for (var i = 0; i < keys.length; i++) keys[i]: shares[i]};
}

/// Cash change due to the customer, or a [MoneyError] if [tenderedPaise] is
/// less than [duePaise].
int changeDuePaise({required int tenderedPaise, required int duePaise}) {
  final t = assertNonNegInt(tenderedPaise, 'tenderedPaise');
  final d = assertNonNegInt(duePaise, 'duePaise');
  if (t < d) throw MoneyError('tendered $t is less than the amount due $d');
  return t - d;
}
