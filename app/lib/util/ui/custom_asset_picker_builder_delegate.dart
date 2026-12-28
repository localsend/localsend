import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:wechat_assets_picker/wechat_assets_picker.dart';

/// Extends [DefaultAssetPickerBuilderDelegate] with "Select all" / "Deselect all"
/// and "Invert selection" buttons so users can batch-select media without
/// relying on drag-to-select gestures (which are disabled in Accessibility Mode).
class CustomAssetPickerBuilderDelegate extends DefaultAssetPickerBuilderDelegate<DefaultAssetPickerProvider> {
  CustomAssetPickerBuilderDelegate({
    required super.provider,
    required super.initialPermission,
    super.gridCount,
    super.pickerTheme,
    super.specialItems = const [],
    super.loadingIndicatorBuilder,
    super.selectPredicate,
    super.shouldRevertGrid,
    super.limitedPermissionOverlayPredicate,
    super.pathNameBuilder,
    super.assetsChangeCallback,
    super.assetsChangeRefreshPredicate,
    super.viewerUseRootNavigator,
    super.viewerPageRouteSettings,
    super.viewerPageRouteBuilder,
    super.themeColor,
    super.textDelegate,
    super.locale,
    super.gridThumbnailSize,
    super.previewThumbnailSize,
    super.specialPickerType,
    super.keepScrollOffset,
    super.shouldAutoplayPreview,
    super.dragToSelect,
    super.enableLivePhoto,
  });

  static const double _selectionActionsBarHeight = 48;

  final ValueNotifier<bool> _isBatchUpdating = ValueNotifier<bool>(false);

  @override
  double get bottomSectionHeight => super.bottomSectionHeight + (!isSingleAssetMode ? _selectionActionsBarHeight : 0);

  @override
  void dispose() {
    if (!keepScrollOffset) {
      _isBatchUpdating.dispose();
    }
    super.dispose();
  }

  bool _areAllSelected(DefaultAssetPickerProvider p) {
    if (p.currentAssets.isEmpty) {
      return false;
    }
    final selectedIds = p.selectedAssets.map((a) => a.id).toSet();
    final allLoadedSelected = p.currentAssets.every((a) => selectedIds.contains(a.id));
    final totalCount = p.currentPath?.assetCount;
    final allInPathLoaded = totalCount != null ? p.currentAssets.length >= totalCount : !p.hasMoreToLoad;
    if (allInPathLoaded && allLoadedSelected) {
      return true;
    }
    return p.selectedMaximumAssets && p.currentAssets.any((a) => selectedIds.contains(a.id));
  }

  Future<void> _loadPagesWhile(
    AssetPathEntity targetPath,
    bool Function() shouldContinue,
  ) async {
    while (provider.mounted && provider.currentPath?.path == targetPath && provider.hasMoreToLoad && shouldContinue()) {
      final before = provider.currentAssets.length;
      await provider.loadMoreAssets();
      if (!provider.mounted || provider.currentPath?.path != targetPath || provider.currentAssets.length == before) {
        break;
      }
    }
  }

  Future<bool> _appendUnselectedAssets(
    BuildContext context,
    List<AssetEntity> target,
    Set<String> targetIds,
    Set<String> skipIds,
  ) async {
    for (final asset in provider.currentAssets) {
      if (target.length >= provider.maxAssets) {
        break;
      }
      if (skipIds.contains(asset.id) || targetIds.contains(asset.id)) {
        continue;
      }
      if (selectPredicate != null) {
        if (!context.mounted) {
          return false;
        }
        final allowed = await selectPredicate!(context, asset, false);
        if (!allowed) {
          continue;
        }
      }
      target.add(asset);
      targetIds.add(asset.id);
    }
    return true;
  }

  Future<void> _toggleSelectAll(BuildContext context) async {
    if (_isBatchUpdating.value || isSingleAssetMode) {
      return;
    }
    final targetPathWrapper = provider.currentPath;
    if (targetPathWrapper == null || provider.currentAssets.isEmpty) {
      return;
    }
    _isBatchUpdating.value = true;
    try {
      if (_areAllSelected(provider)) {
        await _deselectAllInCurrentPath(targetPathWrapper);
      } else {
        await _selectAllInCurrentPath(context, targetPathWrapper);
      }
    } finally {
      if (provider.mounted) {
        _isBatchUpdating.value = false;
      }
    }
  }

