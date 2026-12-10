/// GST tax engine (04; 19 §4.2.3; POS-TAX-013).
///
/// A line-by-line port of de_backend `src/services/taxEngine.js` v1.0.0. It
/// is a pure function: no database, clock or environment. The caller resolves
/// each line's [TaxRule] for the invoice date ([resolveRule]) and passes it in.
/// Every amount is integer paise and all maths is exact ([BigInt] where a
/// product can pass 2^53), so the engine gives the same paise as the server on
/// the Dart VM and on the web for every case in `fixtures/tax_cases.json`.
///
/// Rules (requirement IDs from 04):
/// * POS-TAX-001 prices are tax-inclusive: tax is split out, never added.
/// * POS-TAX-002 a line total can never exceed mrpPaise × qty → PRICE_ABOVE_MRP.
/// * POS-TAX-004 slab rules test the per-piece value EXCLUDING GST, after every
///   discount on the invoice, lower rate first; dead-band warning.
/// * POS-TAX-005 multi-item offers and bill discounts are allocated to lines by
///   value (largest remainder) BEFORE the slab test. Order: line discount →
///   offers → bill discount.
/// * POS-TAX-006 taxable = round(lineTotal × 100 / (100 + rate + cess)), half-up.
/// * POS-TAX-007 intra-state CGST = floor(gst / 2), SGST = rest; inter-state IGST.
/// * POS-TAX-008 composition → BOS with the Rule 5(1)(g) heading, no tax, no
///   inter-state; unregistered → BOS, no tax.
/// * POS-TAX-009 optional round-off of the bill to the nearest rupee.
/// * POS-TAX-012 tax summary grouped by rate.
///
/// Slab boundary (CA Q1, Q2): a slab applies when the ex-GST value per piece
/// is ≤ upToPaise ("not exceeding"). Slabs are tried from the lowest rate.
///
/// Changing the algorithm means changing the JS engine and the shared fixture
/// first (de_backend), then this port, with the same [taxEngineVersion].
library;

import 'money.dart';

/// Must equal `TAX_ENGINE_VERSION` in de_backend and `engineVersion` in the
/// fixture file.
const String taxEngineVersion = '1.0.0';

/// Heading of a composition store's bill of supply (Rule 5(1)(g)).
const String compositionHeading = 'composition taxable person, not eligible to collect tax on supplies';

/// Window under a slab limit (ex-GST, per piece) that raises
/// `NEAR_SLAB_BOUNDARY`: ₹10.
const int nearBoundaryPaise = 1000;

final BigInt _bp = BigInt.from(10000); // 100% in basis points

/// Error codes of [TaxEngineError], the same strings as the JS engine (the
/// GraphQL API returns them in `extensions.code`).
abstract final class TaxErrorCode {
  static const invalidInput = 'INVALID_INPUT';
  static const productTaxMissing = 'PRODUCT_TAX_MISSING';
  static const taxRuleInvalid = 'TAX_RULE_INVALID';
  static const priceAboveMrp = 'PRICE_ABOVE_MRP';
  static const discountExceedsValue = 'DISCOUNT_EXCEEDS_VALUE';
  static const interStateNotAllowed = 'INTER_STATE_NOT_ALLOWED';

  static const all = <String>[
    invalidInput,
    productTaxMissing,
    taxRuleInvalid,
    priceAboveMrp,
    discountExceedsValue,
    interStateNotAllowed,
  ];
}

/// Thrown by the engine. [code] is one of [TaxErrorCode]; [details] names the
/// offending line (`key`) or offer (`offer`) when there is one.
class TaxEngineError implements Exception {
  TaxEngineError(this.code, this.message, [Map<String, Object?>? details])
    : details = Map.unmodifiable(details ?? const <String, Object?>{});

  final String code;
  final String message;
  final Map<String, Object?> details;

  @override
  String toString() => 'TaxEngineError($code): $message';
}

Never _fail(String code, String message, [Map<String, Object?>? details]) =>
    throw TaxEngineError(code, message, details);

// ── Input types ─────────────────────────────────────────────────────────────

/// The store's GST scheme.
enum TaxScheme {
  regular('regular'),
  composition('composition'),
  unregistered('unregistered');

  const TaxScheme(this.wire);

  /// The string used in the API and the fixture file.
  final String wire;

  static TaxScheme? fromWire(Object? value) {
    for (final s in values) {
      if (s.wire == value) return s;
    }
    return null;
  }
}

/// Bill round-off setting (POS-TAX-009).
enum RoundOffMode {
  nearestRupee('nearest_rupee'),
  none('none');

  const RoundOffMode(this.wire);

  final String wire;

  static RoundOffMode? fromWire(Object? value) {
    for (final m in values) {
      if (m.wire == value) return m;
    }
    return null;
  }
}

/// Rule types the engine knows. A rule with any other type is rejected
/// (`TAX_RULE_INVALID`) when a bill uses it.
abstract final class TaxRuleType {
  static const fixed = 'fixed';
  static const slabByUnitValue = 'slab_by_unit_value';
  static const exempt = 'exempt';
  static const nil = 'nil';

