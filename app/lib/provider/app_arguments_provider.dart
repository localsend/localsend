import 'dart:async';

import 'package:flutter/material.dart';
import 'package:localsend_app/pages/home_page.dart';
import 'package:localsend_app/pages/home_page_controller.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:localsend_app/widget/dialogs/loading_dialog.dart';
import 'package:refena_flutter/addons.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Contains the arguments with which the app was started.
final appArgumentsProvider = Provider(
  (ref) => <String>[],
  debugLabel: 'appArgumentsProvider',
);

/// Handles command-line startup or handover arguments.
/// Returns `true` if any activation payload (files, directories, text, or share data) was loaded.
class HandleAppStartArgumentsAction extends AsyncGlobalActionWithResult<bool> {
  final List<String> args;

  HandleAppStartArgumentsAction({required this.args});

  @override
  Future<bool> reduce() async {
    if (args.isEmpty) {
      return false;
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
      return filesAdded;
    } finally {
      timer.cancel();
      final route = progress;
      if (route != null && route.isActive) {
        route.navigator!.removeRoute(route);
      }
    }
  }
}