  Future<void> _deselectAllInCurrentPath(PathWrapper<AssetPathEntity> targetPathWrapper) async {
    if (targetPathWrapper.path.isAll) {
      provider.selectedAssets = <AssetEntity>[];
      return;
    }
    // Load remaining pages only if there are selected items that may belong to unloaded pages of this album.
    var currentIds = provider.currentAssets.map((a) => a.id).toSet();
    await _loadPagesWhile(targetPathWrapper.path, () {
      currentIds = provider.currentAssets.map((a) => a.id).toSet();
      return provider.selectedAssets.any((a) => !currentIds.contains(a.id));
    });
    if (!provider.mounted || provider.currentPath?.path != targetPathWrapper.path) {
      return;
    }
    currentIds = provider.currentAssets.map((a) => a.id).toSet();
    provider.selectedAssets = provider.selectedAssets.where((a) => !currentIds.contains(a.id)).toList();
  }

  Future<void> _selectAllInCurrentPath(
    BuildContext context,
    PathWrapper<AssetPathEntity> targetPathWrapper,
  ) async {
    if (provider.selectedMaximumAssets) {
      return;
    }
    await _loadPagesWhile(targetPathWrapper.path, () {
      final selectedIds = provider.selectedAssets.map((a) => a.id).toSet();
      final availableCount = provider.currentAssets.where((a) => !selectedIds.contains(a.id)).length;
      return selectedIds.length + availableCount < provider.maxAssets;
    });
    if (!context.mounted || !provider.mounted || provider.currentPath?.path != targetPathWrapper.path) {
      return;
    }
    final updated = List<AssetEntity>.from(provider.selectedAssets);
    final updatedIds = updated.map((a) => a.id).toSet();
    final completed = await _appendUnselectedAssets(context, updated, updatedIds, const <String>{});
    if (completed && provider.mounted && provider.currentPath?.path == targetPathWrapper.path) {
      provider.selectedAssets = updated;
    }
  }

  Future<void> _invertSelection(BuildContext context) async {
    if (_isBatchUpdating.value || isSingleAssetMode) {
      return;
    }
    final targetPathWrapper = provider.currentPath;
    if (targetPathWrapper == null || provider.currentAssets.isEmpty) {
      return;
    }
    _isBatchUpdating.value = true;
    try {
      final oldSelectedIds = provider.selectedAssets.map((a) => a.id).toSet();
      await _loadPagesWhile(targetPathWrapper.path, () {
        var unselectedCount = 0;
        var matchedSelectedCount = 0;
        for (final asset in provider.currentAssets) {
          if (oldSelectedIds.contains(asset.id)) {
            matchedSelectedCount++;
          } else {
            unselectedCount++;
          }
        }
        final keptFromOtherPathsCount = targetPathWrapper.path.isAll ? 0 : (oldSelectedIds.length - matchedSelectedCount);
        final allSelectedAccountedFor = targetPathWrapper.path.isAll || matchedSelectedCount == oldSelectedIds.length;
        return !allSelectedAccountedFor || keptFromOtherPathsCount + unselectedCount < provider.maxAssets;
      });
      if (!context.mounted || !provider.mounted || provider.currentPath?.path != targetPathWrapper.path) {
        return;
      }
      final currentIds = provider.currentAssets.map((a) => a.id).toSet();
      final updated = targetPathWrapper.path.isAll ? <AssetEntity>[] : provider.selectedAssets.where((a) => !currentIds.contains(a.id)).toList();
      final updatedIds = updated.map((a) => a.id).toSet();
      final completed = await _appendUnselectedAssets(context, updated, updatedIds, oldSelectedIds);
      if (completed && provider.mounted && provider.currentPath?.path == targetPathWrapper.path) {
        provider.selectedAssets = updated;
      }
    } finally {
      if (provider.mounted) {
        _isBatchUpdating.value = false;
      }
    }
  }