  static const all = <String>[fixed, slabByUnitValue, exempt, nil];
}

/// One slab of a `slab_by_unit_value` rule. [upToPaise] is the per-piece
/// value excluding GST up to which (inclusive) [ratePercent] applies; null on
/// the open-ended highest slab.
class TaxSlab {
  const TaxSlab({required this.upToPaise, required this.ratePercent});

  final num? upToPaise;
  final num ratePercent;

  Map<String, Object?> toJson() => {'upToPaise': upToPaise, 'ratePercent': ratePercent};
}

/// A `TaxRule` as stored by the backend (02 §2.1). The engine validates it
/// when a bill uses it, as the JS engine does, so a bad rule fails with
/// `TAX_RULE_INVALID` at the same point.
class TaxRule {
  const TaxRule({
    this.code,
    required this.type,
    this.ratePercent,
    this.cessPercent,
    this.slabs = const <TaxSlab>[],
    this.effectiveFrom,
    this.effectiveTo,
  });

  /// Parses a rule from JSON (the API or the fixture). Wrong JSON types throw
  /// `TAX_RULE_INVALID`.
  factory TaxRule.fromJson(Map<String, Object?> json) {
    Never bad(String what) => _fail(TaxErrorCode.taxRuleInvalid, 'tax rule ${json['code']}: $what');
    num? optNum(String field) {
      final v = json[field];
      if (v == null || v is num) return v as num?;
      bad('$field must be a number');
    }

    DateTime? optDate(String field) {
      final v = json[field];
      if (v == null) return null;
      if (v is DateTime) return v;
      if (v is String) {
        final d = DateTime.tryParse(v);
        if (d != null) return d;
      }
      bad('$field must be a date');
    }

    final code = json['code'];
    if (code != null && code is! String) bad('code must be a string');
    final type = json['type'];
    if (type is! String) bad('type must be a string');
    final rawSlabs = json['slabs'];
    final slabs = <TaxSlab>[];
    if (rawSlabs != null) {
      if (rawSlabs is! List) bad('slabs must be a list');
      for (final s in rawSlabs) {
        if (s is! Map) bad('each slab must be an object');
        final upTo = s['upToPaise'];
        final rate = s['ratePercent'];
        if (upTo != null && upTo is! num) bad('slab upToPaise must be a number');
        if (rate is! num) bad('slab ratePercent must be a number');
        slabs.add(TaxSlab(upToPaise: upTo as num?, ratePercent: rate));
      }
    }
    return TaxRule(
      code: code as String?,
      type: type,
      ratePercent: optNum('ratePercent'),
      cessPercent: optNum('cessPercent'),
      slabs: List.unmodifiable(slabs),
      effectiveFrom: optDate('effectiveFrom'),
      effectiveTo: optDate('effectiveTo'),
    );
  }

  final String? code;

  /// One of [TaxRuleType].
  final String type;
  final num? ratePercent;
  final num? cessPercent;
  final List<TaxSlab> slabs;

  /// Start of the half-open window `[effectiveFrom, effectiveTo)` in which
  /// the rule is in force; used by [resolveRule] only.
  final DateTime? effectiveFrom;
  final DateTime? effectiveTo;

  Map<String, Object?> toJson() => {
    'code': code,
    'type': type,
    if (ratePercent != null) 'ratePercent': ratePercent,
    if (cessPercent != null) 'cessPercent': cessPercent,
    if (slabs.isNotEmpty) 'slabs': [for (final s in slabs) s.toJson()],
    if (effectiveFrom != null) 'effectiveFrom': effectiveFrom!.toUtc().toIso8601String(),
    if (effectiveTo != null) 'effectiveTo': effectiveTo!.toUtc().toIso8601String(),
  };
}

/// One bill line. [key] is the barcode (unique per bill); [unitPricePaise] is
/// tax-inclusive; [rule] is required when the scheme is regular.
class BillLine {
  const BillLine({
    required this.key,
    required this.qty,
    required this.unitPricePaise,
    this.mrpPaise,
    this.lineDiscountPaise = 0,
    this.rule,
  });

  final String key;
  final int qty;
  final int unitPricePaise;
  final int? mrpPaise;
  final int lineDiscountPaise;
  final TaxRule? rule;
}

/// A multi-item offer (BOGO, 3-for-2): [discountPaise] is spread over the
/// lines named in [lineKeys], by value.
class BillOffer {
  const BillOffer({this.code, required this.lineKeys, required this.discountPaise});

  final String? code;
  final List<String> lineKeys;
  final int discountPaise;
}

/// A bill-level discount: a [percent] (up to two decimals) or a fixed
/// [amountPaise], not both. Both null means no discount.
class BillDiscount {
  const BillDiscount({this.percent, this.amountPaise});

  final num? percent;
  final int? amountPaise;
}

/// Everything the engine needs to price one bill.
class BillInput {
  const BillInput({
    required this.scheme,
    required this.storeStateCode,
    this.buyerStateCode,
    this.roundOff = RoundOffMode.none,
    required this.lines,
    this.offers = const <BillOffer>[],
    this.billDiscount,
  });

