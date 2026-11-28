import 'dart:async';

import 'package:flutter/material.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/provider/network/app_clip/app_clip_receive_controller.dart';
import 'package:localsend_app/widget/responsive_list_view.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// "Receive from iPhone" (opened from the Receive tab on Android).
///
/// Only the waiting step lives here: the native host exposes the App Clip invocation
/// over NFC and as a QR code while this screen is open. Once the iPhone's offer arrives,
/// [AppClipReceiveController] replaces this screen with LocalSend's regular receive page,
/// so accepting, receive options, progress and history behave exactly like a LAN transfer.
class AppClipReceivePage extends StatefulWidget {
  const AppClipReceivePage({super.key});

  @override
  State<AppClipReceivePage> createState() => _AppClipReceivePageState();
}

class _AppClipReceivePageState extends State<AppClipReceivePage> with Refena {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(ref.read(appClipReceiveProvider).start()));
  }

  @override
  void dispose() {
    // Stops the hotspot and NFC unless the offer was handed to the receive page.
    ref.read(appClipReceiveProvider).leaveWaitingScreen();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch(appClipReceiveProvider);
    return Scaffold(
      appBar: AppBar(title: Text(t.appClip.title)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: ResponsiveListView.defaultMaxWidth),
            child: Padding(
              padding: const EdgeInsets.all(30),
              child: _content(controller),
            ),
          ),
        ),
      ),
    );
  }

  Widget _content(AppClipReceiveController controller) {
    final url = controller.invocationUrl;
    return switch (controller.phase) {
      AppClipReceivePhase.failed => _failure(controller),
      AppClipReceivePhase.readyForTap when url != null => _readyForTap(url, controller.hceAvailable),
      AppClipReceivePhase.loadingOffer || AppClipReceivePhase.handedOff => _progress(t.appClip.preparing),
      AppClipReceivePhase.readyForTap => _progress(t.appClip.waiting),
      AppClipReceivePhase.idle || AppClipReceivePhase.starting => _progress(t.appClip.starting),
    };
  }

  /// QR code (square, centered, ~260 dp) with the tap/scan hint underneath.
  Widget _readyForTap(String url, bool hceAvailable) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(t.appClip.intro, textAlign: TextAlign.center),
        const SizedBox(height: 24),
        SizedBox(
          width: 260,
          height: 260,
          child: PrettyQrView.data(
            data: url,
            errorCorrectLevel: QrErrorCorrectLevel.Q,
            decoration: PrettyQrDecoration(
              shape: PrettyQrSmoothSymbol(roundFactor: 0, color: Theme.of(context).colorScheme.onSurface),
            ),
          ),
        ),
        const SizedBox(height: 24),
        Text(hceAvailable ? t.appClip.readyNfc : t.appClip.readyQr, textAlign: TextAlign.center),
        if (!hceAvailable) ...[
          const SizedBox(height: 8),
          Text(t.appClip.nfcOptional, style: Theme.of(context).textTheme.bodySmall, textAlign: TextAlign.center),
        ],
        const SizedBox(height: 16),
        Text(t.appClip.waiting, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }

  /// Error icon, message and a "Restart" button that starts a fresh attempt.
  Widget _failure(AppClipReceiveController controller) {
    final message = switch (controller.failureCode) {
      'SERVER_OFFLINE' => t.general.offline,
      'APP_CLIP_URL_NOT_CONFIGURED' => t.appClip.notConfigured,
      'PERMISSION_DENIED' => t.appClip.permissionDenied,
      'UNAVAILABLE' => t.appClip.unavailable,
      _ => t.appClip.failed,
    };
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Icon(Icons.error_outline, size: 64),
        const SizedBox(height: 20),
        Text(message, textAlign: TextAlign.center),
        const SizedBox(height: 24),
        FilledButton.icon(
          onPressed: () => unawaited(controller.start()),
          icon: const Icon(Icons.refresh),
          label: Text(t.general.restart),
        ),
      ],
    );
  }

  Widget _progress(String label) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const CircularProgressIndicator(),
        const SizedBox(height: 20),
        Text(label, textAlign: TextAlign.center),
      ],
    );
  }
}
