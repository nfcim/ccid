import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'ccid.dart';
import 'ccid_method_channel.dart';
import 'ccid_pcsc.dart';

typedef SlotUpdate = void Function(
    CcidSlotState state, Uint8List? atr, bool replaced);

abstract class CcidPlatform extends PlatformInterface {
  /// Constructs a CcidPlatform.
  CcidPlatform() : super(token: _token);

  static final Object _token = Object();

  static final CcidPlatform _methodChannelInstance = MethodChannelCcid();

  static final CcidPlatform _pcscInstance = PcscCcid();

  static CcidPlatform get instance => switch (defaultTargetPlatform) {
        TargetPlatform.windows || TargetPlatform.linux => _pcscInstance,
        _ => _methodChannelInstance,
      };

  Stream<List<String>> get readers;
  Future<void> openReader(String reader, SlotUpdate update);
  Future<void> closeReader(String reader);
  Future<List<String>> listReaders();
  Future<String?> transceive(String reader, String capdu);
  Future<CcidCard> connect(String reader);
  Future<void> disconnect(String reader);
}