  /// Parses the JSON shape the JS engine takes (the fixture's `input`, with
  /// each line's `rule` already replaced by the rule object). Wrong JSON types
  /// throw `INVALID_INPUT`, or `TAX_RULE_INVALID` inside a rule.
  factory BillInput.fromJson(Map<String, Object?> json) {
    Never bad(String what, [Map<String, Object?>? details]) => _fail(TaxErrorCode.invalidInput, what, details);
    int reqInt(Object? v, String name, [Map<String, Object?>? d]) =>
        asSafeInt(v) ?? bad('$name must be an integer, got $v', d);
    int? optInt(Object? v, String name, [Map<String, Object?>? d]) => v == null ? null : reqInt(v, name, d);

    final scheme =
        TaxScheme.fromWire(json['scheme']) ??
        bad('scheme must be one of ${TaxScheme.values.map((s) => s.wire).join(', ')}');
    final store = json['storeStateCode'];
    if (store is! String) bad('storeStateCode is required');
    final buyer = json['buyerStateCode'];
    if (buyer != null && buyer is! String) bad('buyerStateCode must be a state code or null');
    final roundOff = json['roundOff'] == null
        ? RoundOffMode.none
        : RoundOffMode.fromWire(json['roundOff']) ??
              bad('roundOff must be one of ${RoundOffMode.values.map((m) => m.wire).join(', ')}');

    final rawLines = json['lines'];
    if (rawLines is! List) bad('at least one line is required');
    final lines = <BillLine>[];
    for (var i = 0; i < rawLines.length; i++) {
      final l = rawLines[i];
      if (l is! Map<String, Object?>) bad('line $i must be an object', {'index': i});
      final key = l['key'];
      final d = <String, Object?>{'key': key, 'index': i};
      if (key is! String) bad('line $i: key is required', d);
      final rule = l['rule'];
      if (rule != null && rule is! Map<String, Object?> && rule is! TaxRule) {
        _fail(TaxErrorCode.taxRuleInvalid, 'line $key: rule must be an object', {'key': key});
      }
      lines.add(
        BillLine(
          key: key,
          qty: reqInt(l['qty'], 'line $key: qty', d),
          unitPricePaise: reqInt(l['unitPricePaise'], 'line $key: unitPricePaise', d),
          mrpPaise: optInt(l['mrpPaise'], 'line $key: mrpPaise', d),
          lineDiscountPaise: optInt(l['lineDiscountPaise'], 'line $key: lineDiscountPaise', d) ?? 0,
          rule: rule is TaxRule
              ? rule
              : rule is Map<String, Object?>
              ? TaxRule.fromJson(rule)
              : null,
        ),
      );
    }

    final rawOffers = json['offers'];
    final offers = <BillOffer>[];
    if (rawOffers != null) {
      if (rawOffers is! List) bad('offers must be a list');
      for (var i = 0; i < rawOffers.length; i++) {
        final o = rawOffers[i];
        final d = <String, Object?>{'offer': (o is Map ? o['code'] : null) ?? i};
        if (o is! Map<String, Object?>) bad('offer $i: lineKeys is required', d);
        final code = o['code'];
        if (code != null && code is! String) bad('offer $i: code must be a string', d);
        final keys = o['lineKeys'];
        if (keys is! List || keys.any((k) => k is! String)) bad('offer ${d['offer']}: lineKeys is required', d);
        offers.add(
          BillOffer(
            code: code as String?,
            lineKeys: List<String>.unmodifiable(keys.cast<String>()),
            discountPaise: reqInt(o['discountPaise'], 'offer ${d['offer']}: discountPaise', d),
          ),
        );
      }
    }

    final rawBd = json['billDiscount'];
    BillDiscount? billDiscount;
    if (rawBd != null) {
      if (rawBd is! Map<String, Object?>) bad('billDiscount must be an object');
      final pct = rawBd['percent'];
      if (pct != null && pct is! num) bad('billDiscount.percent must be a number, got $pct');
      billDiscount = BillDiscount(
        percent: pct as num?,
        amountPaise: optInt(rawBd['amountPaise'], 'billDiscount.amountPaise'),
      );
    }

    return BillInput(
      scheme: scheme,
      storeStateCode: store,
      buyerStateCode: buyer as String?,
      roundOff: roundOff,
      lines: List.unmodifiable(lines),
      offers: List.unmodifiable(offers),
      billDiscount: billDiscount,
    );
  }

  final TaxScheme scheme;

  /// 2-digit GST state code, e.g. `'29'`.
  final String storeStateCode;

  /// B2B buyer's state; null for B2C (place of supply = store state).
  final String? buyerStateCode;
  final RoundOffMode roundOff;
  final List<BillLine> lines;
  final List<BillOffer> offers;
  final BillDiscount? billDiscount;
}

// ── Output types ────────────────────────────────────────────────────────────

