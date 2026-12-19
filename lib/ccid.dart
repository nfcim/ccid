import 'dart:async';

import 'package:flutter/foundation.dart';

import 'ccid_platform_interface.dart';

enum CcidSlotState { unknown, unavailable, absent, probing, present, mute }

/// A snapshot of one physical slot. Generation is local to an open reader.
class CcidSlotStatus {
  final String reader;
  final CcidSlotState state;
  final int generation;
  final Uint8List? atr;

  bool get cardPresent => state == CcidSlotState.present;

  CcidSlotStatus(this.reader, this.state, this.generation, [Uint8List? atr])
      : atr = atr == null ? null : Uint8List.fromList(atr).asUnmodifiableView();
}

class Ccid {
  static final _owners = <String, CcidReader>{};

  Future<List<String>> listReaders() => CcidPlatform.instance.listReaders();

  /// Each listener gets the initial list, then changes. Never opens a device.
  Stream<List<String>> get readers => CcidPlatform.instance.readers;

  /// Open a reader even if its slot is empty. Release it with [CcidReader.close].
  Future<CcidReader> openReader(String reader) async {
    if (_owners.containsKey(reader)) throw StateError('Reader already open');
    final owner = CcidReader._(reader, CcidPlatform.instance);
    _owners[reader] = owner;
    try {
      await owner._platform.openReader(reader, owner._update);
      if (owner._status == null) throw StateError('Missing initial slot state');
      return owner;
    } catch (_) {
      _owners.remove(reader);
      rethrow;
    }
  }

  /// Legacy one-shot connection. Disconnect it before opening the reader.
  Future<CcidCard> connect(String reader) async {
    if (_owners.containsKey(reader)) throw StateError('Reader already open');
    final owner = CcidReader._(reader, CcidPlatform.instance, legacy: true);
    _owners[reader] = owner;
    try {
      return await owner.connect();
    } catch (_) {
      _owners.remove(reader);
      rethrow;
    }
  }
}

/// Keeps the reader open across card removals. Operations are serialized per
/// reader. A slot event invalidates outstanding work before releasing handles.
class CcidReader {
  CcidReader._(this.name, this._platform, {bool legacy = false})
      : _legacy = legacy;

  final String name;
  final CcidPlatform _platform;
  final bool _legacy;
  final _events = StreamController<CcidSlotStatus>.broadcast();
  CcidSlotStatus? _status;
  CcidCard? _active;
  Future<void> _tail = Future.value();
  Future<void>? _closing;
  bool _bound = false;

  /// Includes the latest snapshot on every subscription.
  Stream<CcidSlotStatus> get statusStream => Stream.multi((sink) {
        if (_closing != null) {
          sink.close();
          return;
        }
        sink.add(_status!);
        final sub = _events.stream
            .listen(sink.add, onError: sink.addError, onDone: sink.close);
        sink.onCancel = sub.cancel;
      }, isBroadcast: true);

  Future<CcidSlotStatus> getStatus() async {
    if (_closing != null) throw StateError('Reader closed');
    return _status!;
  }

  Future<T> _run<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  void _update(CcidSlotState state, Uint8List? atr, bool replaced) {
    if (_closing != null) return;
    final old = _status;
    if (old?.state == CcidSlotState.unavailable) return;
    // Some backends publish the ATR only after powering the card.
    final atrChanged =
        old?.atr != null && atr != null && !listEquals(old?.atr, atr);
    final changed = replaced || atrChanged || old?.state != state;
    if (!changed && listEquals(old?.atr, atr)) return;
    if (changed && _active != null) {
      _active = null;
      _run(_release).catchError((Object e, StackTrace stack) {
        if (!_events.isClosed) _events.addError(e, stack);
      });
    }
    final generation = (old?.generation ?? 0) + (changed ? 1 : 0);
    _status = CcidSlotStatus(name, state, generation, atr);
    _events.add(_status!);
  }

  Future<CcidCard> connect() {
    final generation = _status?.generation;
    return _run(() async {
      if (_closing != null ||
          _active != null ||
          (!_legacy &&
              (_status?.generation != generation ||
                  _status?.cardPresent != true))) {
        throw StateError('Reader is busy or card is no longer present');
      }
      if (_bound) await _release();
      final card = await _platform.connect(name);
      _bound = true;
      if (_closing != null || generation != _status?.generation) {
        await _release();
        throw StateError('Card changed during connection');
      }
      card._owner = this;
      _active = card;
      return card;
    });
  }

  Future<void> _release() async {
    if (!_bound) return;
    await _platform.disconnect(name);
    _bound = false;
  }

  Future<void> _disconnect(CcidCard card) {
    if (!identical(card, _active)) return Future.value();
    _active = null;
    return _legacy ? close() : _run(_release);
  }

  Future<void> close() => _closing ??= _run(() async {
        _active = null;
        try {
          await _release();
        } finally {
          try {
            if (!_legacy) await _platform.closeReader(name);
          } finally {
            Ccid._owners.remove(name);
            unawaited(_events.close());
          }
        }
      });
}

class CcidCard {
  final String reader;
  CcidReader? _owner;
  CcidCard(this.reader);

  Future<String?> transceive(String capdu) {
    final owner = _owner;
    if (owner == null) {
      if (Ccid._owners.containsKey(reader)) {
        return Future.error(StateError('Use the connected card handle'));
      }
      return CcidPlatform.instance.transceive(reader, capdu);
    }
    void check() {
      if (owner._closing != null || !identical(owner._active, this)) {
        throw StateError('Card connection expired');
      }
    }

    return owner._run(() async {
      check();
      final result = await owner._platform.transceive(reader, capdu);
      check();
      return result;
    });
  }

  Future<void> disconnect() {
    final owner = _owner;
    if (owner != null) return owner._disconnect(this);
    if (Ccid._owners.containsKey(reader)) return Future.value();
    return CcidPlatform.instance.disconnect(reader);
  }
}
