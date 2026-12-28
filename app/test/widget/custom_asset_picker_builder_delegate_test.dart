import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/util/ui/asset_picker_translated_text_delegate.dart';
import 'package:localsend_app/util/ui/custom_asset_picker_builder_delegate.dart';
import 'package:wechat_assets_picker/wechat_assets_picker.dart';

class _FakeAssetPickerProvider extends DefaultAssetPickerProvider {
  _FakeAssetPickerProvider({
    required Map<String, List<AssetEntity>> assetsByPath,
    required List<PathWrapper<AssetPathEntity>> initialPaths,
    super.maxAssets = 999,
    super.pageSize = 4,
    super.selectedAssets,
  }) : _assetsByPath = assetsByPath,
       super.forTest(requestType: RequestType.common) {
    paths = initialPaths;
    if (initialPaths.isNotEmpty) {
      currentPath = initialPaths.first;
      final firstAssets = _assetsByPath[initialPaths.first.path.id] ?? const <AssetEntity>[];
      currentAssets = firstAssets.take(pageSize).toList();
      totalAssetsCount = firstAssets.length;
      hasAssetsToDisplay = currentAssets.isNotEmpty;
      isAssetsEmpty = currentAssets.isEmpty;
    }
  }

  final Map<String, List<AssetEntity>> _assetsByPath;
  int loadMoreCallCount = 0;

  @override
  Future<void> getAssetsFromPath([int? page, AssetPathEntity? path]) async {
    final targetPath = path ?? currentPath!.path;
    final targetPage = page ?? currentAssetsListPage;
    await Future<void>.delayed(Duration.zero);
    if (!mounted) {
      return;
    }
    if (targetPage > 0) {
      loadMoreCallCount++;
    }
    final all = _assetsByPath[targetPath.id] ?? const <AssetEntity>[];
    final start = targetPage * pageSize;
    final next = start >= all.length ? const <AssetEntity>[] : all.skip(start).take(pageSize).toList();
    if (targetPage == 0) {
      currentAssets = next;
    } else if (next.isNotEmpty) {
      currentAssets = <AssetEntity>[...currentAssets, ...next];
    }
    totalAssetsCount = all.length;
    hasAssetsToDisplay = currentAssets.isNotEmpty;
    isAssetsEmpty = currentAssets.isEmpty;
  }

  @override
  Future<void> switchPath([PathWrapper<AssetPathEntity>? path]) async {
    if (path == null) return;
    currentPath = path;
    await getAssetsFromPath(0, path.path);
  }
}

List<AssetEntity> _makeAssets(String prefix, int count) {
  return List<AssetEntity>.generate(
    count,
    (index) => AssetEntity(
      id: '$prefix-$index',
      typeInt: AssetType.audio.index,
      width: 100,
      height: 100,
      title: '$prefix-$index',
    ),
  );
}

Widget _buildPicker({
  required DefaultAssetPickerProvider provider,
  bool accessibleNavigation = true,
  double textScaleFactor = 1.0,
  Size size = const Size(360, 720),
}) {
  final delegate = CustomAssetPickerBuilderDelegate(
    provider: provider,
    initialPermission: PermissionState.authorized,
    textDelegate: const TranslatedAssetPickerTextDelegate(),
  );
  return TranslationProvider(
    child: MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          accessibleNavigation: accessibleNavigation,
          textScaler: TextScaler.linear(textScaleFactor),
        ),
        child: AssetPicker<AssetEntity, AssetPathEntity, CustomAssetPickerBuilderDelegate>(
          permissionRequestOption: const PermissionRequestOption(
            androidPermission: AndroidPermission(type: RequestType.common, mediaLocation: false),
          ),
          builder: delegate,
        ),
      ),
    ),
  );
}

