import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/providers/tracker_name_store.dart';

void main() {
  test('serialize/parse round-trip, including special characters', () {
    final names = <String, String>{
      'ecceb7e8': 'Rocket A',
      '11223344': 'Alpha = Beta #1\nsecond line',
    };
    final text = TrackerNameStore.serialize(names);
    expect(text, contains('# SimpleTracker tracker names'));
    expect(TrackerNameStore.parse(text), names);
  });

  test('parse skips comments, blanks and malformed lines', () {
    final parsed = TrackerNameStore.parse([
      '# SimpleTracker tracker names',
      '',
      'aaaaaaaa=Rocket',
      'no-separator',
      '=nameless',
      'bbbbbbbb=',
      'bad%zz=name',
    ].join('\n'));
    expect(parsed, {'aaaaaaaa': 'Rocket'});
  });

  test('load/save round-trip through an injected file', () async {
    final dir = await Directory.systemTemp.createTemp('tracker-names');
    addTearDown(() => dir.delete(recursive: true));
    final store = TrackerNameStore(
      fileFactory: () async => File('${dir.path}/names.properties'),
    );

    expect(await store.load(), isEmpty);
    await store.save({'aaaaaaaa': 'Rocket A', 'bbbbbbbb': 'Bravo'});
    expect(await store.load(), {
      'aaaaaaaa': 'Rocket A',
      'bbbbbbbb': 'Bravo',
    });
  });
}
