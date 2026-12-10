// The same fixture cases, compiled to JavaScript and run in a browser: the PWA
// prices offline bills with this build, where `int` is a JS number. The file
// is read by a VM-side hybrid isolate (browsers have no dart:io).
//
//   dart test -p chrome
@TestOn('browser')
library;

import 'dart:convert';

import 'package:test/test.dart';

import 'support/fixture.dart';

void main() {
  test('every fixture case gives the same output as the JS engine', () async {
    final channel = spawnHybridUri('/test/support/fixture_hybrid.dart');
    final text = await channel.stream.first as String;
    final fixture = jsonDecode(text) as Fixture;
    final cases = casesOf(fixture);
    expect(cases.length, greaterThanOrEqualTo(200));

    final failures = <String>[];
    for (final c in cases) {
      final got = runCase(fixture, c);
      if (!jsonEquals(got, expectedOf(c))) {
        failures.add('${c['id']}: got ${jsonEncode(got)}');
      }
    }
    expect(failures, isEmpty);
  });
}
