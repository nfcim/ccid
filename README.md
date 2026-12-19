# ccid

[![pub version](https://img.shields.io/pub/v/ccid)](https://pub.dev/packages/ccid)
[![Build Example App](https://github.com/nfcim/ccid/actions/workflows/example-app.yaml/badge.svg)](https://github.com/nfcim/ccid/actions/workflows/example-app.yaml)

A Flutter plugin for reading and writing smart cards using the CCID protocol with PC/SC-like APIs.

## Using an external reader

Listen to `Ccid().readers` for the initial list of reader names and subsequent
changes. Let the user choose a reader. Opening an empty slot starts monitoring
without sending an APDU.

```dart
Future<void> useReader(String name, Future<void> Function(CcidCard) read) async {
  final reader = await Ccid().openReader(name);
  try {
    final status = await reader.statusStream.firstWhere((s) =>
        s.cardPresent || s.state == CcidSlotState.unavailable);
    if (!status.cardPresent) return;
    final card = await reader.connect();
    try {
      await read(card);
    } finally {
      await card.disconnect();
    }
  } finally {
    await reader.close();
  }
}
```

Each listener receives the latest snapshot. `getStatus()` returns the latest
observed state. The ATR may only become available after connection. Keep
the reader open to handle subsequent insertions. Close and reopen after
`unavailable`. An observed removal, reset or replacement expires the previous
card handle. Never replay a failed write. Check the card identity again before
using saved credentials, especially on polling-only readers that can miss a
rapid swap.

For a single connection to an inserted card, use `Ccid().connect(name)`.
Disconnect the card before opening the same reader again.

Run `flutter run` in `example/` to inspect the current slot and ATR. Choose
**Open reader**, place a card on the reader and press **Connect**. The example
sends a command only when you press **Send APDU**.

## Platform requirements

- **Android** uses USB host mode and slot zero of a T=1 CCID interface. Opening
  the reader may request USB permission. The plugin uses Interrupt IN and
  falls back to polling the slot every 500 ms.
- **iOS and macOS** require a reader supported by CryptoTokenKit. Enable
  `com.apple.security.smartcard` in both macOS entitlement files. iOS needs
  no additional entitlement for external readers. If a session cannot start
  within 10 seconds, the call fails with `BEGIN_SESSION_TIMEOUT`.
- **Windows** uses the system PC/SC service.
- **Linux** needs pcsc-lite, a running pcscd service and a compatible driver.
  On Debian or Ubuntu install `pcscd libpcsclite1 libccid`. On Fedora install
  `pcsc-lite ccid`. See the [pcsc-lite permission guide](https://github.com/LudovicRousseau/PCSC/blob/master/doc/README.polkit)
  if the service denies access.
