import 'dart:async';

import 'package:ccid/ccid.dart';
import 'package:flutter/material.dart';

void main() => runApp(const MyApp());

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Smart Card Transceiver',
        theme: ThemeData(colorSchemeSeed: Colors.indigo),
        home: const MyHomePage(),
      );
}

class MyHomePage extends StatefulWidget {
  const MyHomePage({super.key});

  @override
  State<MyHomePage> createState() => _MyHomePageState();
}

class _MyHomePageState extends State<MyHomePage> {
  final _ccid = Ccid();
  final _command = TextEditingController();
  String? _response;
  StreamSubscription<List<String>>? _devices;
  StreamSubscription<CcidSlotStatus>? _slots;
  List<String> _names = [];
  String? _selected;
  CcidReader? _reader;
  CcidSlotStatus? _status;
  CcidCard? _card;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _watch();
  }

  void _watch() {
    _devices?.cancel();
    _devices = _ccid.readers.listen((names) {
      if (!mounted) return;
      setState(() {
        _names = names;
        if (!names.contains(_selected)) {
          _selected = names.isEmpty ? null : names.first;
        }
      });
    }, onError: _showError);
  }

  void _showError(Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(error.toString())));
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      _showError(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _open() async {
    final reader = await _ccid.openReader(_selected!);
    if (!mounted) return reader.close();
    _reader = reader;
    _slots = reader.statusStream.listen((status) {
      if (!mounted || _reader != reader) return;
      setState(() {
        if (_status?.generation != status.generation) {
          _card = null;
          _response = null;
          _command.clear();
        }
        _status = status;
      });
      if (status.state == CcidSlotState.unavailable) {
        unawaited(_close().catchError(_showError));
      }
    }, onError: _showError);
  }

  Future<void> _close() async {
    final reader = _reader;
    _reader = null;
    _card = null;
    _status = null;
    _response = null;
    _command.clear();
    unawaited(_slots?.cancel());
    await reader?.close();
    if (mounted) setState(() {});
  }

  Future<void> _toggleCard() async {
    final card = _card;
    if (card == null) {
      final reader = _reader!;
      final connected = await reader.connect();
      if (mounted && _reader == reader) _card = connected;
    } else {
      _card = null;
      _response = null;
      _command.clear();
      await card.disconnect();
    }
  }

  Future<void> _send() async {
    final command = _command.text.replaceAll(RegExp(r'\s'), '');
    if (command.length.isOdd || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(command)) {
      _showError('Enter a command in hexadecimal.');
      return;
    }
    _response = null;
    final card = _card!;
    final response = await card.transceive(command);
    if (mounted && identical(card, _card)) _response = response;
  }

  @override
  void dispose() {
    _devices?.cancel();
    unawaited(_close().catchError(_showError));
    _command.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final open = _reader != null;
    final atr =
        _status?.atr?.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
    return Scaffold(
      appBar: AppBar(title: const Text('Smart Card Transceiver'), actions: [
        IconButton(
            onPressed: _watch,
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh)),
      ]),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        DropdownButton<String>(
          isExpanded: true,
          hint: const Text('No readers available'),
          value: _selected,
          items: _names
              .map((name) => DropdownMenuItem(
                  value: name,
                  child: Text(name, overflow: TextOverflow.ellipsis)))
              .toList(),
          onChanged:
              open || _busy ? null : (name) => setState(() => _selected = name),
        ),
        Wrap(spacing: 8, children: [
          FilledButton(
            onPressed: _busy || (!open && _selected == null)
                ? null
                : () => _run(open ? _close : _open),
            child: Text(open ? 'Close reader' : 'Open reader'),
          ),
          OutlinedButton(
            onPressed: _busy || _status?.cardPresent != true
                ? null
                : () => _run(_toggleCard),
            child: Text(_card == null ? 'Connect' : 'Disconnect'),
          ),
        ]),
        const SizedBox(height: 16),
        Text('Slot  ·  ${_status?.state.name ?? "closed"}'),
        SelectableText('ATR  ·  ${atr ?? "—"}'),
        const Divider(height: 32),
        TextField(
            controller: _command,
            decoration: const InputDecoration(labelText: 'C-APDU (hex)')),
        const SizedBox(height: 12),
        FilledButton(
            onPressed: _busy || _card == null ? null : () => _run(_send),
            child: const Text('Send APDU')),
        const SizedBox(height: 20),
        if (_response != null) SelectableText('R-APDU  $_response'),
      ]),
    );
  }
}
