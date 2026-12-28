import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/pages/home_page.dart';
import 'package:localsend_app/pages/home_page_controller.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/util/destination_argument.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:localsend_app/widget/dialogs/loading_dialog.dart';
import 'package:logging/logging.dart';
import 'package:refena_flutter/addons.dart';
import 'package:refena_flutter/refena_flutter.dart';

final _logger = Logger('AppArguments');

/// Contains the arguments with which the app was started.
final appArgumentsProvider = Provider(
  (ref) => <String>[],
  debugLabel: 'appArgumentsProvider',
);

/// Applies [args] to the running app, e.g. the arguments of a second start.
class HandleAppStartArgumentsAction extends AsyncGlobalAction {
  final List<String> args;

  HandleAppStartArgumentsAction({required this.args});

  @override
  Future<void> reduce() async {
    await dispatchAsync(SetDestinationFromArgsAction(args));
    await dispatchAsync(SelectFilesFromArgsAction(args));
  }
}

/// Selects the files and messages of [args] for sending.
class SelectFilesFromArgsAction extends AsyncGlobalAction {
  final List<String> args;

  SelectFilesFromArgsAction(this.args);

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
    try {
      final filesAdded = await ref.redux(selectedSendingFilesProvider).dispatchAsyncTakeResult(LoadSelectionFromArgsAction(args));
      if (filesAdded) {
        ref.redux(homePageControllerProvider).dispatch(ChangeTabAction(HomeTab.send));
      }
    } finally {
      timer.cancel();
      final route = progress;
      if (route != null && route.isActive) {
        route.navigator!.removeRoute(route);
      }
    }
  }
}

/// Permanently changes the destination setting if [args] contain [destinationFlag].
class SetDestinationFromArgsAction extends AsyncGlobalAction {
  final List<String> args;

  SetDestinationFromArgsAction(this.args);

  @override
  Future<void> reduce() async {
    // On macOS, the sandbox only grants access to folders picked by the user.
    if (!checkPlatform([TargetPlatform.windows, TargetPlatform.linux])) {
      return;
    }

    final destination = parseDestinationArgument(args);
    if (destination == null) {
      return;
    }

    if (!Directory(destination).existsSync()) {
      _logger.warning('Destination folder does not exist: $destination');
      _showMessage(t.settingsTab.receive.destinationNotFound(path: destination));
      return;
    }

    await ref.notifier(settingsProvider).setDestination(destination);
    ref.redux(homePageControllerProvider).dispatch(ChangeTabAction(HomeTab.receive));
    _showMessage(t.settingsTab.receive.destinationChanged(path: destination));
  }

  void _showMessage(String message) {
    final context = ref.read(navigationProvider).key.currentContext;
    if (context != null && context.mounted) {
      context.showSnackBar(message);
    }
  }
}