void main() {
  setUp(() {
    LocaleSettings.setLocaleRawSync('en');
  });

  testWidgets('Select all loads remaining pages, toggles to Deselect all, and clears selection', (tester) async {
    final assets = _makeAssets('recent', 120);
    final path = AssetPathEntity(id: 'all', name: 'Recents', isAll: true);
    final provider = _FakeAssetPickerProvider(
      assetsByPath: {'all': assets},
      initialPaths: [PathWrapper<AssetPathEntity>(path: path, assetCount: assets.length)],
      pageSize: 48,
    );

    await tester.pumpWidget(_buildPicker(provider: provider));
    await tester.pump();

    expect(provider.currentAssets.length, 48);
    expect(find.text(t.assetPicker.selectAll), findsOneWidget);
    expect(find.text(t.assetPicker.invertSelection), findsOneWidget);

    await tester.tap(find.text(t.assetPicker.selectAll));
    await tester.pumpAndSettle();

    expect(provider.selectedAssets.map((a) => a.id).toList(), assets.map((a) => a.id).toList());
    expect(provider.loadMoreCallCount, 2);
    expect(find.text(t.assetPicker.deselectAll), findsOneWidget);
    expect(find.text(t.assetPicker.selectAll), findsNothing);

    await tester.tap(find.text(t.assetPicker.deselectAll));
    await tester.pump();

    expect(provider.selectedAssets, isEmpty);
    expect(find.text(t.assetPicker.selectAll), findsOneWidget);
  });

  testWidgets('Invert selection flips selection across pages and preserves other albums', (tester) async {
    final cameraAssets = _makeAssets('cam', 60);
    final otherAsset = _makeAssets('other', 1).single;
    final cameraPath = AssetPathEntity(id: 'cam', name: 'Camera', isAll: false);
    final provider = _FakeAssetPickerProvider(
      assetsByPath: {'cam': cameraAssets},
      initialPaths: [PathWrapper<AssetPathEntity>(path: cameraPath, assetCount: cameraAssets.length)],
      pageSize: 48,
      selectedAssets: [otherAsset, cameraAssets[0], cameraAssets[2]],
    );

    await tester.pumpWidget(_buildPicker(provider: provider));
    await tester.pump();

    await tester.tap(find.text(t.assetPicker.invertSelection));
    await tester.pumpAndSettle();

    final expectedInverted = [
      otherAsset.id,
      ...cameraAssets.where((a) => a.id != cameraAssets[0].id && a.id != cameraAssets[2].id).map((a) => a.id),
    ];
    expect(provider.selectedAssets.map((a) => a.id).toList(), expectedInverted);

    // Deselecting in a specific album removes only assets from that album.
    await tester.tap(find.text(t.assetPicker.selectAll));
    await tester.pumpAndSettle();
    expect(provider.selectedAssets.length, 61);

    await tester.tap(find.text(t.assetPicker.deselectAll));
    await tester.pump();
    expect(provider.selectedAssets.map((a) => a.id).toList(), [otherAsset.id]);
  });

  testWidgets('Respects maxAssets cap when selecting all and inverting', (tester) async {
    final assets = _makeAssets('recent', 140);
    final path = AssetPathEntity(id: 'all', name: 'Recents', isAll: true);
    final provider = _FakeAssetPickerProvider(
      assetsByPath: {'all': assets},
      initialPaths: [PathWrapper<AssetPathEntity>(path: path, assetCount: assets.length)],
      maxAssets: 60,
      pageSize: 48,
    );

    await tester.pumpWidget(_buildPicker(provider: provider));
    await tester.pump();

    await tester.tap(find.text(t.assetPicker.selectAll));
    await tester.pumpAndSettle();

    expect(provider.selectedAssets.map((a) => a.id).toList(), assets.take(60).map((a) => a.id).toList());
    expect(provider.loadMoreCallCount, 1); // Stops once enough assets are loaded for maxAssets = 60.
    expect(find.text(t.assetPicker.deselectAll), findsOneWidget);

    await tester.tap(find.text(t.assetPicker.invertSelection));
    await tester.pumpAndSettle();

    expect(provider.selectedAssets.map((a) => a.id).toList(), assets.skip(60).take(60).map((a) => a.id).toList());
  });

  testWidgets('Hides selection action buttons in single-asset mode', (tester) async {
    final assets = _makeAssets('recent', 4);
    final path = AssetPathEntity(id: 'all', name: 'Recents', isAll: true);
    final provider = _FakeAssetPickerProvider(
      assetsByPath: {'all': assets},
      initialPaths: [PathWrapper<AssetPathEntity>(path: path, assetCount: assets.length)],
      maxAssets: 1,
    );

    await tester.pumpWidget(_buildPicker(provider: provider));
    await tester.pump();

    expect(find.text(t.assetPicker.selectAll), findsNothing);
    expect(find.text(t.assetPicker.invertSelection), findsNothing);
  });

  testWidgets('Does not overflow on narrow screens with large accessibility text', (tester) async {
    final assets = _makeAssets('recent', 4);
    final path = AssetPathEntity(id: 'all', name: 'Recents', isAll: true);
    final provider = _FakeAssetPickerProvider(
      assetsByPath: {'all': assets},
      initialPaths: [PathWrapper<AssetPathEntity>(path: path, assetCount: assets.length)],
    );

    await tester.pumpWidget(
      _buildPicker(
        provider: provider,
        accessibleNavigation: true,
        textScaleFactor: 2.0,
        size: const Size(320, 640),
      ),
    );
    await tester.pump();

    expect(find.text(t.assetPicker.selectAll), findsOneWidget);
    expect(find.text(t.assetPicker.invertSelection), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
