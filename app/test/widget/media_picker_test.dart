import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:localsend_app/util/native/file_picker.dart';
import 'package:localsend_isolates/rust/api/model.dart' show FileMetadata;
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:wechat_assets_picker/wechat_assets_picker.dart';

class _Picker extends AssetPickerDelegate {
  final List<AssetEntity> assets;

  _Picker(this.assets);

  @override
  Future<List<AssetEntity>?> pickAssets(
    BuildContext context, {
    Key? key,
    AssetPickerConfig pickerConfig = const AssetPickerConfig(),
    PermissionRequestOption? permissionRequestOption,
    bool useRootNavigator = true,
    RouteSettings? pageRouteSettings,
    AssetPickerPageRouteBuilder<List<AssetEntity>>? pageRouteBuilder,
  }) async => assets;
}

class _Video extends AssetEntity {
  final File? original;

  _Video(String name, this.original) : super(id: name, typeInt: AssetType.video.index, width: 640, height: 480);

  @override
  Future<File?> get originFile async => original;

  @override
  Future<String> get titleAsync async => id;
}

class _InaccessibleVideo extends _Video {
  _InaccessibleVideo() : super('private-id', null);

  @override
  Future<String> get titleAsync async => throw PlatformException(code: 'not_available');
}

class _File extends Fake implements File {
  @override
  final String path;

  _File(this.path);

  @override
  Future<int> length() async => 123;
}

class _RustApi extends Fake implements RustLibApi {
  @override
  Future<FileMetadata?> crateApiMetadataReadFileMetadata({required String path}) async => null;
}

void main() {
  setUpAll(() => RustLib.initMock(api: _RustApi()));
  tearDown(() => AssetPicker.setPickerDelegate(const AssetPickerDelegate()));

  Future<void> pickMedia(WidgetTester tester, RefenaContainer ref, List<AssetEntity> assets, {List<String> skipped = const []}) async {
    AssetPicker.setPickerDelegate(_Picker(assets));
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    final picking = ref.global.dispatchAsync(PickFileAction(option: FilePickerOption.media, context: context));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    if (skipped.isEmpty) {
      expect(find.byType(AlertDialog), findsNothing);
    } else {
      expect(find.byType(AlertDialog), findsOneWidget);
      for (final label in skipped) {
        expect(find.textContaining(label), findsOneWidget);
      }
      await tester.tap(find.text(t.general.close));
      await tester.pumpAndSettle();
    }
    await picking;
  }

  testWidgets('an unavailable video does not discard the rest of the selection', (tester) async {
    final ref = RefenaContainer();
    ref.redux(selectedSendingFilesProvider).dispatch(AddMessageAction(message: 'existing note'));
    final note = ref.read(selectedSendingFilesProvider).single;
    await pickMedia(
      tester,
      ref,
      [
        _Video('first.mov', _File('/first.mov')),
        _Video('missing.mov', null),
        _Video('last.mov', _File('/last.mov')),
      ],
      skipped: ['missing.mov'],
    );

    expect(ref.read(selectedSendingFilesProvider).map((file) => file.name), [note.name, 'first.mov', 'last.mov']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('reports all skipped videos together even when a filename is unavailable', (tester) async {
    final ref = RefenaContainer();
    await pickMedia(tester, ref, [_Video('missing.mov', null), _InaccessibleVideo()], skipped: ['missing.mov', '#2']);

    expect(ref.read(selectedSendingFilesProvider), isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('readable videos are added without a warning', (tester) async {
    final ref = RefenaContainer();
    await pickMedia(tester, ref, [_Video('ok.mov', _File('/ok.mov'))]);

    expect(ref.read(selectedSendingFilesProvider).single.name, 'ok.mov');
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
