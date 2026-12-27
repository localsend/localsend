import 'dart:async';

import 'package:flutter/material.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/pages/home_page.dart';
import 'package:localsend_app/pages/home_page_controller.dart';
import 'package:localsend_app/provider/network/peer_link_provider.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:localsend_app/widget/dialogs/loading_dialog.dart';
import 'package:refena_flutter/addons.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Contains the arguments with which the app was started.
final appArgumentsProvider = Provider(
  (ref) => <String>[],
  debugLabel: 'appArgumentsProvider',
);

class HandleAppStartArgumentsAction extends AsyncGlobalAction {
  final List<String> args;

  HandleAppStartArgumentsAction({required this.args});

  @override
  Future<void> reduce() async {
    if (args.isEmpty) {
      return;
    }

    DialogRoute<void>? progress;
    final timer = Timer(const Duration(milliseconds: 300), () {
      final navigator = ref.read(navigationProvider).key.currentState;
      if (navigator != null) {
        final route = DialogRoute<void>(context: navigator.context, builder: (_) => const LoadingDialog(), barrierDismissible: false);
        progress = route;
        unawaited(navigator.push(route));
      }
    });
    final peerLink = ref.notifier(peerLinkProvider);
    final capturedTarget = ref.read(peerLinkProvider).connectedDevice;
    final sendImmediately = peerLink.shouldSendImmediately && capturedTarget != null;

    List<CrossFile> immediateFiles = const [];
    bool filesAdded = false;
    try {
      if (sendImmediately) {
        immediateFiles = await collectSelectionFromArgs(args);
        filesAdded = immediateFiles.isNotEmpty;
        if (filesAdded) {
          ref.redux(homePageControllerProvider).dispatch(ChangeTabAction(HomeTab.send));
        }
      } else {
        filesAdded = await ref.redux(selectedSendingFilesProvider).dispatchAsyncTakeResult(LoadSelectionFromArgsAction(args));
        if (filesAdded) {
          ref.redux(homePageControllerProvider).dispatch(ChangeTabAction(HomeTab.send));
        }
      }
    } finally {
      timer.cancel();
      final route = progress;
      if (route != null && route.isActive) {
        route.navigator!.removeRoute(route);
      }
    }
    if (immediateFiles.isNotEmpty) {
      if (peerLink.isConnectedTargetActive(capturedTarget)) {
        await peerLink.sendFilesImmediately(immediateFiles, target: capturedTarget);
      } else {
        ref.redux(selectedSendingFilesProvider).dispatch(AddCrossFilesAction(immediateFiles));
      }
    }
  }
}