  Widget _selectionActionsBar(BuildContext context, Color? barColor) {
    final foregroundColor = theme.textTheme.bodyLarge?.color ?? theme.colorScheme.onSurface;
    final disabledColor = theme.textTheme.bodySmall?.color ?? foregroundColor.withValues(alpha: 0.38);
    final buttonStyle = TextButton.styleFrom(
      foregroundColor: foregroundColor,
      disabledForegroundColor: disabledColor,
      iconColor: foregroundColor,
      disabledIconColor: disabledColor,
      minimumSize: const Size(0, _selectionActionsBarHeight),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        color: barColor,
        border: Border(
          bottom: BorderSide(color: theme.dividerColor.withValues(alpha: 0.2)),
        ),
      ),
      child: SizedBox(
        height: _selectionActionsBarHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: ValueListenableBuilder<bool>(
            valueListenable: isSwitchingPath,
            builder: (_, bool switchingPath, Widget? child) => Semantics(
              focusable: !switchingPath,
              hidden: switchingPath,
              child: child,
            ),
            child: ValueListenableBuilder<bool>(
              valueListenable: _isBatchUpdating,
              builder: (BuildContext context, bool isUpdating, _) => ListenableBuilder(
                listenable: provider,
                builder: (BuildContext context, _) {
                  final hasAssets = provider.currentAssets.isNotEmpty;
                  final allSelected = _areAllSelected(provider);
                  final selectedIds = provider.selectedAssets.map((a) => a.id).toSet();
                  final hasSelectionInCurrent = provider.currentAssets.any((a) => selectedIds.contains(a.id));
                  final canToggleAll = !isUpdating && hasAssets && (allSelected || !provider.selectedMaximumAssets);
                  final canInvert = !isUpdating && hasAssets && (!provider.selectedMaximumAssets || hasSelectionInCurrent);

                  return Row(
                    children: <Widget>[
                      Expanded(
                        child: TextButton.icon(
                          style: buttonStyle,
                          onPressed: canToggleAll ? () => unawaited(_toggleSelectAll(context)) : null,
                          icon: Icon(allSelected ? Icons.deselect : Icons.select_all, size: 20),
                          label: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              allSelected ? t.assetPicker.deselectAll : t.assetPicker.selectAll,
                              maxLines: 1,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextButton.icon(
                          style: buttonStyle,
                          onPressed: canInvert ? () => unawaited(_invertSelection(context)) : null,
                          icon: const Icon(Icons.swap_horiz, size: 20),
                          label: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              t.assetPicker.invertSelection,
                              maxLines: 1,
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget bottomActionBar(BuildContext context) {
    final baseColor = theme.bottomAppBarTheme.color;
    final barColor = baseColor?.withValues(
      alpha: baseColor.a * (isAppleOS(context) ? 0.9 : 1),
    );
    final bottomPadding = MediaQuery.paddingOf(context).bottom;
    final children = <Widget>[
      if (isPermissionLimited) accessLimitedBottomTip(context),
      if (!isSingleAssetMode) _selectionActionsBar(context, barColor),
      if (hasBottomActions)
        Container(
          height: bottomActionBarHeight + bottomPadding,
          padding: const EdgeInsets.symmetric(horizontal: 20).copyWith(
            bottom: bottomPadding,
          ),
          color: barColor,
          child: Row(
            children: <Widget>[
              if (isPreviewEnabled) previewButton(context),
              if (isPreviewEnabled || !isSingleAssetMode) const Spacer(),
              if (isPreviewEnabled || !isSingleAssetMode) confirmButton(context),
            ],
          ),
        ),
    ];
    if (children.isEmpty) {
      return const SizedBox.shrink();
    }
    Widget child = Column(
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
    if (isAppleOS(context)) {
      child = ClipRect(
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(
            sigmaX: appleOSBlurRadius,
            sigmaY: appleOSBlurRadius,
          ),
          child: child,
        ),
      );
    }
    return child;
  }
}
