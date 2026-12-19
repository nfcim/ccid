import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dart_pcsc/dart_pcsc.dart';
import 'package:ffi/ffi.dart';

import '../ccid.dart';
import '../ccid_platform_interface.dart';

// dart_pcsc 2.0.2 exposes waitForCard but no removal or ATR events. Keep
// monitoring separate from the context used for APDUs. Windows uses DWORD
// (32 bits), pcsc-lite uses unsigned long. Only one struct is ever passed.
final class _ReaderState extends Struct {
  external Pointer<Utf8> reader;
  external Pointer<Void> userData;
  @UnsignedLong()
  external int current;
  @UnsignedLong()
  external int event;
  @UnsignedLong()
  external int length;
  @Array(36)
  external Array<Uint8> atr;
}

final _library = DynamicLibrary.open(
    Platform.isWindows ? 'winscard.dll' : 'libpcsclite.so.1');
final _establish = _library.lookupFunction<
    Long Function(UnsignedLong, Pointer<Void>, Pointer<Void>, Pointer<IntPtr>),
    int Function(int, Pointer<Void>, Pointer<Void>,
        Pointer<IntPtr>)>('SCardEstablishContext');
final _release =
    _library.lookupFunction<Long Function(IntPtr), int Function(int)>(
        'SCardReleaseContext');
final _wait =
    _library.lookupFunction<
            Long Function(
                IntPtr, UnsignedLong, Pointer<_ReaderState>, UnsignedLong),
            int Function(int, int, Pointer<_ReaderState>, int)>(
        Platform.isWindows ? 'SCardGetStatusChangeA' : 'SCardGetStatusChange');

Future<int> _open() => Isolate.run(() => using((arena) {
      final handle = arena<IntPtr>();
      final rc = _establish(Scope.user.value, nullptr, nullptr, handle);
      if (rc != 0) throw CardException(rc.toUnsigned(32));
      return handle.value;
    }));

Future<void> _close(int context) => Isolate.run(() {
      _release(context);
    });

typedef _Snapshot = ({int flags, Uint8List? atr});

Future<_Snapshot?> _next(int context, String reader, int current) =>
    Isolate.run(() => using((arena) {
          final state = arena<_ReaderState>();
          state.ref.reader = reader.toNativeUtf8(allocator: arena);
          state.ref.current = current;
          // A bounded native wait also bounds shutdown on drivers without cancel.
          final rc = _wait(context, 750, state, 1).toUnsigned(32);
          if (rc == 0x8010000a) return null; // SCARD_E_TIMEOUT
          if (rc != 0) throw CardException(rc);
          final size = state.ref.length;
          final atr = size > 0 && size <= 36
              ? Uint8List.fromList(List.generate(size, (i) => state.ref.atr[i]))
              : null;
          return (
            flags: state.ref.event & ~2,
            atr: atr
          ); // clear SCARD_STATE_CHANGED
        }));

CcidSlotState pcscSlotState(int flags) {
  if (flags & 0x0c != 0) return CcidSlotState.unavailable;
  if (flags & 0x10 != 0) return CcidSlotState.absent;
  if (flags & 0x200 != 0) return CcidSlotState.mute;
  if (flags & 0x20 != 0) return CcidSlotState.present;
  return CcidSlotState.unknown;
}

class PcscMonitor {
  final String reader;
  final SlotUpdate update;
  PcscMonitor(this.reader, this.update);

  bool _closed = false;
  final _ready = Completer<void>();
  late final Future<void> _done;

  Future<void> start() {
    _done = _monitor();
    return _ready.future;
  }

  Future<void> close() {
    _closed = true;
    return _done;
  }

  Future<void> _monitor() async {
    int? context;
    try {
      context = await _open();
      int previous = 0;
      while (!_closed) {
        final next = await _next(context, reader, previous);
        if (_closed) break;
        if (next == null) {
          if (!_ready.isCompleted) throw TimeoutException('No slot snapshot');
          continue;
        }
        final state = pcscSlotState(next.flags);
        // The high word counts insertions/removals, including a fast swap
        // between two PRESENT snapshots. INUSE alone is our own SCardConnect.
        final replaced = (previous >> 16) != (next.flags >> 16);
        update(
            state, state == CcidSlotState.present ? next.atr : null, replaced);
        previous = next.flags;
        if (!_ready.isCompleted) _ready.complete();
        if (state == CcidSlotState.unavailable) break;
      }
    } catch (error, stack) {
      if (!_ready.isCompleted) {
        _ready.completeError(error, stack);
      } else if (!_closed) {
        update(CcidSlotState.unavailable, null, true);
      }
    } finally {
      if (context != null) await _close(context);
    }
  }
}

/// Watch the PC/SC PnP pseudo-reader. Re-enumerate on a notification, and
/// periodically when the resource manager cannot report PnP changes.
Stream<List<String>> pcscReaders(Future<List<String>> Function() list) async* {
  const pnp = r'\\?PnP?\Notification';
  final context = await _open();
  try {
    var previous = 0;
    var supported = true;
    var timeouts = 0;
    yield await list();
    while (true) {
      if (supported) {
        try {
          final event = await _next(context, pnp, previous);
          if (event == null) {
            if (++timeouts < 4) continue;
          } else {
            supported = event.flags & 0x0c == 0;
            previous = event.flags;
            // Windows may immediately return with no PnP counter.
            if (previous == 0) {
              await Future<void>.delayed(const Duration(milliseconds: 100));
            }
          }
        } on CardException {
          supported = false;
        }
      } else {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      timeouts = 0;
      yield await list();
    }
  } finally {
    await _close(context);
  }
}
