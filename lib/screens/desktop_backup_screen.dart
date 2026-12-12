import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:pointycastle/export.dart' show InvalidCipherTextException;

import '../models/vaulted_file.dart';
import '../providers/vault_providers.dart';
import '../services/desktop_link/restore_controller.dart';
import '../services/desktop_link/transfer_client.dart';
import '../services/desktop_link/usb_link.dart';
import '../services/vault_service.dart';
import '../themes/app_colors.dart';
import '../widgets/pairing_qr_scanner.dart';

/// Desktop backup screen, flipped architecture (P6.1r).
///
/// The desktop's latchd web UI generates a one-time pairing code (QR +
/// address + code) while its receiver is open. This screen accepts that
/// code two equal ways, scanning the QR or typing the address and code,
/// confirms what will be sent, and pushes the as-stored vault to the
/// computer: key bundle first, missing blobs, manifest last. Centered
/// max-width flat list layout so the screen looks identical on phones
/// and tablets.
class DesktopBackupScreen extends ConsumerStatefulWidget {
  const DesktopBackupScreen({super.key});

  @override
  ConsumerState<DesktopBackupScreen> createState() =>
      _DesktopBackupScreenState();
}

enum _Mode {
  choose,
  scan,
  manual,
  usb,
  checking,
  confirm,
  preparing,
  sending,
  done,
  error
}

enum _Flow { push, restore }

class _DesktopBackupScreenState extends ConsumerState<DesktopBackupScreen> {
  _Mode _mode = _Mode.choose;
  _Flow _flow = _Flow.push;
  String? _error;
  String? _errorTitle;

  Uri? _base;
  String? _token;
  ReceiverInfo? _receiver;
  RestoreSourceInfo? _source;
  DesktopPushProgress? _progress;
  DesktopPushReport? _report;
  RestoreProgress? _rprogress;
  DesktopRestoreReport? _rreport;
  bool _cancelled = false;
  bool _enteredViaUsb = false;
  bool _usbFound = false;
  PairingKeepalive? _keepalive;

