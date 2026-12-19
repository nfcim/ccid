import 'dart:async';

import 'package:ccid/ccid.dart';
import 'package:ccid_example/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('ccid');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <String>[];
  late int id;
  Completer<String>? pending;

  Future<void> slot(String state, {int? watch, bool replaced = false}) async {
    await messenger.handlePlatformMessage(
        'ccid',
        channel.codec.encodeMethodCall(MethodCall('slotStatus', {
          'reader': 'Test reader',
          'id': watch ?? id,
          'state': state,
          'replaced': replaced,
        })),
        (_) {});
  }

  setUp(() {
    calls.clear();
    pending = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method.replaceFirst('Watched', ''));
      if (call.method == 'listReaders') return ['Test reader'];
      if (call.method == 'openReader') {
        id = call.arguments['id'] as int;
        return {'reader': 'Test reader', 'id': id, 'state': 'absent'};
      }
      if (call.method == 'transceive') return pending?.future ?? '9000';
      return null;
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  testWidgets('empty reader stays open across removal and reinsert',
      (tester) async {
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(calls, isNot(contains('openReader')));
    await tester.tap(find.text('Open reader'));
    await tester.pumpAndSettle();
    expect(tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
        isNull);
    await slot('present');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '00 84 00 00 08');
    await tester.tap(find.text('Send APDU'));
    await tester.pumpAndSettle();
    expect(find.textContaining('9000'), findsOneWidget);
    await slot('absent');
    await tester.pumpAndSettle();
    expect(calls.last, 'disconnect');
    expect(find.textContaining('9000'), findsNothing);
    await slot('present');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(calls.where((e) => e == 'connect'), hasLength(2));
    await tester.tap(find.text('Close reader'));
    await tester.pumpAndSettle();
    expect(calls.last, 'closeReader');
  });

  test('a fast swap drops the in-flight response and blocks queued APDUs',
      () async {
    final api = Ccid();
    final reader = await api.openReader('Test reader');
    addTearDown(reader.close);
    await slot('present');
    final old = await reader.connect();
    pending = Completer<String>();
    final first = expectLater(old.transceive('0084000008'), throwsStateError);
    final queued = expectLater(old.transceive('0084000008'), throwsStateError);
    await Future<void>.delayed(Duration.zero);
    await slot('present', replaced: true);
    pending!.complete('9000');
    await Future.wait([first, queued]);
    expect(calls.where((e) => e == 'transceive'), hasLength(1));
    final current = await reader.connect();
    await old.disconnect();
    await expectLater(old.transceive('0084000008'), throwsStateError);
    expect(await current.transceive('0084000008'), '9000');
    expect(calls.where((e) => e == 'disconnect'), hasLength(1));
  });

  test(
      'a delayed removal from a closed watch cannot invalidate a reopened slot',
      () async {
    final api = Ccid();
    final first = await api.openReader('Test reader');
    final previous = id;
    await first.close();
    final reader = await api.openReader('Test reader');
    addTearDown(reader.close);
    await slot('present');
    final card = await reader.connect();
    await slot('unavailable', watch: previous);
    expect(await card.transceive('0084000008'), '9000');
    await slot('unavailable');
    await expectLater(card.transceive('0084000008'), throwsStateError);
  });
}