/// One priced line. [toJson] gives exactly the JS engine's line object.
class BillLineResult {
  BillLineResult._({
    required this.key,
    required this.qty,
    required this.unitPricePaise,
    required this.mrpPaise,
    required this.grossPaise,
    required this.lineDiscountPaise,
    required this.offerSharePaise,
    required this.billDiscountSharePaise,
    required this.lineTotalPaise,
    required this.ruleCode,
    required this.ratePercent,
    required this.cessPercent,
    required this.taxablePaise,
    required this.cgstPaise,
    required this.sgstPaise,
    required this.igstPaise,
    required this.cessPaise,
    required this.taxPaise,
  });

  final String key;
  final int qty;
  final int unitPricePaise;
  final int? mrpPaise;
  final int grossPaise;
  final int lineDiscountPaise;
  final int offerSharePaise;
  final int billDiscountSharePaise;
  final int lineTotalPaise;
  final String? ruleCode;
  final num ratePercent;
  final num cessPercent;
  final int taxablePaise;
  final int cgstPaise;
  final int sgstPaise;
  final int igstPaise;
  final int cessPaise;
  final int taxPaise;

  Map<String, Object?> toJson() => {
    'key': key,
    'qty': qty,
    'unitPricePaise': unitPricePaise,
    'mrpPaise': mrpPaise,
    'grossPaise': grossPaise,
    'lineDiscountPaise': lineDiscountPaise,
    'offerSharePaise': offerSharePaise,
    'billDiscountSharePaise': billDiscountSharePaise,
    'lineTotalPaise': lineTotalPaise,
    'ruleCode': ruleCode,
    'ratePercent': ratePercent,
    'cessPercent': cessPercent,
    'taxablePaise': taxablePaise,
    'cgstPaise': cgstPaise,
    'sgstPaise': sgstPaise,
    'igstPaise': igstPaise,
    'cessPaise': cessPaise,
    'taxPaise': taxPaise,
  };
}

/// Bill totals. `grossPaise − discountPaise + roundOffPaise == grandTotalPaise`.
class BillTotals {
  const BillTotals._({
    required this.grossPaise,
    required this.lineDiscountPaise,
    required this.offerDiscountPaise,
    required this.billDiscountPaise,
    required this.discountPaise,
    required this.taxablePaise,
    required this.cgstPaise,
    required this.sgstPaise,
    required this.igstPaise,
    required this.cessPaise,
    required this.taxPaise,
    required this.subtotalPaise,
    required this.roundOffPaise,
    required this.grandTotalPaise,
  });

  final int grossPaise;
  final int lineDiscountPaise;
  final int offerDiscountPaise;
  final int billDiscountPaise;
  final int discountPaise;
  final int taxablePaise;
  final int cgstPaise;
  final int sgstPaise;
  final int igstPaise;
  final int cessPaise;
  final int taxPaise;
  final int subtotalPaise;
  final int roundOffPaise;
  final int grandTotalPaise;

  Map<String, Object?> toJson() => {
    'grossPaise': grossPaise,
    'lineDiscountPaise': lineDiscountPaise,
    'offerDiscountPaise': offerDiscountPaise,
    'billDiscountPaise': billDiscountPaise,
    'discountPaise': discountPaise,
    'taxablePaise': taxablePaise,
    'cgstPaise': cgstPaise,
    'sgstPaise': sgstPaise,
    'igstPaise': igstPaise,
    'cessPaise': cessPaise,
    'taxPaise': taxPaise,
    'subtotalPaise': subtotalPaise,
    'roundOffPaise': roundOffPaise,
    'grandTotalPaise': grandTotalPaise,
  };
}

/// One row of the per-rate tax summary (POS-TAX-012).
class TaxSummaryRow {
  TaxSummaryRow._(this.ratePercent, this.cessPercent);

  final num ratePercent;
  final num cessPercent;
  int taxablePaise = 0;
  int cgstPaise = 0;
  int sgstPaise = 0;
  int igstPaise = 0;
  int cessPaise = 0;

  Map<String, Object?> toJson() => {
    'ratePercent': ratePercent,
    'cessPercent': cessPercent,
    'taxablePaise': taxablePaise,
    'cgstPaise': cgstPaise,
    'sgstPaise': sgstPaise,
    'igstPaise': igstPaise,
    'cessPaise': cessPaise,
  };
}

/// The engine's result. [toJson] gives exactly the JS engine's output object.
class BillResult {
  BillResult._({
    required this.docType,
    required this.heading,
    required this.interState,
    required this.placeOfSupplyStateCode,
    required this.lines,
    required this.totals,
    required this.taxSummary,
    required this.warnings,
  });

  String get version => taxEngineVersion;

  /// `INV` (regular scheme) or `BOS` (bill of supply: composition, unregistered).
  final String docType;

  /// [compositionHeading] for composition stores, else null.
  final String? heading;
  final bool interState;
  final String placeOfSupplyStateCode;
  final List<BillLineResult> lines;
  final BillTotals totals;

  /// Ascending by rate, then cess. Empty for bills of supply.
  final List<TaxSummaryRow> taxSummary;

  /// `SLAB_CHANGED_BY_DISCOUNT:<key>`, `DEAD_BAND:<key>`, `NEAR_SLAB_BOUNDARY:<key>`.
  final List<String> warnings;

