import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'ccid.dart';
import 'ccid_platform_interface.dart';

/// An implementation of [CcidPlatform] that uses method channels.
class MethodChannelCcid extends CcidPlatform {
  /// The method channel used to interact with the native platform.
  @visibleForTesting
  final methodChannel = const MethodChannel('ccid');

  final _watches = <String, ({int id, SlotUpdate update})>{};
  int _nextId = 0;

  MethodChannelCcid() {
    methodChannel.setMethodCallHandler((call) async {
      if (call.method == 'slotStatus') _status(call.arguments as Map);
      if (call.method == 'readersChanged') {
        _lists.add(List<String>.unmodifiable(call.arguments as List));
      }
    });
  }

  late final StreamController<List<String>> _lists =
      StreamController<List<String>>.broadcast(
    onListen: () => methodChannel
        .invokeMethod<void>('watchReaders')
        .catchError((Object e) => _lists.addError(e)),
    onCancel: () => methodChannel.invokeMethod<void>('unwatchReaders'),
  );

  @override
  Stream<List<String>> get readers => Stream<List<String>>.multi((sink) {
        var changed = false;
        final subscription = _lists.stream.listen((list) {
          changed = true;
          sink.add(list);
        }, onError: sink.addError);
        sink.onCancel = subscription.cancel;
        listReaders().then((list) {
          if (!changed) sink.add(list);
        }, onError: sink.addError);
      }).distinct(listEquals);

  void _status(Map data) {
    final watch = _watches[data['reader']];
    if (watch == null || watch.id != data['id']) return;
    watch.update(CcidSlotState.values.byName(data['state'] as String),
        data['atr'] as Uint8List?, data['replaced'] == true);
  }

  @override
  Future<void> openReader(String reader, SlotUpdate update) async {
    final id = ++_nextId;
    _watches[reader] = (id: id, update: update);
    try {
      final initial = await methodChannel.invokeMapMethod<String, dynamic>(
          'openReader', {'reader': reader, 'id': id});
      _status(initial!);
    } catch (_) {
      _watches.remove(reader);
      rethrow;
    }
  }

  @override
  Future<void> closeReader(String reader) async {
    final watch = _watches.remove(reader);
    if (watch != null) {
      await methodChannel.invokeMethod<void>(
          'closeReader', {'reader': reader, 'id': watch.id});
    }
  }

  @override
  Future<List<String>> listReaders() async {
    final result = await methodChannel.invokeListMethod<String>('listReaders');
    return result ?? [];
  }

  @override
  Future<CcidCard> connect(String reader) {
    return _cardCall('connect', reader).then((_) => CcidCard(reader));
  }

  @override
  Future<String?> transceive(String reader, String capdu) async {
    final result = await methodChannel
        .invokeMethod<String>('transceive', <String, dynamic>{
      'reader': reader,
      'capdu': capdu,
      if (_watches[reader] case final watch?) 'id': watch.id,
    });
    return result;
  }

  Future<void> _cardCall(String method, String reader) {
    final watch = _watches[reader];
    if (watch == null || defaultTargetPlatform != TargetPlatform.android) {
      return methodChannel.invokeMethod<void>(method, reader);
    }
    return methodChannel.invokeMethod<void>('${method}Watched', {
      'reader': reader,
      'id': watch.id,
    });
  }

  @override
  Future<void> disconnect(String reader) => _cardCall('disconnect', reader);
}
