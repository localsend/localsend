import 'package:flutter/material.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/pages/receive_page.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/saved_destinations_provider.dart';
import 'package:localsend_app/provider/selection/selected_receiving_files_provider.dart';
import 'package:localsend_app/util/file_type_ext.dart';
import 'package:localsend_app/util/native/pick_directory_path.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:localsend_app/widget/custom_dropdown_button.dart';
import 'package:localsend_app/widget/custom_icon_button.dart';
import 'package:localsend_app/widget/dialogs/file_name_input_dialog.dart';
import 'package:localsend_app/widget/dialogs/quick_actions_dialog.dart';
import 'package:localsend_app/widget/responsive_list_view.dart';
import 'package:localsend_isolates/util/file_size_helper.dart';
import 'package:refena_flutter/refena_flutter.dart';

class ReceiveOptionsPage extends StatelessWidget {
  final ReceivePageVm vm;

  const ReceiveOptionsPage(this.vm);

  @override
  Widget build(BuildContext context) {
    final ref = context.ref;
    final receiveSession = ref.watch(serverProvider.select((s) => s?.session));
    if (receiveSession == null) {
      return Scaffold(
        body: Container(),
      );
    }
    final selectState = ref.watch(selectedReceivingFilesProvider);
    final savedDestinations = ref.watch(savedDestinationsProvider);
    final hasFileSystem = checkPlatformWithFileSystem();
    final currentDir = normalizeSavedDestinationPath(receiveSession.destinationDirectory);
    final isCurrentDirSaved = savedDestinations.contains(currentDir);

    return Scaffold(
      appBar: AppBar(
        title: Text(t.receiveOptionsPage.title),
      ),
      body: ResponsiveListView.builder(
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 20),
        itemCount: vm.files.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            // header
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text(t.receiveOptionsPage.destination, style: Theme.of(context).textTheme.titleLarge),
                    if (hasFileSystem)
                      Padding(
                        padding: const EdgeInsets.only(left: 10),
                        child: CustomIconButton(
                          onPressed: () async {
                            final directory = await pickDirectoryPath();
                            if (directory != null) {
                              ref.notifier(serverProvider).setSessionDestinationDir(directory);
                            }
                          },
                          child: const Icon(Icons.edit),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 5),
                if (hasFileSystem) ...[
                  Row(
                    children: [
                      Expanded(
                        child: Text(currentDir),
                      ),
                      Tooltip(
                        message: isCurrentDirSaved ? t.receiveOptionsPage.removeSavedDestination : t.receiveOptionsPage.saveDestination,
                        child: CustomIconButton(
                          onPressed: () async {
                            try {
                              if (isCurrentDirSaved) {
                                await ref.redux(savedDestinationsProvider).dispatchAsync(RemoveSavedDestinationAction(currentDir));
                              } else {
                                await ref.redux(savedDestinationsProvider).dispatchAsync(AddSavedDestinationAction(currentDir));
                              }
                            } catch (_) {
                              if (context.mounted) {
                                context.showSnackBar(t.general.error);
                              }
                            }
                          },
                          child: Icon(
                            isCurrentDirSaved ? Icons.star : Icons.star_border,
                            color: isCurrentDirSaved ? Theme.of(context).colorScheme.primary : null,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (savedDestinations.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: savedDestinations.map((dir) {
                          final isSelected = dir == currentDir;
                          return Tooltip(
                            message: dir,
                            child: InputChip(
                              avatar: Icon(isSelected ? Icons.folder : Icons.folder_outlined, size: 18),
                              showCheckmark: false,
                              label: Text(formatSavedDestinationLabel(dir, savedDestinations)),
                              selected: isSelected,
                              onSelected: (_) async {
                                final sessionId = receiveSession.sessionId;
                                try {
                                  final hasAccess = await ref.notifier(savedDestinationsProvider).restoreDestinationAccess(dir);
                                  if (ref.read(serverProvider)?.session?.sessionId != sessionId) {
                                    return;
                                  }
                                  if (!hasAccess) {
                                    if (context.mounted) {
                                      context.showSnackBar(t.general.error);
                                    }
                                    return;
                                  }
                                  ref.notifier(serverProvider).setSessionDestinationDir(dir);
                                } catch (_) {
                                  if (context.mounted && ref.read(serverProvider)?.session?.sessionId == sessionId) {
                                    context.showSnackBar(t.general.error);
                                  }
                                }
                              },
                              onDeleted: () async {
                                try {
                                  await ref.redux(savedDestinationsProvider).dispatchAsync(RemoveSavedDestinationAction(dir));
                                } catch (_) {
                                  if (context.mounted) {
                                    context.showSnackBar(t.general.error);
                                  }
                                }
                              },
                              deleteButtonTooltipMessage: t.receiveOptionsPage.removeSavedDestination,
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                ] else
                  Text(t.receiveOptionsPage.appDirectory),
                if (checkPlatformWithGallery())
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 20),
                      Text(t.receiveOptionsPage.saveToGallery, style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          CustomDropdownButton<bool>(
                            value: receiveSession.saveToGallery,
                            expanded: false,
                            items: [false, true].map((b) {
                              return DropdownMenuItem(
                                value: b,
                                alignment: Alignment.center,
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(minWidth: 80),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 10),
                                    child: Text(b ? t.general.on : t.general.off),
                                  ),
                                ),
                              );
                            }).toList(),
                            onChanged: (b) => ref.notifier(serverProvider).setSessionSaveToGallery(b),
                          ),
                          if (receiveSession.containsDirectories && !receiveSession.saveToGallery) ...[
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(t.receiveOptionsPage.saveToGalleryOff, style: const TextStyle(color: Colors.grey)),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Text(t.general.files, style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(width: 10),
                    Tooltip(
                      message: t.dialogs.quickActions.title,
                      child: CustomIconButton(
                        onPressed: () async {
                          await showDialog(context: context, builder: (_) => const QuickActionsDialog());
                        },
                        child: const Icon(Icons.tips_and_updates),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Tooltip(
                      message: t.general.reset,
                      child: CustomIconButton(
                        onPressed: () => ref.notifier(selectedReceivingFilesProvider).setFiles(vm.files),
                        child: const Icon(Icons.undo),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
              ],
            );
          }

          final file = vm.files[index - 1];
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(file.fileType.icon, size: 46),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        selectState[file.id] ?? file.fileName,
                        style: const TextStyle(fontSize: 16),
                        maxLines: 1,
                        overflow: TextOverflow.fade,
                        softWrap: false,
                      ),
                      Text(
                        '${!selectState.containsKey(file.id) ? t.general.skipped : (selectState[file.id] == file.fileName ? t.general.unchanged : t.general.renamed)} - ${file.size.asReadableFileSize}',
                        style: TextStyle(
                          color: !selectState.containsKey(file.id)
                              ? Colors.grey
                              : (selectState[file.id] == file.fileName ? Theme.of(context).colorScheme.onSecondaryContainer : Colors.orange),
                        ),
                      ),
                    ],
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CustomIconButton(
                      onPressed: selectState[file.id] == null
                          ? null
                          : () async {
                              final result = await showDialog<String>(
                                context: context,
                                builder: (_) => FileNameInputDialog(
                                  originalName: file.fileName,
                                  initialName: selectState[file.id]!,
                                ),
                              );
                              if (result != null) {
                                ref.notifier(selectedReceivingFilesProvider).rename(file.id, result);
                              }
                            },
                      child: const Icon(Icons.edit),
                    ),
                    Checkbox(
                      value: selectState.containsKey(file.id),
                      activeColor: Theme.of(context).colorScheme.onSurface,
                      checkColor: Theme.of(context).colorScheme.surface,
                      onChanged: (selected) {
                        if (selected == true) {
                          ref.notifier(selectedReceivingFilesProvider).select(file);
                        } else {
                          ref.notifier(selectedReceivingFilesProvider).unselect(file.id);
                        }
                      },
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