  Map<String, Object?> toJson() => {
    'version': version,
    'docType': docType,
    'heading': heading,
    'interState': interState,
    'placeOfSupplyStateCode': placeOfSupplyStateCode,
    'lines': [for (final l in lines) l.toJson()],
    'totals': totals.toJson(),
    'taxSummary': [for (final g in taxSummary) g.toJson()],
    'warnings': List<String>.of(warnings),
  };
}

/// Result of [checkUnitPrice].
class UnitPriceCheck {
  const UnitPriceCheck(this.ratePercent, this.warnings);

  final num ratePercent;

  /// A subset of `['DEAD_BAND', 'NEAR_SLAB_BOUNDARY']`.
  final List<String> warnings;

  Map<String, Object?> toJson() => {'ratePercent': ratePercent, 'warnings': warnings};
}

// ── Rules ───────────────────────────────────────────────────────────────────

class _Slab {
  _Slab(this.upToPaise, this.rateBp);
  final int? upToPaise;
  final int rateBp;
}

class _NRule {
  _NRule(this.code, this.type, this.cessBp);
  final String? code;
  final String type;
  final int cessBp;
  int rateBp = 0;
  List<_Slab> slabs = const [];
}

int _bpOf(num? percent, String name, Map<String, Object?> details) {
  try {
    return percentToBasisPoints(percent, name);
  } on MoneyError catch (e) {
    _fail(TaxErrorCode.taxRuleInvalid, e.message, details);
  }
}

String? _nonEmpty(String? s) => (s == null || s.isEmpty) ? null : s;

/// A rule in integer basis points (JS `normaliseRule`).
_NRule _normaliseRule(TaxRule? rule, Map<String, Object?> details) {
  if (rule == null) _fail(TaxErrorCode.productTaxMissing, 'line has no tax rule', details);
  final type = rule.type;
  if (!TaxRuleType.all.contains(type)) {
    _fail(TaxErrorCode.taxRuleInvalid, 'unknown tax rule type $type', details);
  }
  final cessBp = _bpOf(rule.cessPercent ?? 0, 'cessPercent', details);
  final out = _NRule(_nonEmpty(rule.code), type, cessBp);

  if (type == TaxRuleType.fixed) {
    if (rule.ratePercent == null) {
      _fail(TaxErrorCode.taxRuleInvalid, 'fixed rule ${rule.code} has no ratePercent', details);
    }
    out.rateBp = _bpOf(rule.ratePercent, 'ratePercent', details);
  } else if (type == TaxRuleType.slabByUnitValue) {
    if (rule.slabs.isEmpty) {
      _fail(TaxErrorCode.taxRuleInvalid, 'slab rule ${rule.code} has no slabs', details);
    }
    final slabs =
        <({int index, num? upTo, int rateBp})>[
          for (var i = 0; i < rule.slabs.length; i++)
            (
              index: i,
              upTo: rule.slabs[i].upToPaise,
              rateBp: _bpOf(rule.slabs[i].ratePercent, 'slab ratePercent', details),
            ),
        ]..sort((a, b) {
          // Stable, as JS Array.prototype.sort is.
          final byRate = a.rateBp.compareTo(b.rateBp);
          return byRate != 0 ? byRate : a.index.compareTo(b.index);
        });
    // Lower rate ⇔ lower limit; only the highest slab is open-ended.
    final checked = <_Slab>[];
    for (var i = 0; i < slabs.length; i++) {
      final s = slabs[i];
      final last = i == slabs.length - 1;
      final upTo = s.upTo == null ? null : asSafeInt(s.upTo);
      final ok = last ? s.upTo == null : (upTo != null && upTo >= 0);
      if (!ok) {
        _fail(
          TaxErrorCode.taxRuleInvalid,
          'slab rule ${rule.code}: only the highest-rate slab may be open-ended',
          details,
        );
      }
      if (i > 0 && !last && upTo! <= checked[i - 1].upToPaise!) {
        _fail(TaxErrorCode.taxRuleInvalid, 'slab rule ${rule.code}: limits must rise with the rate', details);
      }
      checked.add(_Slab(upTo, s.rateBp));
    }
    out.slabs = checked;
  }
  return out;
}

/// lineTotal / qty ÷ (1 + rate + cess) ≤ limit, exactly (cross-multiplied).
bool _exGstPerPieceAtMost(int lineTotal, int qty, int rateBp, int cessBp, int limitPaise) =>
    BigInt.from(lineTotal) * _bp <=
    BigInt.from(limitPaise) * (_bp + BigInt.from(rateBp) + BigInt.from(cessBp)) * BigInt.from(qty);

class _Pick {
  const _Pick(this.rateBp, this.deadBand, this.nearBoundary);
  final int rateBp;
  final bool deadBand;
  final bool nearBoundary;
}