  final _addrCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();
  MobileScannerController? _scanner;
  String? _lastCode;
  DateTime _lastCodeAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void dispose() {
    _stopKeepalive();
    _teardownScanner();
    _addrCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  void _stopKeepalive() {
    _keepalive?.stop();
    _keepalive = null;
  }

  // Camera lifecycle: the controller exists only while the scan body is on
  // screen. Disposal happens a frame later so the MobileScanner widget is
  // unmounted first.
  void _teardownScanner() {
    final scanner = _scanner;
    if (scanner == null) return;
    _scanner = null;
    WidgetsBinding.instance.addPostFrameCallback((_) => scanner.dispose());
  }

  void _enterScan() {
    _teardownScanner();
    _scanner = MobileScannerController(
      formats: const [BarcodeFormat.qrCode],
      cameraResolution: const Size(1920, 1080),
      autoZoom: true,
    );
    setState(() => _mode = _Mode.scan);
  }

  void _enterManual() {
    _teardownScanner();
    setState(() => _mode = _Mode.manual);
  }

  void _startUsb() {
    setState(() {
      _enteredViaUsb = true;
      _usbFound = false;
      _cancelled = false;
      _error = null;
      _mode = _Mode.usb;
    });
    _connectUsb();
  }

  // Tap-to-approve USB: probe the cable for a latchd session, wait for
  // Allow on the computer, then join the normal check/confirm flow with
  // the received token. Nothing typed.
  Future<void> _connectUsb() async {
    final link = UsbLink();
    try {
      final label = await UsbLink.deviceLabel();
      if (!mounted) return;
      final (base, token) = await link.connect(
        mode: _flow == _Flow.restore ? 'restore' : 'push',
        deviceLabel: label,
        onSessionFound: () {
          if (mounted) setState(() => _usbFound = true);
        },
        isCancelled: () => _cancelled,
      );
      if (!mounted) return;
      _beginSession(base, token);
    } on UsbCancelledException {
      // Backed out; _reset already moved on.
    } catch (e) {
      debugPrint('desktop backup: usb connect failed: $e');
      if (!mounted) return;
      setState(() {
        _errorTitle = 'USB connection failed';
        _error = _friendlyUsbError(e);
        _mode = _Mode.error;
      });
    } finally {
      link.close();
    }
  }

  String _friendlyUsbError(Object e) {
    if (e is UsbNoRouteException) {
      return 'No computer answered over USB.\n\n'
          'Check the cable is seated, USB debugging is on, and the adb '
          'reverse command from the desktop web UI ("On a USB cable '
          'instead of Wi-Fi?") is in place — `adb reverse --list` on the '
          'computer shows live routes.';
    }
    if (e is UsbDeniedException) {
      return 'Denied on the computer. Tap Connect via USB again if that '
          'was a mistake.';
    }
    if (e is UsbApprovalTimeoutException) {
      return 'Nobody tapped Allow in time. Tap Connect via USB again '
          'while you sit at the computer.';
    }
    if (e is UsbModeMismatchException) {
      return e.message;
    }
    return _friendlyError(e);
  }

  void _startPush() {
    setState(() => _flow = _Flow.push);
    _enterScan();
  }

  void _startRestore() {
    setState(() => _flow = _Flow.restore);
    _enterScan();
  }

  void _note(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _acceptCode(String raw) {
    final parsed = DesktopPushClient.parsePairingUrl(raw);
    if (parsed == null) {
      _note('That is not a Latch pairing link. It looks like '
          'http://192.168.1.24:39371/#…');
      return;
    }
    final (base, token) = parsed;
    _beginSession(base, token);
  }

  void _beginSession(Uri base, String token) {
    _base = base;
    _token = token;
    _receiver = null;
    _report = null;
    _cancelled = false;
    _teardownScanner();
    _check();
  }

  void _onDetect(BarcodeCapture capture) {
    final raw = capture.barcodes
        .map((b) => b.rawValue)
        .whereType<String>()
        .where((v) => v.startsWith('http'))
        .firstOrNull;
    if (raw == null || raw.isEmpty) return;
    final recent =
        DateTime.now().difference(_lastCodeAt) < const Duration(seconds: 3);
    if (recent && raw == _lastCode) return;
    _lastCode = raw;
    _lastCodeAt = DateTime.now();
    _acceptCode(raw);
  }

  Future<void> _check() async {
    setState(() => _mode = _Mode.checking);
    if (_flow == _Flow.restore) {
      final client = DesktopRestoreClient();
      try {
        final source = await client.check(base: _base!, token: _token!);
        if (!mounted) return;
        if (!source.isRestoreSession) {
          setState(() {
            _error = 'The computer is receiving a backup, not serving one. '
                'In the latchd web UI switch the session to "Restore to '
                'phone" and try again.';
            _mode = _Mode.error;
          });
          return;
        }
        if (!source.hasManifest) {
          setState(() {
            _error = 'The computer has no backup to restore. Make a backup '
                'first.';
            _mode = _Mode.error;
          });
          return;
        }
        setState(() {
          _source = source;
          _mode = _Mode.confirm;
        });
      } catch (e) {
        debugPrint('desktop backup: restore check failed: $e');
        if (!mounted) return;
        setState(() {
          _errorTitle = 'Pairing failed';
          _error = _friendlyError(e);
          _mode = _Mode.error;
        });
      } finally {
        client.close();
      }
      return;
    }
    final client = DesktopPushClient();
    try {
      final receiver = await client.check(base: _base!, token: _token!);
      if (!mounted) return;
      setState(() {
        _receiver = receiver;
        _mode = _Mode.confirm;
      });
    } catch (e) {
      debugPrint('desktop backup: check failed: $e');
      if (!mounted) return;
      setState(() {
        _errorTitle = 'Pairing failed';
        _error = _friendlyError(e);
        _mode = _Mode.error;
      });
    } finally {
      client.close();
    }
  }

  Future<void> _send() async {
    if (_flow == _Flow.restore) return _restore();
    setState(() => _mode = _Mode.preparing);
    // Hashing a large vault can outlast the receiver's idle timeout, so keep
    // the pairing session warm until the push finishes.
    _keepalive = PairingKeepalive(base: _base!, token: _token!)..start();
    final vault = ref.read(vaultServiceProvider);
    final crypto = ref.read(encryptionServiceProvider);
    try {
      // Rebuild on retries: a cached snapshot could include an item deleted
      // since a previous attempt. Recovery payloads never enter new backups.
      final snapshot = await DesktopVaultSnapshot.fromLiveVault(
        files: await vault.getAllFiles(),
        crypto: crypto,
        deviceId: await desktopLinkDeviceId(),
      );
      if (!mounted) return;
      setState(() {
        _progress = null;
        _mode = _Mode.sending;
      });
      final client = DesktopPushClient();
      final DesktopPushReport report;
      try {
        report = await client.push(
          base: _base!,
          token: _token!,
          snapshot: snapshot,
          onProgress: (p) {
            if (mounted) setState(() => _progress = p);
          },
          isCancelled: () => _cancelled,
        );
      } finally {
        client.close();
      }
      if (!mounted) return;
      setState(() {
        _report = report;
        _mode = _Mode.done;
      });
    } catch (e) {
      debugPrint('desktop backup: push failed: $e');
      if (!mounted) return;
      setState(() {
        _errorTitle = 'Backup failed';
        _error = _friendlyError(e);
        _mode = e is PushCancelledException ? _Mode.confirm : _Mode.error;
      });
    } finally {
      _stopKeepalive();
    }
  }

  Future<void> _restore() async {
    setState(() {
      _rprogress = null;
      _cancelled = false;
      _mode = _Mode.sending;
    });
    _keepalive = PairingKeepalive(base: _base!, token: _token!)..start();
    final client = DesktopRestoreClient();
    final controller = RestoreController(
      VaultService.instance.store,
      ref.read(encryptionServiceProvider),
    );
    try {
      final report = await controller.restoreIntoVault(
        client: client,
        base: _base!,
        token: _token!,
        onProgress: (p) {
          if (mounted) setState(() => _rprogress = p);
        },
        isCancelled: () => _cancelled,
      );
      if (!mounted) return;
      setState(() {
        _rreport = report;
        _mode = _Mode.done;
      });
      ref.read(vaultNotifierProvider.notifier).loadFiles();
    } catch (e) {
      debugPrint('desktop backup: restore failed: $e');
      if (!mounted) return;
      setState(() {
        _errorTitle = 'Restore failed';
        _error = _friendlyError(e);
        _mode = e is RestoreCancelledException ? _Mode.confirm : _Mode.error;
      });
    } finally {
      _stopKeepalive();
      client.close();
    }
  }

  String _friendlyError(Object e) {
    if (e is PushRejectedException) {
      return 'The computer rejected this code. Pairing codes expire after '
          'five idle minutes. Generate a new code on the desktop and scan it '
          'again.';
    }
    if (e is DesktopUnreachableException) {
      final where = _base == null ? '' : ' at ${_base!.host}:${_base!.port}';
      final usb = _base != null &&
              (_base!.host == '127.0.0.1' || _base!.host == 'localhost')
          ? 'The USB link dropped: check the cable is seated and USB '
              'debugging is still on, then re-run the adb reverse command '
              'shown in the desktop web UI (`adb reverse --list` shows '
              'live routes) and try again.\n\n'
          : 'On a USB cable instead of Wi-Fi: plug in, run the adb reverse '
              'command shown in the desktop web UI ("On a USB cable instead '
              'of Wi-Fi?") and tap Connect via USB — no typing.\n\n';
      return 'Could not reach the computer$where.\n'
          'Reason: ${e.cause}\n\n'
          '$usb'
          'Check that the phone is on Wi-Fi (not mobile data) on the same '
          'network as the computer, that pairing is still open in the '
          'latchd web UI, and that no firewall is blocking the port.';
    }
    if (e is LegacyVaultException) {
      return 'This vault uses an older key format (legacy vault). Unlock it '
          'once in the app to migrate, then try the backup again.';
    }
    if (e is DesktopFileChangedException) {
      return 'A file changed or disappeared while the backup was being '
          'prepared. Nothing partial was stored. Tap Try again: files the '
          'computer already accepted are not re-sent.';
    }
    if (e is InvalidCipherTextException) {
      return 'This backup was made from a different vault: its contents do '
          'not decrypt under this phone\'s key. Restoring a backup onto a '
          'fresh install is done from the welcome screen, before a vault '
          'exists here.';
    }
    return 'Something went wrong:\n$e';
  }

  void _reset() {
    _stopKeepalive();
    _teardownScanner();
    setState(() {
      _mode = _Mode.choose;
      _flow = _Flow.push;
      _base = null;
      _token = null;
      _receiver = null;
      _source = null;
      _progress = null;
      _report = null;
      _rprogress = null;
      _rreport = null;
      _error = null;
      _errorTitle = null;
      _cancelled = false;
      _enteredViaUsb = false;
      _usbFound = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Desktop Backup')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: _buildBody(),
        ),
      ),
    );
  }

  Widget _buildBody() {
    switch (_mode) {
      case _Mode.choose:
        return _scrollBody(_chooseChildren());
      case _Mode.scan:
        return PairingQrScanner(
          controller: _scanner!,
          onDetect: _onDetect,
          onManual: _enterManual,
        );
      case _Mode.manual:
        return _scrollBody(_manualChildren());
      case _Mode.usb:
        return _scrollBody(_usbChildren());
      case _Mode.checking:
        return _scrollBody(_busyChildren('Checking the code…'));
      case _Mode.confirm:
        return _scrollBody(_confirmChildren());
      case _Mode.preparing:
        return _scrollBody(_busyChildren('Preparing the backup…'));
      case _Mode.sending:
        return _scrollBody(_sendingChildren());
      case _Mode.done:
        return _scrollBody(_doneChildren());
      case _Mode.error:
        return _scrollBody(_errorChildren());
    }
  }

  Widget _scrollBody(List<Widget> children) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
      children: children,
    );
  }

  Widget _sectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.5,
          color: context.accentColor,
        ),
      ),
    );
  }

  Widget _hint(String text) {
    return Text(
      text,
      style: TextStyle(fontSize: 13, color: context.textSecondary),
    );
  }

  Widget _tile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: context.accentColor),
      title: Text(title),
      subtitle: Text(
        subtitle,
        style: TextStyle(fontSize: 12, color: context.textTertiary),
      ),
      trailing: Icon(Icons.chevron_right, color: context.textTertiary),
      onTap: onTap,
    );
  }

  Widget _textAction({required String label, required VoidCallback onTap}) {
    return Center(
      child: TextButton(onPressed: onTap, child: Text(label)),
    );
  }

  Widget _primaryButton({
    required String label,
    required IconData icon,
    required VoidCallback onPressed,
  }) {
    return FilledButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      label: Text(label),
    );
  }

  List<Widget> _chooseChildren() {
    return [
      _sectionTitle('Connect'),
      _hint(
        'On your computer, open the latchd web UI and start pairing. '
        'It shows a QR code plus an address and pairing code; use '
        'either here. On a USB cable, Connect via USB needs no typing '
        '— just approve on the computer.',
      ),
      const SizedBox(height: 8),
      _tile(
        icon: Icons.usb,
        title: 'Connect via USB',
        subtitle: 'Cable + approve on the computer, no typing',
        onTap: () {
          setState(() => _flow = _Flow.push);
          _startUsb();
        },
      ),
      const SizedBox(height: 8),
      _tile(
        icon: Icons.qr_code_scanner,
        title: 'Scan the QR code',
        subtitle: 'Point your camera at the desktop screen',
        onTap: _startPush,
      ),
      _tile(
        icon: Icons.keyboard,
        title: 'Type the address and code',
        subtitle: 'Enter what is shown under the QR code',
        onTap: () {
          setState(() => _flow = _Flow.push);
          _enterManual();
        },
      ),
      const SizedBox(height: 24),
      _sectionTitle('Restore'),
      _hint(
        'Pull an earlier backup from this computer back onto this phone. '
        'The desktop must switch its session to "Restore to phone" first.',
      ),
      const SizedBox(height: 8),
      _tile(
        icon: Icons.settings_backup_restore,
        title: 'Restore from this computer',
        subtitle: 'Replaces what the backup contains; keeps the current key',
        onTap: _startRestore,
      ),
      _tile(
        icon: Icons.usb,
        title: 'Restore over USB',
        subtitle: 'Cable + approve on the computer, no typing',
        onTap: () {
          setState(() => _flow = _Flow.restore);
          _startUsb();
        },
      ),
      const SizedBox(height: 24),
      _sectionTitle('Know the risks'),
      _hint(
        'Plain HTTP, not TLS. Hidden-only files remain unencrypted, '
        'including during transfer. The pairing code controls access '
        'but does not encrypt traffic. Use trusted LAN or USB, and close '
        'the pairing window on your computer when you are done.',
      ),
      const SizedBox(height: 16),
      _hint(
        'Pairing on the desktop closes automatically once the backup '
        'completes, or after five idle minutes.',
      ),
    ];
  }

  List<Widget> _manualChildren() {
    return [
      _sectionTitle('Connect'),
      _hint('Copy the two lines shown under the QR code on your computer.'),
      const SizedBox(height: 8),
      _hint(
        'On a USB cable, Connect via USB needs no typing — prefer that. '
        'Manual fallback: run the adb reverse command shown in the '
        'desktop web UI, then enter address 127.0.0.1:<port> here.',
      ),
      const SizedBox(height: 16),
      TextField(
        controller: _addrCtrl,
        keyboardType: TextInputType.url,
        autocorrect: false,
        enableSuggestions: false,
        decoration: const InputDecoration(
          labelText: 'Address',
          hintText: '192.168.1.24:39371',
        ),
        onSubmitted: (_) => _submitManual(),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _codeCtrl,
        autocorrect: false,
        enableSuggestions: false,
        maxLines: 1,
        decoration: const InputDecoration(
          labelText: 'Pairing code',
          hintText: 'The 64-character code under the QR',
        ),
        onSubmitted: (_) => _submitManual(),
      ),
      const SizedBox(height: 16),
      _primaryButton(
          label: 'Connect', icon: Icons.link, onPressed: _submitManual),
      _textAction(label: 'Scan the QR code instead', onTap: _enterScan),
    ];
  }

  // Accepts a bare host:port plus the separate code field, and stays paste
  // friendly: a full link dropped into the address field also works.
  void _submitManual() {
    FocusManager.instance.primaryFocus?.unfocus();
    var addr = _addrCtrl.text.trim();
    final code = _codeCtrl.text.replaceAll(RegExp(r'[\s\-]'), '').toLowerCase();
    if (addr.isEmpty) {
      _note('Type the address shown on the computer, like 192.168.1.24:39371.');
      return;
    }

    Uri base;
    String token;
    if (addr.contains('#')) {
      final parsed = DesktopPushClient.parsePairingUrl(addr);
      if (parsed == null) {
        _note('That pairing link does not look right. It looks like '
            'http://192.168.1.24:39371/#…');
        return;
      }
      final (b, t) = parsed;
      base = b;
      token = t;
    } else {
      final scheme = RegExp(r'^https?://');
      if (scheme.hasMatch(addr)) addr = addr.replaceFirst(scheme, '');
      addr = addr.replaceAll(RegExp(r'/+$'), '');
      if (!addr.contains(':')) {
        _note('Include the port too, like 192.168.1.24:39371.');
        return;
      }
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(code)) {
        _note('The pairing code is the 64 characters shown under the QR '
            'code. Copy all of it.');
        return;
      }
      final uri = Uri.tryParse('http://$addr');
      if (uri == null || uri.host.isEmpty || uri.port <= 0) {
        _note('That address does not look right. It looks like '
            '192.168.1.24:39371.');
        return;
      }
      base = Uri(scheme: 'http', host: uri.host, port: uri.port);
      token = code;
    }
    _beginSession(base, token);
  }

  List<Widget> _usbChildren() {
    return [
      _sectionTitle('USB'),
      const SizedBox(height: 24),
      Center(
        child: Column(
          children: [
            CircularProgressIndicator(color: context.accentColor),
            const SizedBox(height: 16),
            Text(
              _usbFound
                  ? 'Approve on your computer — tap Allow once in the latchd web UI.'
                  : 'Looking for the computer over USB…',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
      const SizedBox(height: 8),
      _hint(
        'Plug in with USB debugging on and run the adb reverse command '
        'shown in the desktop web UI. Nothing to type: the approval '
        'happens on the computer.',
      ),
      const SizedBox(height: 8),
      _textAction(
        label: 'Cancel',
        onTap: () {
          _cancelled = true;
          _reset();
        },
      ),
    ];
  }

  List<Widget> _busyChildren(String message) {
    return [
      const SizedBox(height: 40),
      Center(
        child: Column(
          children: [
            CircularProgressIndicator(color: context.accentColor),
            const SizedBox(height: 16),
            Text(message),
          ],
        ),
      ),
    ];
  }

  String _computerName() {
    final host = _receiver?.host ?? '';
    if (host.isEmpty || host == 'localhost') return '';
    return ' · $host';
  }

  Widget _kv(String label, String value) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(
        label,
        style: TextStyle(fontSize: 12, color: context.textTertiary),
      ),
      subtitle: Text(
        value,
        style: TextStyle(fontSize: 13, color: context.textPrimary),
      ),
    );
  }

  List<Widget> _confirmChildren() {
    if (_flow == _Flow.restore) return _confirmRestoreChildren();
    final receiver = _receiver;
    final files =
        ref.read(vaultNotifierProvider).value ?? const <VaultedFile>[];
    final live = files.where((f) => !f.syncedDeleted).length;
    return [
      _sectionTitle('Confirm'),
      _kv('Computer', '${_base!.host}:${_base!.port}${_computerName()}'),
      _kv(
        'On the computer',
        switch ((receiver?.hasManifest ?? false, receiver?.blobCount ?? 0)) {
          (false, 0) => 'no backup yet, this is the first one',
          (true, var n) => 'an earlier backup exists '
              '($n files stored)',
          (_, var n) => '$n files from an interrupted pairing',
        },
      ),
      _kv('On this phone', '$live files'),
      const SizedBox(height: 16),
      _hint(
        'Only missing files are sent, with the wrapped unlock key and '
        'an encrypted manifest. File bytes keep their current encryption '
        'state: hidden-only files remain readable on the computer and '
        'during HTTP transfer. Enable file encryption first if needed.',
      ),
      const SizedBox(height: 16),
      _primaryButton(
          label: 'Send backup', icon: Icons.backup, onPressed: _send),
      _textAction(label: 'Cancel', onTap: _reset),
    ];
  }

  List<Widget> _confirmRestoreChildren() {
    final files =
        ref.read(vaultNotifierProvider).value ?? const <VaultedFile>[];
    final live = files.where((f) => !f.syncedDeleted).length;
    return [
      _sectionTitle('Confirm restore'),
      _kv('Computer', '${_base!.host}:${_base!.port}${_computerName()}'),
      _kv('In the backup', '${_source?.blobCount ?? 0} files'),
      _kv('On this phone', '$live files'),
      const SizedBox(height: 16),
      _hint(
        'What the backup contains REPLACES the matching files on this '
        'phone; files not in the backup stay as they are. This phone\'s '
        'unlock key is kept — the backup must come from this same vault.',
      ),
      const SizedBox(height: 16),
      _primaryButton(
        label: 'Restore now',
        icon: Icons.settings_backup_restore,
        onPressed: _restore,
      ),
      _textAction(label: 'Cancel', onTap: _reset),
    ];
  }

  List<Widget> _sendingChildren() {
    if (_flow == _Flow.restore) return _restoringChildren();
    final p = _progress;
    final value = (p != null && p.total > 0) ? p.sent / p.total : null;
    return [
      _sectionTitle('Sending'),
      const SizedBox(height: 16),
      LinearProgressIndicator(
        value: value,
        minHeight: 6,
        borderRadius: BorderRadius.circular(3),
        color: context.accentColor,
        backgroundColor: context.textTertiary.withValues(alpha: 0.2),
      ),
      const SizedBox(height: 12),
      _hint(
        p == null
            ? 'Counting what the computer is missing…'
            : (p.total == 0
                ? 'The computer already has everything; refreshing the '
                    'manifest…'
                : 'Sending ${p.sent} of ${p.total} files · '
                    '${_formatBytes(p.bytes)}'),
      ),
      const SizedBox(height: 8),
      _textAction(
        label: 'Cancel',
        onTap: () => _cancelled = true,
      ),
    ];
  }

  List<Widget> _restoringChildren() {
    final p = _rprogress;
    final value = (p != null && p.total > 0) ? p.restored / p.total : null;
    return [
      _sectionTitle('Restoring'),
      const SizedBox(height: 16),
      LinearProgressIndicator(
        value: value,
        minHeight: 6,
        borderRadius: BorderRadius.circular(3),
        color: context.accentColor,
        backgroundColor: context.textTertiary.withValues(alpha: 0.2),
      ),
      const SizedBox(height: 12),
      _hint(
        p == null
            ? 'Reading the backup\'s manifest…'
            : (p.total == 0
                ? 'The backup contains no files; finishing…'
                : 'Restoring ${p.restored} of ${p.total} files · '
                    '${_formatBytes(p.bytes)}'),
      ),
      const SizedBox(height: 8),
      _textAction(
        label: 'Cancel',
        onTap: () => _cancelled = true,
      ),
    ];
  }

  List<Widget> _doneChildren() {
    if (_flow == _Flow.restore) return _doneRestoreChildren();
    final report = _report;
    return [
      Icon(Icons.check_circle, color: context.accentColor, size: 44),
      const SizedBox(height: 12),
      Center(
        child: Text(
          'Backup sent',
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 16,
            color: context.textPrimary,
          ),
        ),
      ),
      const SizedBox(height: 8),
      _hint(
        report == null || report.pushed == 0
            ? 'The computer already had everything; its backup is '
                'up to date.'
            : 'Sent ${report.pushed} new file(s)'
                '${report.alreadyPresent > 0 ? ' (${report.alreadyPresent} '
                    'were already there)' : ''} · '
                '${_formatBytes(report.bytes)}.',
      ),
      const SizedBox(height: 4),
      _hint(
        'The computer is verifying the files now. Unlock it there with '
        'your vault password to browse and export.',
      ),
      const SizedBox(height: 16),
      _primaryButton(
        label: 'Send again',
        icon: Icons.refresh,
        onPressed: () {
          _cancelled = false;
          _send();
        },
      ),
      _textAction(label: 'Pair with another computer', onTap: _reset),
    ];
  }

  List<Widget> _doneRestoreChildren() {
    final report = _rreport;
    return [
      Icon(Icons.check_circle, color: context.accentColor, size: 44),
      const SizedBox(height: 12),
      Center(
        child: Text(
          'Backup restored',
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 16,
            color: context.textPrimary,
          ),
        ),
      ),
      const SizedBox(height: 8),
      _hint(
        report == null || report.restored == 0
            ? 'The backup contained no files to restore.'
            : 'Restored ${report.restored} file(s)'
                '${report.skipped > 0 ? ' (${report.skipped} were missing '
                    'from the backup)' : ''} · '
                '${_formatBytes(report.bytes)}.',
      ),
      const SizedBox(height: 4),
      _hint(
        'Your vault on this phone now matches the backup for everything '
        'it contained.',
      ),
      const SizedBox(height: 16),
      _primaryButton(
        label: 'Done',
        icon: Icons.check,
        onPressed: () => Navigator.of(context).pop(),
      ),
      _textAction(label: 'Restore again', onTap: _restore),
    ];
  }

  List<Widget> _errorChildren() {
    return [
      _sectionTitle(_errorTitle ?? 'Pairing failed'),
      const SizedBox(height: 8),
      Text(
        _error ?? 'Something went wrong.',
        style: TextStyle(fontSize: 13, color: context.textPrimary),
      ),
      const SizedBox(height: 16),
      _primaryButton(
        label: 'Try again',
        icon: Icons.refresh,
        onPressed: (_mode == _Mode.error && _base != null)
            ? _check
            : (_enteredViaUsb ? _startUsb : _reset),
      ),
      _textAction(label: 'Start over', onTap: _reset),
    ];
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
