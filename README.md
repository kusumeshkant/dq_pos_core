# dq_pos_core

Shared POS maths for DQ, in pure Dart (no Flutter). It runs unchanged on the Dart VM, on Android and compiled to JavaScript in the staff PWA. Spec: TRD 19 §4.2.3, module 04 (tax), 05 (numbers).

| File | What it does |
|---|---|
| `lib/money.dart` | Integer-paise helpers: `toPaise`, `formatPaise`, `formatInr` (₹1,23,456.00), `divRoundHalfUp`, `allocateProportionally` (largest remainder), `roundToRupee`, `percentToBasisPoints`. Port of de_backend `src/utils/money.js`. |
| `lib/tax_engine.dart` | GST engine `computeBill`, `checkUnitPrice`, `resolveRule`. Port of de_backend `src/services/taxEngine.js` (same `taxEngineVersion`). |
| `lib/invoice_number.dart` | `C1I/2627/000123` numbers (`DocumentNumber`, `formatDocumentNumber`), `financialYear` and `istBusinessDay` in IST. |
| `lib/cart_math.dart` | `percentOfPaise`, `allocateDiscount`, `lineGrossPaise`, `changeDuePaise`: the same rounding as the engine, for previews in the cart. |

Import everything with `package:dq_pos_core/dq_pos_core.dart`.

## Use from an app

```yaml
dependencies:
  dq_pos_core:
    git:
      url: https://github.com/kusumeshkant/dq_pos_core.git
      ref: v0.1.0
```

Online, bill totals come from the server's `quoteCart`. This engine is for offline billing and previews, and gives the same paise as the server.

## The fixture contract

`fixtures/tax_cases.json` is a byte-for-byte copy of de_backend `tests/fixtures/tax_cases.json`. `test/fixtures_test.dart` (VM) and `test/fixtures_web_test.dart` (Chrome) run every case and compare the full engine output. The CI job `fixture-diff` fails when the file differs from the backend's copy on `develop`.

To change the tax algorithm: change the JS engine and the fixture in de_backend first, then copy the fixture here byte for byte (`git show origin/develop:tests/fixtures/tax_cases.json > fixtures/tax_cases.json`), port the change, bump `taxEngineVersion` to match, and tag a new version.

## Develop

```sh
dart pub get
dart format -l 120 lib test
dart analyze --fatal-infos
dart test -p vm
dart test -p chrome
```