/// The rate for [lineTotal] paise spread over [qty] pieces.
_Pick _pickRate(_NRule rule, int lineTotal, int qty) {
  if (rule.type == TaxRuleType.fixed) return _Pick(rule.rateBp, false, false);
  if (rule.type != TaxRuleType.slabByUnitValue) return const _Pick(0, false, false);

  final slabs = rule.slabs;
  final cessBp = rule.cessBp;
  var j = slabs.indexWhere(
    (s) => s.upToPaise == null || _exGstPerPieceAtMost(lineTotal, qty, s.rateBp, cessBp, s.upToPaise!),
  );
  if (j == -1) j = slabs.length - 1; // unreachable: the last slab is open-ended
  final chosen = slabs[j];

  // Dead band (18 §3): the lower slab's limit is exceeded when its own rate is
  // backed out, but would NOT be when the higher rate is backed out.
  final deadBand = j > 0 && _exGstPerPieceAtMost(lineTotal, qty, chosen.rateBp, cessBp, slabs[j - 1].upToPaise!);

  // Near boundary: taxed at a capped slab and within ₹10 (ex-GST) of its limit.
  final nearBoundary =
      chosen.upToPaise != null &&
      !_exGstPerPieceAtMost(lineTotal, qty, chosen.rateBp, cessBp, chosen.upToPaise! - nearBoundaryPaise);

  return _Pick(chosen.rateBp, deadBand, nearBoundary);
}

/// Basis points back to a percentage, as a whole `int` when it is one (5, not
/// 5.0), so JSON output matches the JS engine's.
num _percentOf(int bp) => bp % 100 == 0 ? bp ~/ 100 : bp / 100;

/// The rule in force for [code] at instant [at]. The window is half-open:
/// effectiveFrom ≤ at < effectiveTo (no effectiveTo = open). When windows
/// overlap the latest effectiveFrom wins. Rules without effectiveFrom are
/// never picked. Null if none applies.
TaxRule? resolveRule(Iterable<TaxRule?>? rules, String code, DateTime at) {
  final t = at.microsecondsSinceEpoch;
  TaxRule? best;
  for (final r in rules ?? const <TaxRule?>[]) {
    if (r == null || r.code != code || r.effectiveFrom == null) continue;
    final from = r.effectiveFrom!.microsecondsSinceEpoch;
    final to = r.effectiveTo?.microsecondsSinceEpoch;
    if (from <= t && (to == null || t < to) && (best == null || from > best.effectiveFrom!.microsecondsSinceEpoch)) {
      best = r;
    }
  }
  return best;
}

/// Upload / product-edit check of one tax-inclusive unit price (04 §3:
/// "Product upload and edit raise DEAD_BAND too"). Same slab logic as a bill
/// line of qty 1.
UnitPriceCheck checkUnitPrice(TaxRule? rule, int unitPricePaise) {
  if (asSafeInt(unitPricePaise) == null || unitPricePaise < 0) {
    _fail(TaxErrorCode.invalidInput, 'unitPricePaise must be a non-negative integer (paise), got $unitPricePaise');
  }
  final pick = _pickRate(_normaliseRule(rule, const {}), unitPricePaise, 1);
  return UnitPriceCheck(_percentOf(pick.rateBp), [
    if (pick.deadBand) 'DEAD_BAND',
    if (pick.nearBoundary) 'NEAR_SLAB_BOUNDARY',
  ]);
}

// ── Bill ────────────────────────────────────────────────────────────────────

void _requireNonNegInt(int? v, String name, [Map<String, Object?>? details]) {
  if (v == null || asSafeInt(v) == null || v < 0) {
    _fail(TaxErrorCode.invalidInput, '$name must be a non-negative integer (paise), got $v', details);
  }
}

Set<String> _validateInput(BillInput input) {
  if (input.storeStateCode.isEmpty) _fail(TaxErrorCode.invalidInput, 'storeStateCode is required');
  if (input.buyerStateCode != null && input.buyerStateCode!.isEmpty) {
    _fail(TaxErrorCode.invalidInput, 'buyerStateCode must be a state code or null');
  }
  if (input.lines.isEmpty) _fail(TaxErrorCode.invalidInput, 'at least one line is required');

  final keys = <String>{};
  for (var i = 0; i < input.lines.length; i++) {
    final l = input.lines[i];
    final d = <String, Object?>{'key': l.key, 'index': i};
    if (l.key.isEmpty) _fail(TaxErrorCode.invalidInput, 'line $i: key is required', d);
    if (!keys.add(l.key)) _fail(TaxErrorCode.invalidInput, 'duplicate line key ${l.key}', d);
    if (asSafeInt(l.qty) == null || l.qty <= 0) {
      _fail(TaxErrorCode.invalidInput, 'line ${l.key}: qty must be a positive integer', d);
    }
    _requireNonNegInt(l.unitPricePaise, 'line ${l.key}: unitPricePaise', d);
    if (l.mrpPaise != null) _requireNonNegInt(l.mrpPaise, 'line ${l.key}: mrpPaise', d);
    _requireNonNegInt(l.lineDiscountPaise, 'line ${l.key}: lineDiscountPaise', d);
  }
  return keys;
}

class _Work {
  _Work(this.src, this.gross, this.lineDiscount, this.rule) : value = gross - lineDiscount;
  final BillLine src;
  final int gross;
  final int lineDiscount;
  final _NRule? rule;
  int offerShare = 0;
  int billShare = 0;
  int value; // running value after each discount step
}

