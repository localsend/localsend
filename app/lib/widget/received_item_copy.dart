import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/util/native/windows_file_clipboard.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:localsend_app/widget/tv_focus_ring.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:path/path.dart' as path;

enum _CopyPhase { busy, done, failed }

typedef _CopyState = ({String id, _CopyPhase phase});

typedef _CopyItem = ({String id, String fileName, FileType fileType, String? path, bool isMessage});

/// One queue per page keeps a late image decode from replacing a newer copy.
mixin ReceivedItemCopy<T extends StatefulWidget> on State<T> {
  final _status = ValueNotifier<_CopyState?>(null);
  Timer? _clear;
  int _request = 0;
  Future<void> _work = Future<void>.value();

  @override
  void dispose() {
    _clear?.cancel();
    _status.dispose();
    super.dispose();
  }

  void _startCopy(_CopyItem entry) {
    if (_status.value?.id == entry.id && _status.value?.phase == _CopyPhase.busy) return;
    _clear?.cancel();
    if (_status.value?.phase == _CopyPhase.failed) {
      ScaffoldMessenger.of(context).removeCurrentSnackBar();
    }
    final ticket = ++_request;
    _status.value = (id: entry.id, phase: _CopyPhase.busy);
    // Only the most recent click may write. Let a superseded image release
    // its buffers before decoding another one.
    _work = _work.then((_) => _copyEntry(entry, ticket));
  }

  Future<void> _copyEntry(_CopyItem entry, int ticket) async {
    bool current() => mounted && ticket == _request;
    if (!current()) return;
    String? error;
    try {
      if (entry.isMessage) {
        await Clipboard.setData(ClipboardData(text: entry.fileName));
      } else {
        final filePath = path.normalize(path.absolute(entry.path!));
        if (entry.fileType == FileType.image) {
          // Show progress before starting a potentially large decode.
          await WidgetsBinding.instance.endOfFrame;
          if (!current()) return;
          await copyWindowsImage(filePath, current);
        } else {
          if (!await File(filePath).exists()) {
            throw FileSystemException('File not found', filePath);
          }
          if (!current()) return;
          await copyWindowsFile(filePath, current);
        }
      }
    } on FileSystemException {
      error = t.dialogs.cannotOpenFile.content(file: entry.fileName);
    } catch (_) {
      error = t.copyReceived.failedMessage;
    }
    // Spelled out instead of current(), so the analyzer sees the mounted check.
    if (!mounted || ticket != _request) return;
    _status.value = (id: entry.id, phase: error == null ? _CopyPhase.done : _CopyPhase.failed);
    if (error != null) context.showSnackBar(error);
    _clear = Timer(Duration(milliseconds: error == null ? 2000 : 4000), () {
      if (current()) _status.value = null;
    });
  }

  Widget _copyArea(_CopyItem entry, Widget content) {
    final compact = MediaQuery.sizeOf(context).width < 430;
    final colors = Theme.of(context).colorScheme;
    final hint = entry.isMessage
        ? t.copyReceived.copyText
        : entry.fileType == FileType.image
        ? t.copyReceived.copyImage
        : t.copyReceived.copyFile;
    void copy() => _startCopy(entry);

    return ValueListenableBuilder<_CopyState?>(
      valueListenable: _status,
      child: content,
      builder: (context, state, child) {
        final phase = state?.id == entry.id ? state?.phase : null;
        final label = switch (phase) {
          null => t.general.copy,
          _CopyPhase.busy => t.copyReceived.copying,
          _CopyPhase.done => t.copyReceived.copied,
          _CopyPhase.failed => t.copyReceived.failed,
        };
        final color = phase == _CopyPhase.failed ? colors.error : colors.primary;
        final icon = switch (phase) {
          null => const Icon(Icons.content_copy_rounded, size: 17),
          _CopyPhase.busy => SizedBox.square(
            dimension: 15,
            child: CircularProgressIndicator(color: color, strokeWidth: 2),
          ),
          _CopyPhase.done => const Icon(Icons.check_circle_rounded, size: 18),
          _CopyPhase.failed => const Icon(Icons.error_outline_rounded, size: 18),
        };
        return Material(
          animationDuration: const Duration(milliseconds: 110),
          borderRadius: BorderRadius.circular(10),
          color: phase == null ? Colors.transparent : color.withValues(alpha: 0.10),
          child: Row(
            children: [
              Expanded(child: child!),
              const SizedBox(width: 4),
              Semantics(
                liveRegion: phase != null,
                child: Tooltip(
                  message: phase == null ? hint : label,
                  waitDuration: const Duration(milliseconds: 400),
                  child: GestureDetector(
                    onSecondaryTap: copy,
                    child: SizedBox(
                      width: compact ? 60 : 94,
                      child: TextButton(
                        onPressed: copy,
                        style: TextButton.styleFrom(
                          backgroundColor: color.withValues(alpha: phase == null ? 0.085 : 0.15),
                          foregroundColor: color,
                          minimumSize: const Size(0, 38),
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (!compact || phase == _CopyPhase.busy) ...[icon, const SizedBox(width: 6)],
                              Text(label, maxLines: 1, style: const TextStyle(fontWeight: FontWeight.w600)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  bool get copyInProgress => _status.value?.phase == _CopyPhase.busy;

  Widget copyHint({bool progressPage = false}) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(Icons.mouse_outlined, size: 16, color: colors.onSurfaceVariant),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            progressPage ? t.copyReceived.hintReceiving : t.copyReceived.hintHistory,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
          ),
        ),
      ],
    );
  }

  /// Wraps a received item row. Off Windows, or while the file is not saved yet,
  /// this builds the same tappable row as before, so other platforms are unchanged.
  ///
  /// [trailing] (e.g. the row menu) is placed after the copy button. With [focusRingRadius],
  /// the row draws the TV focus ring like other list rows.
  Widget copyableRow({
    required String id,
    required String fileName,
    required FileType fileType,
    required String? filePath,
    required VoidCallback? onTap,
    required Widget child,
    bool isMessage = false,
    Widget? trailing,
    BorderRadius? focusRingRadius,
  }) {
    if (!Platform.isWindows || (!isMessage && (filePath == null || filePath.isEmpty))) {
      Widget row = trailing == null
          ? child
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: child),
                trailing,
              ],
            );
      if (focusRingRadius != null) {
        row = TvFocusRing(
          shape: RoundedRectangleBorder(borderRadius: focusRingRadius),
          child: row,
        );
      }
      return InkWell(
        borderRadius: focusRingRadius,
        splashColor: Colors.transparent,
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        hoverColor: Colors.transparent,
        onTap: onTap,
        child: row,
      );
    }
    final item = (id: id, fileName: fileName, fileType: fileType, path: filePath, isMessage: isMessage);
    final area = _copyArea(
      item,
      InkWell(
        borderRadius: BorderRadius.circular(10),
        hoverColor: Theme.of(context).colorScheme.primary.withValues(alpha: 0.12),
        splashFactory: NoSplash.splashFactory,
        onSecondaryTap: () => _startCopy(item),
        onTap: onTap,
        child: child,
      ),
    );
    if (trailing == null) {
      return area;
    }
    return Row(
      children: [
        Expanded(child: area),
        trailing,
      ],
    );
  }
}