/// Price a bill from its JSON shape (see [BillInput.fromJson]). Returns the
/// same object the JS `computeBill` returns.
Map<String, Object?> computeBillJson(Map<String, Object?> input) => computeBill(BillInput.fromJson(input)).toJson();

/// Price a bill. Throws [TaxEngineError].
BillResult computeBill(BillInput input) {
  final keys = _validateInput(input);
  final buyer = input.buyerStateCode;
  final interState = buyer != null && buyer != input.storeStateCode;
  if (input.scheme == TaxScheme.composition && interState) {
    _fail(TaxErrorCode.interStateNotAllowed, 'a composition store cannot make an inter-state supply');
  }
  final regular = input.scheme == TaxScheme.regular;

  // 1. Line discounts.
  final work = <_Work>[];
  for (final l in input.lines) {
    final d = <String, Object?>{'key': l.key};
    final grossBig = BigInt.from(l.qty) * BigInt.from(l.unitPricePaise);
    if (grossBig > BigInt.from(maxSafeInt)) _fail(TaxErrorCode.invalidInput, 'line ${l.key}: amount too large', d);
    final gross = grossBig.toInt();
    if (l.lineDiscountPaise > gross) {
      _fail(TaxErrorCode.discountExceedsValue, 'line ${l.key}: discount is more than the line value', d);
    }
    work.add(_Work(l, gross, l.lineDiscountPaise, regular ? _normaliseRule(l.rule, d) : null));
  }
  final byKey = {for (final w in work) w.src.key: w};

  // 2. Multi-item offers, each spread over its own lines (Circular 92/11/2019).
  for (var i = 0; i < input.offers.length; i++) {
    final offer = input.offers[i];
    final name = _nonEmpty(offer.code) ?? i;
    final d = <String, Object?>{'offer': name};
    if (offer.lineKeys.isEmpty) _fail(TaxErrorCode.invalidInput, 'offer $name: lineKeys is required', d);
    if (offer.lineKeys.toSet().length != offer.lineKeys.length) {
      _fail(TaxErrorCode.invalidInput, 'offer $name: duplicate line key', d);
    }
    for (final k in offer.lineKeys) {
      if (!keys.contains(k)) _fail(TaxErrorCode.invalidInput, 'offer $name: unknown line $k', d);
    }
    _requireNonNegInt(offer.discountPaise, 'offer $name: discountPaise', d);
    final members = [for (final k in offer.lineKeys) byKey[k]!];
    final pool = members.fold<int>(0, (a, w) => a + w.value);
    if (offer.discountPaise > pool) {
      _fail(TaxErrorCode.discountExceedsValue, "offer $name: discount is more than its lines' value", d);
    }
    final shares = allocateProportionally(offer.discountPaise, [for (final w in members) w.value]);
    for (var k = 0; k < members.length; k++) {
      members[k].offerShare += shares[k];
      members[k].value -= shares[k];
    }
  }

  // 3. Bill discount, spread over every line by value.
  final bd = input.billDiscount;
  final afterOffers = work.fold<int>(0, (a, w) => a + w.value);
  var billDiscountTotal = 0;
  if (bd != null) {
    if (bd.percent != null && bd.amountPaise != null) {
      _fail(TaxErrorCode.invalidInput, 'billDiscount takes percent or amountPaise, not both');
    }
    if (bd.percent != null) {
      final int pctBp;
      try {
        pctBp = percentToBasisPoints(bd.percent, 'billDiscount.percent');
      } on MoneyError catch (e) {
        _fail(TaxErrorCode.invalidInput, e.message);
      }
      if (pctBp > 10000) _fail(TaxErrorCode.discountExceedsValue, 'bill discount is more than 100%');
      billDiscountTotal = divRoundHalfUp(BigInt.from(afterOffers) * BigInt.from(pctBp), _bp);
    } else if (bd.amountPaise != null) {
      _requireNonNegInt(bd.amountPaise, 'billDiscount.amountPaise');
      billDiscountTotal = bd.amountPaise!;
    }
  }
  if (billDiscountTotal > afterOffers) {
    _fail(TaxErrorCode.discountExceedsValue, 'bill discount is more than the bill value');
  }
  final billShares = allocateProportionally(billDiscountTotal, [for (final w in work) w.value]);
  for (var k = 0; k < work.length; k++) {
    work[k].billShare = billShares[k];
    work[k].value -= billShares[k];
  }

  // 4. Per line: MRP check, rate, split.
  final warnings = <String>[];
  final outLines = <BillLineResult>[];
  for (final w in work) {
    final l = w.src;
    final lineTotal = w.value;
    if (l.mrpPaise != null && BigInt.from(lineTotal) > BigInt.from(l.mrpPaise!) * BigInt.from(l.qty)) {
      _fail(TaxErrorCode.priceAboveMrp, 'line ${l.key}: price is above MRP', {'key': l.key});
    }
    final ruleCode = w.rule != null ? w.rule!.code : _nonEmpty(l.rule?.code);
    if (!regular) {
      outLines.add(_line(w, lineTotal, ruleCode, 0, 0, lineTotal, 0, 0, 0, 0, 0));
      continue;
    }

    final rule = w.rule!;
    final pick = _pickRate(rule, lineTotal, l.qty);
    if (rule.type == TaxRuleType.slabByUnitValue && lineTotal != w.gross) {
      final undiscounted = _pickRate(rule, w.gross, l.qty);
      if (undiscounted.rateBp != pick.rateBp) warnings.add('SLAB_CHANGED_BY_DISCOUNT:${l.key}');
    }
    if (pick.deadBand) warnings.add('DEAD_BAND:${l.key}');
    if (pick.nearBoundary) warnings.add('NEAR_SLAB_BOUNDARY:${l.key}');

    final cessBp = rule.type == TaxRuleType.exempt || rule.type == TaxRuleType.nil ? 0 : rule.cessBp;
    final denom = _bp + BigInt.from(pick.rateBp) + BigInt.from(cessBp);
    final taxable = divRoundHalfUp(BigInt.from(lineTotal) * _bp, denom);
    final tax = lineTotal - taxable;
    final cessCalc = divRoundHalfUp(BigInt.from(taxable) * BigInt.from(cessBp), _bp);
    final cess = cessCalc < tax ? cessCalc : tax;
    final gst = tax - cess;
    final cgst = interState ? 0 : gst ~/ 2;
    outLines.add(
      _line(
        w,
        lineTotal,
        ruleCode,
        pick.rateBp,
        cessBp,
        taxable,
        cgst,
        interState ? 0 : gst - cgst,
        interState ? gst : 0,
        cess,
        tax,
      ),
    );
  }

  // 5. Totals and round-off.
  int sum(int Function(BillLineResult) f) => outLines.fold<int>(0, (a, x) => a + f(x));
  final subtotal = sum((x) => x.lineTotalPaise);
  final grand = input.roundOff == RoundOffMode.nearestRupee ? roundToRupee(subtotal) : subtotal;
  final lineDisc = sum((x) => x.lineDiscountPaise);
  final offerDisc = sum((x) => x.offerSharePaise);
  final billDisc = sum((x) => x.billDiscountSharePaise);
  final totals = BillTotals._(
    grossPaise: sum((x) => x.grossPaise),
    lineDiscountPaise: lineDisc,
    offerDiscountPaise: offerDisc,
    billDiscountPaise: billDisc,
    discountPaise: lineDisc + offerDisc + billDisc,
    taxablePaise: sum((x) => x.taxablePaise),
    cgstPaise: sum((x) => x.cgstPaise),
    sgstPaise: sum((x) => x.sgstPaise),
    igstPaise: sum((x) => x.igstPaise),
    cessPaise: sum((x) => x.cessPaise),
    taxPaise: sum((x) => x.taxPaise),
    subtotalPaise: subtotal,
    roundOffPaise: grand - subtotal,
    grandTotalPaise: grand,
  );

  // 6. Tax summary by (rate, cess), ascending. Empty for bills of supply.
  final taxSummary = <TaxSummaryRow>[];
  if (regular) {
    final groups = <String, TaxSummaryRow>{};
    for (final x in outLines) {
      final g = groups.putIfAbsent(
        '${x.ratePercent}|${x.cessPercent}',
        () => TaxSummaryRow._(x.ratePercent, x.cessPercent),
      );
      g.taxablePaise += x.taxablePaise;
      g.cgstPaise += x.cgstPaise;
      g.sgstPaise += x.sgstPaise;
      g.igstPaise += x.igstPaise;
      g.cessPaise += x.cessPaise;
    }
    taxSummary.addAll(
      groups.values.toList()..sort((a, b) {
        final byRate = a.ratePercent.compareTo(b.ratePercent);
        return byRate != 0 ? byRate : a.cessPercent.compareTo(b.cessPercent);
      }),
    );
  }

  return BillResult._(
    docType: regular ? 'INV' : 'BOS',
    heading: input.scheme == TaxScheme.composition ? compositionHeading : null,
    interState: interState,
    placeOfSupplyStateCode: _nonEmpty(buyer) ?? input.storeStateCode,
    lines: List.unmodifiable(outLines),
    totals: totals,
    taxSummary: List.unmodifiable(taxSummary),
    warnings: List.unmodifiable(warnings),
  );
}

BillLineResult _line(
  _Work w,
  int lineTotal,
  String? ruleCode,
  int rateBp,
  int cessBp,
  int taxable,
  int cgst,
  int sgst,
  int igst,
  int cess,
  int tax,
) {
  final l = w.src;
  return BillLineResult._(
    key: l.key,
    qty: l.qty,
    unitPricePaise: l.unitPricePaise,
    mrpPaise: l.mrpPaise,
    grossPaise: w.gross,
    lineDiscountPaise: w.lineDiscount,
    offerSharePaise: w.offerShare,
    billDiscountSharePaise: w.billShare,
    lineTotalPaise: lineTotal,
    ruleCode: ruleCode,
    ratePercent: _percentOf(rateBp),
    cessPercent: _percentOf(cessBp),
    taxablePaise: taxable,
    cgstPaise: cgst,
    sgstPaise: sgst,
    igstPaise: igst,
    cessPaise: cess,
    taxPaise: tax,
  );
}
