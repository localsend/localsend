///
/// Generated file. Do not edit.
///
// coverage:ignore-file
// ignore_for_file: type=lint, unused_import

import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';
import 'package:slang/generated.dart';
import 'strings.g.dart';

// Path: <root>
class TranslationsVi extends Translations with BaseTranslations<AppLocale, Translations> {
  /// You can call this constructor and build your own translation instance of this locale.
  /// Constructing via the enum [AppLocale.build] is preferred.
  TranslationsVi({
    Map<String, Node>? overrides,
    PluralResolver? cardinalResolver,
    PluralResolver? ordinalResolver,
    TranslationMetadata<AppLocale, Translations>? meta,
  }) : assert(overrides == null, 'Set "translation_overrides: true" in order to enable this feature.'),
       $meta =
           meta ??
           TranslationMetadata(
             locale: AppLocale.vi,
             overrides: overrides ?? {},
             cardinalResolver: cardinalResolver,
             ordinalResolver: ordinalResolver,
           ),
       super(cardinalResolver: cardinalResolver, ordinalResolver: ordinalResolver);

  /// Metadata for the translations of <vi>.
  @override
  final TranslationMetadata<AppLocale, Translations> $meta;

  late final TranslationsVi _root = this; // ignore: unused_field

  @override
  TranslationsVi $copyWith({TranslationMetadata<AppLocale, Translations>? meta}) => TranslationsVi(meta: meta ?? this.$meta);

  // Translations
  @override
  String get appName => 'LocalSend';
  @override
  late final _Translations$general$vi general = _Translations$general$vi._(_root);
  @override
  late final _Translations$receiveTab$vi receiveTab = _Translations$receiveTab$vi._(_root);
  @override
  late final _Translations$sendTab$vi sendTab = _Translations$sendTab$vi._(_root);
  @override
  late final _Translations$settingsTab$vi settingsTab = _Translations$settingsTab$vi._(_root);
  @override
  late final _Translations$troubleshootPage$vi troubleshootPage = _Translations$troubleshootPage$vi._(_root);
  @override
  late final _Translations$networkInterfacesPage$vi networkInterfacesPage = _Translations$networkInterfacesPage$vi._(_root);
  @override
  late final _Translations$receiveHistoryPage$vi receiveHistoryPage = _Translations$receiveHistoryPage$vi._(_root);
  @override
  late final _Translations$apkPickerPage$vi apkPickerPage = _Translations$apkPickerPage$vi._(_root);
  @override
  late final _Translations$selectedFilesPage$vi selectedFilesPage = _Translations$selectedFilesPage$vi._(_root);
  @override
  late final _Translations$deviceDetailsPage$vi deviceDetailsPage = _Translations$deviceDetailsPage$vi._(_root);
  @override
  late final _Translations$verifyPage$vi verifyPage = _Translations$verifyPage$vi._(_root);
  @override
  late final _Translations$receivePage$vi receivePage = _Translations$receivePage$vi._(_root);
  @override
  late final _Translations$receiveOptionsPage$vi receiveOptionsPage = _Translations$receiveOptionsPage$vi._(_root);
  @override
  late final _Translations$sendPage$vi sendPage = _Translations$sendPage$vi._(_root);
  @override
  late final _Translations$progressPage$vi progressPage = _Translations$progressPage$vi._(_root);
  @override
  late final _Translations$webSharePage$vi webSharePage = _Translations$webSharePage$vi._(_root);
  @override
  late final _Translations$webReceivePage$vi webReceivePage = _Translations$webReceivePage$vi._(_root);
  @override
  late final _Translations$aboutPage$vi aboutPage = _Translations$aboutPage$vi._(_root);
  @override
  late final _Translations$donationPage$vi donationPage = _Translations$donationPage$vi._(_root);
  @override
  late final _Translations$changelogPage$vi changelogPage = _Translations$changelogPage$vi._(_root);
  @override
  late final _Translations$whatsNewPage$vi whatsNewPage = _Translations$whatsNewPage$vi._(_root);
  @override
  late final _Translations$dialogs$vi dialogs = _Translations$dialogs$vi._(_root);
  @override
  late final _Translations$sanitization$vi sanitization = _Translations$sanitization$vi._(_root);
  @override
  late final _Translations$tray$vi tray = _Translations$tray$vi._(_root);
  @override
  late final _Translations$web$vi web = _Translations$web$vi._(_root);
  @override
  late final _Translations$assetPicker$vi assetPicker = _Translations$assetPicker$vi._(_root);
  @override
  late final _Translations$debugPage$vi debugPage = _Translations$debugPage$vi._(_root);
}

// Path: general
class _Translations$general$vi extends Translations$general$en {
  _Translations$general$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get accept => 'Chấp nhận';
  @override
  String get accepted => 'Đã chấp nhận';
  @override
  String get add => 'Thêm';
  @override
  String get advanced => 'Nâng cao';
  @override
  String get cancel => 'Hủy';
  @override
  String get close => 'Đóng';
  @override
  String get confirm => 'Xác nhận';
  @override
  String get continueStr => 'Tiếp tục';
  @override
  String get copy => 'Sao chép';
  @override
  String get copiedToClipboard => 'Đã sao chép vào bộ nhớ tạm';
  @override
  String get decline => 'Từ chối';
  @override
  String get done => 'Xong';
  @override
  String get delete => 'Xóa';
  @override
  String get edit => 'Sửa';
  @override
  String get error => 'Lỗi';
  @override
  String get example => 'Ví dụ';
  @override
  String get files => 'Tập tin';
  @override
  String get finished => 'Đã hoàn tất';
  @override
  String get hide => 'Ẩn';
  @override
  String get off => 'Tắt';
  @override
  String get offline => 'Ngoại tuyến';
  @override
  String get on => 'Bật';
  @override
  String get online => 'Trực tuyến';
  @override
  String get open => 'Mở';
  @override
  String get queue => 'Đang chờ';
  @override
  String get quickSave => 'Lưu nhanh';
  @override
  String get quickSaveFromFavorites => 'Lưu nhanh từ thiết bị yêu thích';
  @override
  String get renamed => 'Đã đổi tên';
  @override
  String get reset => 'Hoàn tác thay đổi';
  @override
  String get restart => 'Khởi động lại';
  @override
  String get settings => 'Cài đặt';
  @override
  String get skipped => 'Đã bỏ qua';
  @override
  String get start => 'Bắt đầu';
  @override
  String get stop => 'Dừng';
  @override
  String get save => 'Lưu';
  @override
  String get unchanged => 'Giữ nguyên';
  @override
  String get unknown => 'Không rõ';
  @override
  String get noItemInClipboard => 'Bộ nhớ tạm trống.';
  @override
  String copiedItem({required Object name}) => 'Đã sao chép ${name} vào bộ nhớ tạm.';
}

// Path: receiveTab
class _Translations$receiveTab$vi extends Translations$receiveTab$en {
  _Translations$receiveTab$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Nhận';
  @override
  late final _Translations$receiveTab$infoBox$vi infoBox = _Translations$receiveTab$infoBox$vi._(_root);
  @override
  late final _Translations$receiveTab$quickSave$vi quickSave = _Translations$receiveTab$quickSave$vi._(_root);
  @override
  String get link => 'Nhận qua liên kết';
}

// Path: sendTab
class _Translations$sendTab$vi extends Translations$sendTab$en {
  _Translations$sendTab$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Gửi';
  @override
  late final _Translations$sendTab$selection$vi selection = _Translations$sendTab$selection$vi._(_root);
  @override
  late final _Translations$sendTab$picker$vi picker = _Translations$sendTab$picker$vi._(_root);
  @override
  String get shareIntentInfo => 'Bạn cũng có thể chọn tập tin bằng tính năng “Chia sẻ” trên thiết bị di động.';
  @override
  String get nearbyDevices => 'Thiết bị lân cận';
  @override
  String get thisDevice => 'Thiết bị này';
  @override
  String get scan => 'Tìm thiết bị';
  @override
  String get manualSending => 'Gửi thủ công';
  @override
  String get sendMode => 'Chế độ gửi';
  @override
  late final _Translations$sendTab$sendModes$vi sendModes = _Translations$sendTab$sendModes$vi._(_root);
  @override
  String get sendModeHelp => 'Giải thích';
  @override
  String get help => 'Hãy đảm bảo cả hai thiết bị cùng kết nối với một mạng Wi-Fi.';
  @override
  String get placeItems => 'Thả tập tin vào đây để chia sẻ.';
}

// Path: settingsTab
class _Translations$settingsTab$vi extends Translations$settingsTab$en {
  _Translations$settingsTab$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Cài đặt';
  @override
  late final _Translations$settingsTab$general$vi general = _Translations$settingsTab$general$vi._(_root);
  @override
  late final _Translations$settingsTab$receive$vi receive = _Translations$settingsTab$receive$vi._(_root);
  @override
  late final _Translations$settingsTab$send$vi send = _Translations$settingsTab$send$vi._(_root);
  @override
  late final _Translations$settingsTab$network$vi network = _Translations$settingsTab$network$vi._(_root);
  @override
  late final _Translations$settingsTab$other$vi other = _Translations$settingsTab$other$vi._(_root);
  @override
  String get advancedSettings => 'Cài đặt nâng cao';
}

// Path: troubleshootPage
class _Translations$troubleshootPage$vi extends Translations$troubleshootPage$en {
  _Translations$troubleshootPage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Khắc phục sự cố';
  @override
  String get subTitle => 'Nếu ứng dụng hoạt động không như mong đợi, hãy thử các cách khắc phục dưới đây.';
  @override
  String get solution => 'Giải pháp:';
  @override
  String get fixButton => 'Sửa lỗi tự động';
  @override
  late final _Translations$troubleshootPage$firewall$vi firewall = _Translations$troubleshootPage$firewall$vi._(_root);
  @override
  late final _Translations$troubleshootPage$noDiscovery$vi noDiscovery = _Translations$troubleshootPage$noDiscovery$vi._(_root);
  @override
  late final _Translations$troubleshootPage$noConnection$vi noConnection = _Translations$troubleshootPage$noConnection$vi._(_root);
}

// Path: networkInterfacesPage
class _Translations$networkInterfacesPage$vi extends Translations$networkInterfacesPage$en {
  _Translations$networkInterfacesPage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Giao diện mạng';
  @override
  String get info =>
      'Mặc định, LocalSend dùng tất cả các giao diện mạng có sẵn. Bạn có thể loại trừ những mạng không muốn dùng tại đây. Hãy khởi động lại máy chủ để áp dụng thay đổi.';
  @override
  String get preview => 'Xem trước';
  @override
  String get whitelist => 'Cho phép';
  @override
  String get blacklist => 'Chặn';
}

// Path: receiveHistoryPage
class _Translations$receiveHistoryPage$vi extends Translations$receiveHistoryPage$en {
  _Translations$receiveHistoryPage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Lịch sử';
  @override
  String get openFolder => 'Mở thư mục';
  @override
  String get deleteHistory => 'Xóa lịch sử';
  @override
  String get empty => 'Chưa có tập tin nào trong lịch sử.';
  @override
  late final _Translations$receiveHistoryPage$entryActions$vi entryActions = _Translations$receiveHistoryPage$entryActions$vi._(_root);
}

// Path: apkPickerPage
class _Translations$apkPickerPage$vi extends Translations$apkPickerPage$en {
  _Translations$apkPickerPage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Ứng dụng (APK)';
  @override
  String get excludeSystemApps => 'Loại trừ ứng dụng hệ thống';
  @override
  String get excludeAppsWithoutLaunchIntent => 'Loại trừ các ứng dụng không thể khởi chạy';
  @override
  String apps({required Object n}) => '${n} ứng dụng';
  @override
  String get selectMultiple => 'Chọn nhiều ứng dụng';
  @override
  String addApps({required num n}) => (_root.$meta.cardinalResolver ?? PluralResolvers.cardinal('vi'))(
    n,
    one: 'Thêm 1 ứng dụng',
    other: 'Thêm ${n} ứng dụng',
  );
}

// Path: selectedFilesPage
class _Translations$selectedFilesPage$vi extends Translations$selectedFilesPage$en {
  _Translations$selectedFilesPage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get deleteAll => 'Bỏ chọn tất cả';
}

// Path: deviceDetailsPage
class _Translations$deviceDetailsPage$vi extends Translations$deviceDetailsPage$en {
  _Translations$deviceDetailsPage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Chi tiết thiết bị';
  @override
  String get favorite => 'Yêu thích';
  @override
  String get verify => 'Xác minh';
  @override
  late final _Translations$deviceDetailsPage$info$vi info = _Translations$deviceDetailsPage$info$vi._(_root);
  @override
  late final _Translations$deviceDetailsPage$channels$vi channels = _Translations$deviceDetailsPage$channels$vi._(_root);
  @override
  late final _Translations$deviceDetailsPage$logs$vi logs = _Translations$deviceDetailsPage$logs$vi._(_root);
}

// Path: verifyPage
class _Translations$verifyPage$vi extends Translations$verifyPage$en {
  _Translations$verifyPage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Xác minh';
  @override
  String get icons => 'Biểu tượng';
  @override
  String get text => 'Văn bản';
  @override
  String get question => 'Nội dung hiển thị trên hai thiết bị có giống nhau không?';
}

// Path: receivePage
class _Translations$receivePage$vi extends Translations$receivePage$en {
  _Translations$receivePage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String subTitle({required num n}) => (_root.$meta.cardinalResolver ?? PluralResolvers.cardinal('vi'))(
    n,
    one: 'muốn gửi cho bạn một tập tin',
    other: 'muốn gửi cho bạn ${n} tập tin',
  );
  @override
  String get subTitleMessage => 'đã gửi cho bạn một tin nhắn:';
  @override
  String get subTitleLink => 'đã gửi cho bạn một liên kết:';
  @override
  String get canceled => 'Người gửi đã hủy yêu cầu.';
}

// Path: receiveOptionsPage
class _Translations$receiveOptionsPage$vi extends Translations$receiveOptionsPage$en {
  _Translations$receiveOptionsPage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Tùy chọn';
  @override
  String get destination => _root.settingsTab.receive.destination;
  @override
  String get appDirectory => '(Thư mục LocalSend)';
  @override
  String get saveToGallery => _root.settingsTab.receive.saveToGallery;
  @override
  String get saveToGalleryOff => 'Đã tự động tắt vì có thư mục trong danh sách nhận.';
}

// Path: sendPage
class _Translations$sendPage$vi extends Translations$sendPage$en {
  _Translations$sendPage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String calculatingChecksum({required Object curr, required Object n}) => 'Đang tính mã kiểm tra (${curr}/${n})';
  @override
  String get waiting => 'Đang chờ phản hồi…';
  @override
  String get rejected => 'Người nhận đã từ chối yêu cầu.';
  @override
  String get tooManyAttempts => _root.web.tooManyAttempts;
  @override
  String get busy => 'Người nhận đang xử lý yêu cầu khác.';
}

// Path: progressPage
class _Translations$progressPage$vi extends Translations$progressPage$en {
  _Translations$progressPage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get titleSending => 'Đang gửi tập tin';
  @override
  String get titleReceiving => 'Đang nhận tập tin';
  @override
  String get savedToGallery => 'Đã lưu vào thư viện ảnh';
  @override
  late final _Translations$progressPage$total$vi total = _Translations$progressPage$total$vi._(_root);
  @override
  late final _Translations$progressPage$remainingTime$vi remainingTime = _Translations$progressPage$remainingTime$vi._(_root);
}

// Path: webSharePage
class _Translations$webSharePage$vi extends Translations$webSharePage$en {
  _Translations$webSharePage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Chia sẻ qua liên kết';
  @override
  String get loading => 'Đang khởi động máy chủ…';
  @override
  String get stopping => 'Đang dừng máy chủ…';
  @override
  String get error => 'Đã xảy ra lỗi khi khởi động máy chủ.';
  @override
  String openLink({required num n}) => (_root.$meta.cardinalResolver ?? PluralResolvers.cardinal('vi'))(
    n,
    one: 'Mở liên kết này trong trình duyệt:',
    other: 'Mở một trong các liên kết sau trong trình duyệt:',
  );
  @override
  String get requests => 'Yêu cầu';
  @override
  String get noRequests => 'Chưa có yêu cầu nào.';
  @override
  String get encryption => _root.settingsTab.network.encryption;
  @override
  String get autoAccept => 'Tự động chấp nhận yêu cầu';
  @override
  String get requirePin => 'Yêu cầu mã PIN';
  @override
  String pinHint({required Object pin}) => 'Mã PIN: ${pin}';
  @override
  String get encryptionHint => 'LocalSend sử dụng chứng chỉ tự ký. Bạn cần chấp nhận chứng chỉ này trong trình duyệt.';
  @override
  String pendingRequests({required Object n}) => 'Yêu cầu đang chờ: ${n}';
}

// Path: webReceivePage
class _Translations$webReceivePage$vi extends Translations$webReceivePage$en {
  _Translations$webReceivePage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Nhận qua liên kết';
}

// Path: aboutPage
class _Translations$aboutPage$vi extends Translations$aboutPage$en {
  _Translations$aboutPage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Giới thiệu LocalSend';
  @override
  List<String> get description => [
    'LocalSend là ứng dụng miễn phí, có mã nguồn mở. Bạn có thể chia sẻ tập tin và tin nhắn một cách an toàn với các thiết bị ở gần qua mạng nội bộ mà không cần kết nối Internet.',
    'LocalSend có sẵn trên Android, iOS, macOS, Windows và Linux. Bạn có thể xem tất cả các bản tải xuống trên trang chủ của ứng dụng.',
  ];
  @override
  String get author => 'Tác giả';
  @override
  String get contributors => 'Người đóng góp';
  @override
  String get packagers => 'Người đóng gói';
  @override
  String get translators => 'Người dịch';
  @override
  String get homepage => 'Trang chủ';
  @override
  String sourceCode({required Object host}) => 'Mã nguồn (${host})';
  @override
  String get license => 'Giấy phép Apache 2.0';
  @override
  String get notices => 'Thông báo giấy phép';
}

// Path: donationPage
class _Translations$donationPage$vi extends Translations$donationPage$en {
  _Translations$donationPage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Ủng hộ';
  @override
  String get info => 'LocalSend miễn phí, có mã nguồn mở và không có quảng cáo. Nếu thích ứng dụng, bạn có thể đóng góp để hỗ trợ nhóm phát triển.';
  @override
  String donate({required Object amount}) => 'Ủng hộ ${amount}';
  @override
  String get thanks => 'Xin chân thành cảm ơn!';
  @override
  String get restore => 'Khôi phục giao dịch ủng hộ';
}

// Path: changelogPage
class _Translations$changelogPage$vi extends Translations$changelogPage$en {
  _Translations$changelogPage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Lịch sử thay đổi';
}

// Path: whatsNewPage
class _Translations$whatsNewPage$vi extends Translations$whatsNewPage$en {
  _Translations$whatsNewPage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String title({required Object version}) => 'Có gì mới trong phiên bản ${version}?';
  @override
  late final _Translations$whatsNewPage$changes$vi changes = _Translations$whatsNewPage$changes$vi._(_root);
}

// Path: dialogs
class _Translations$dialogs$vi extends Translations$dialogs$en {
  _Translations$dialogs$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  late final _Translations$dialogs$addFile$vi addFile = _Translations$dialogs$addFile$vi._(_root);
  @override
  late final _Translations$dialogs$openFile$vi openFile = _Translations$dialogs$openFile$vi._(_root);
  @override
  late final _Translations$dialogs$addressInput$vi addressInput = _Translations$dialogs$addressInput$vi._(_root);
  @override
  late final _Translations$dialogs$cancelSession$vi cancelSession = _Translations$dialogs$cancelSession$vi._(_root);
  @override
  late final _Translations$dialogs$cannotOpenFile$vi cannotOpenFile = _Translations$dialogs$cannotOpenFile$vi._(_root);
  @override
  late final _Translations$dialogs$encryptionDisabledNotice$vi encryptionDisabledNotice = _Translations$dialogs$encryptionDisabledNotice$vi._(_root);
  @override
  late final _Translations$dialogs$errorDialog$vi errorDialog = _Translations$dialogs$errorDialog$vi._(_root);
  @override
  late final _Translations$dialogs$favoriteDialog$vi favoriteDialog = _Translations$dialogs$favoriteDialog$vi._(_root);
  @override
  late final _Translations$dialogs$favoriteDeleteDialog$vi favoriteDeleteDialog = _Translations$dialogs$favoriteDeleteDialog$vi._(_root);
  @override
  late final _Translations$dialogs$favoriteEditDialog$vi favoriteEditDialog = _Translations$dialogs$favoriteEditDialog$vi._(_root);
  @override
  late final _Translations$dialogs$fileInfo$vi fileInfo = _Translations$dialogs$fileInfo$vi._(_root);
  @override
  late final _Translations$dialogs$fileNameInput$vi fileNameInput = _Translations$dialogs$fileNameInput$vi._(_root);
  @override
  late final _Translations$dialogs$historyClearDialog$vi historyClearDialog = _Translations$dialogs$historyClearDialog$vi._(_root);
  @override
  late final _Translations$dialogs$localNetworkUnauthorized$vi localNetworkUnauthorized = _Translations$dialogs$localNetworkUnauthorized$vi._(_root);
  @override
  late final _Translations$dialogs$messageInput$vi messageInput = _Translations$dialogs$messageInput$vi._(_root);
  @override
  late final _Translations$dialogs$noFiles$vi noFiles = _Translations$dialogs$noFiles$vi._(_root);
  @override
  late final _Translations$dialogs$noPermission$vi noPermission = _Translations$dialogs$noPermission$vi._(_root);
  @override
  late final _Translations$dialogs$notAvailableOnPlatform$vi notAvailableOnPlatform = _Translations$dialogs$notAvailableOnPlatform$vi._(_root);
  @override
  late final _Translations$dialogs$qr$vi qr = _Translations$dialogs$qr$vi._(_root);
  @override
  late final _Translations$dialogs$quickActions$vi quickActions = _Translations$dialogs$quickActions$vi._(_root);
  @override
  late final _Translations$dialogs$quickSaveNotice$vi quickSaveNotice = _Translations$dialogs$quickSaveNotice$vi._(_root);
  @override
  late final _Translations$dialogs$quickSaveFromFavoritesNotice$vi quickSaveFromFavoritesNotice =
      _Translations$dialogs$quickSaveFromFavoritesNotice$vi._(_root);
  @override
  late final _Translations$dialogs$pin$vi pin = _Translations$dialogs$pin$vi._(_root);
  @override
  late final _Translations$dialogs$sendModeHelp$vi sendModeHelp = _Translations$dialogs$sendModeHelp$vi._(_root);
  @override
  late final _Translations$dialogs$zoom$vi zoom = _Translations$dialogs$zoom$vi._(_root);
}

// Path: sanitization
class _Translations$sanitization$vi extends Translations$sanitization$en {
  _Translations$sanitization$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get empty => 'Tên tập tin không được để trống';
  @override
  String get invalid => 'Tên tập tin chứa ký tự không hợp lệ';
}

// Path: tray
class _Translations$tray$vi extends Translations$tray$en {
  _Translations$tray$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get open => _root.general.open;
  @override
  String get close => 'Thoát LocalSend';
  @override
  String get closeWindows => 'Thoát';
}

// Path: web
class _Translations$web$vi extends Translations$web$en {
  _Translations$web$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get waiting => _root.sendPage.waiting;
  @override
  String get enterPin => 'Nhập mã PIN';
  @override
  String get invalidPin => 'Sai mã PIN';
  @override
  String get tooManyAttempts => 'Đã thử quá nhiều lần';
  @override
  String get rejected => 'Đã từ chối';
  @override
  String get files => 'Tập tin';
  @override
  String get fileName => 'Tên tập tin';
  @override
  String get size => 'Dung lượng';
}

// Path: assetPicker
class _Translations$assetPicker$vi extends Translations$assetPicker$en {
  _Translations$assetPicker$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get confirm => 'Xác nhận';
  @override
  String get cancel => 'Hủy';
  @override
  String get edit => 'Sửa';
  @override
  String get gifIndicator => 'GIF';
  @override
  String get loadFailed => 'Không tải được';
  @override
  String get original => 'Bản gốc';
  @override
  String get preview => 'Xem trước';
  @override
  String get select => 'Chọn';
  @override
  String get emptyList => 'Danh sách trống';
  @override
  String get unSupportedAssetType => 'Loại tập tin này không được hỗ trợ.';
  @override
  String get unableToAccessAll => 'Không thể truy cập tất cả tập tin trên thiết bị';
  @override
  String get viewingLimitedAssetsTip => 'Chỉ hiển thị các tập tin và album mà ứng dụng có thể truy cập.';
  @override
  String get changeAccessibleLimitedAssets => 'Nhấn để cập nhật danh sách tập tin mà ứng dụng có thể truy cập.';
  @override
  String get accessAllTip =>
      'Ứng dụng chỉ có thể truy cập một số tập tin trên thiết bị. Hãy vào phần cài đặt hệ thống và cho phép ứng dụng truy cập tất cả ảnh và video.';
  @override
  String get goToSystemSettings => 'Mở cài đặt hệ thống';
  @override
  String get accessLimitedAssets => 'Tiếp tục với quyền truy cập hạn chế';
  @override
  String get accessiblePathName => 'Các tập tin có thể truy cập';
  @override
  String get sTypeAudioLabel => 'Âm thanh';
  @override
  String get sTypeImageLabel => 'Ảnh';
  @override
  String get sTypeVideoLabel => 'Video';
  @override
  String get sTypeOtherLabel => 'Nội dung đa phương tiện khác';
  @override
  String get sActionPlayHint => 'phát';
  @override
  String get sActionPreviewHint => 'xem trước';
  @override
  String get sActionSelectHint => 'chọn';
  @override
  String get sActionSwitchPathLabel => 'đổi thư mục';
  @override
  String get sActionUseCameraHint => 'dùng máy ảnh';
  @override
  String get sNameDurationLabel => 'thời lượng';
  @override
  String get sUnitAssetCountLabel => 'số lượng';
}

// Path: debugPage
class _Translations$debugPage$vi extends Translations$debugPage$en {
  _Translations$debugPage$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Gỡ lỗi';
  @override
  String get debugMode => 'Chế độ gỡ lỗi';
  @override
  String get portableMode => 'Chế độ chạy không cần cài đặt';
  @override
  String get executablePath => 'Đường dẫn tập tin thực thi';
  @override
  String get workingDir => 'Thư mục làm việc';
  @override
  String get settingsPath => 'Đường dẫn tập tin cài đặt';
  @override
  String get appArguments => 'Tham số khởi chạy';
  @override
  String get more => 'Mục khác';
  @override
  String get security => 'Bảo mật';
  @override
  String get discovery => 'Tìm thiết bị';
  @override
  String get httpLogs => 'Nhật ký HTTP';
  @override
  String get tracing => 'Theo dõi Refena';
  @override
  String get clearSettings => 'Xóa cài đặt';
  @override
  String get securityTitle => 'Gỡ lỗi bảo mật';
  @override
  String get reset => 'Đặt lại';
  @override
  String get fingerprint => 'Dấu vân tay SHA-256 của chứng chỉ';
  @override
  String get certificate => 'Chứng chỉ';
  @override
  String get privateKey => 'Khóa riêng';
  @override
  String get publicKey => 'Khóa công khai';
  @override
  String get discoveryTitle => 'Gỡ lỗi tìm thiết bị';
  @override
  String get copyLogs => 'Sao chép toàn bộ nhật ký';
  @override
  String get copiedHttp => 'Đã sao chép nhật ký HTTP vào bộ nhớ tạm.';
  @override
  String get copiedDiscovery => 'Đã sao chép nhật ký tìm thiết bị vào bộ nhớ tạm.';
  @override
  String copyFailed({required Object error}) => 'Không thể sao chép nhật ký: ${error}';
  @override
  String get announce => 'Thông báo';
  @override
  String get clear => 'Xóa nhật ký';
}

// Path: receiveTab.infoBox
class _Translations$receiveTab$infoBox$vi extends Translations$receiveTab$infoBox$en {
  _Translations$receiveTab$infoBox$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get ip => 'IP:';
  @override
  String get port => 'Cổng:';
  @override
  String get alias => 'Tên thiết bị:';
}

// Path: receiveTab.quickSave
class _Translations$receiveTab$quickSave$vi extends Translations$receiveTab$quickSave$en {
  _Translations$receiveTab$quickSave$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get off => _root.general.off;
  @override
  String get favorites => 'Yêu thích';
  @override
  String get on => _root.general.on;
}

// Path: sendTab.selection
class _Translations$sendTab$selection$vi extends Translations$sendTab$selection$en {
  _Translations$sendTab$selection$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Mục đã chọn';
  @override
  String files({required Object files}) => 'Số tập tin: ${files}';
  @override
  String size({required Object size}) => 'Dung lượng: ${size}';
}

// Path: sendTab.picker
class _Translations$sendTab$picker$vi extends Translations$sendTab$picker$en {
  _Translations$sendTab$picker$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get file => 'Tập tin';
  @override
  String get folder => 'Thư mục';
  @override
  String get media => 'Ảnh và video';
  @override
  String get text => 'Văn bản';
  @override
  String get app => 'Ứng dụng';
  @override
  String get clipboard => 'Dán';
}

// Path: sendTab.sendModes
class _Translations$sendTab$sendModes$vi extends Translations$sendTab$sendModes$en {
  _Translations$sendTab$sendModes$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get single => 'Một người nhận';
  @override
  String get multiple => 'Nhiều người nhận';
  @override
  String get link => 'Chia sẻ qua liên kết';
}

// Path: settingsTab.general
class _Translations$settingsTab$general$vi extends Translations$settingsTab$general$en {
  _Translations$settingsTab$general$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Chung';
  @override
  String get brightness => 'Giao diện';
  @override
  late final _Translations$settingsTab$general$brightnessOptions$vi brightnessOptions = _Translations$settingsTab$general$brightnessOptions$vi._(
    _root,
  );
  @override
  String get color => 'Màu sắc';
  @override
  late final _Translations$settingsTab$general$colorOptions$vi colorOptions = _Translations$settingsTab$general$colorOptions$vi._(_root);
  @override
  String get language => 'Ngôn ngữ';
  @override
  late final _Translations$settingsTab$general$languageOptions$vi languageOptions = _Translations$settingsTab$general$languageOptions$vi._(_root);
  @override
  String get saveWindowPlacement => 'Lưu vị trí cửa sổ khi thoát ứng dụng';
  @override
  String get saveWindowPlacementWindows => 'Lưu vị trí cửa sổ khi thoát ứng dụng';
  @override
  String get alwaysOnTop => 'Luôn ở trên cùng';
  @override
  String get alwaysOnTopUnavailable => 'Không hỗ trợ trên Wayland';
  @override
  String get minimizeToTray => 'Thu nhỏ vào khay hệ thống hoặc thanh menu khi đóng';
  @override
  String get launchAtStartup => 'Tự khởi động sau khi đăng nhập';
  @override
  String get launchMinimized => 'Chạy ẩn khi tự khởi động';
  @override
  String get showInContextMenu => 'Hiển thị LocalSend trong menu chuột phải';
  @override
  String get softwareRendering => 'Kết xuất bằng phần mềm';
  @override
  String get softwareRenderingDescription =>
      'Bật tùy chọn này nếu cửa sổ trống, hiển thị bất thường hoặc tự đóng khi khởi động. Thay đổi có hiệu lực sau khi khởi động lại ứng dụng.';
  @override
  String get animations => 'Hoạt ảnh';
  @override
  String version({required Object version}) => 'Phiên bản: ${version}';
}

// Path: settingsTab.receive
class _Translations$settingsTab$receive$vi extends Translations$settingsTab$receive$en {
  _Translations$settingsTab$receive$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Nhận';
  @override
  String get quickSave => _root.general.quickSave;
  @override
  String get quickSaveFromFavorites => _root.general.quickSaveFromFavorites;
  @override
  String get requirePin => _root.webSharePage.requirePin;
  @override
  String get autoFinish => 'Tự đóng màn hình tiến trình khi truyền xong';
  @override
  String get destination => 'Thư mục lưu';
  @override
  String get downloads => '(Tải xuống)';
  @override
  String get saveToGallery => 'Lưu ảnh và video vào thư viện';
  @override
  String get saveToHistory => 'Lưu vào lịch sử';
  @override
  String get verifyChecksums => 'Xác minh mã kiểm tra khi nhận tập tin';
}

// Path: settingsTab.send
class _Translations$settingsTab$send$vi extends Translations$settingsTab$send$en {
  _Translations$settingsTab$send$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Gửi';
  @override
  String get shareViaLinkAutoAccept => 'Tự động chấp nhận yêu cầu tải xuống khi chia sẻ qua liên kết';
  @override
  String get createChecksums => 'Tạo mã kiểm tra khi gửi tập tin';
}

// Path: settingsTab.network
class _Translations$settingsTab$network$vi extends Translations$settingsTab$network$en {
  _Translations$settingsTab$network$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Mạng';
  @override
  String get needRestart => 'Hãy khởi động lại máy chủ để áp dụng cài đặt.';
  @override
  String get server => 'Máy chủ';
  @override
  String get alias => 'Tên thiết bị';
  @override
  String get deviceType => 'Loại thiết bị';
  @override
  String get deviceModel => 'Mẫu thiết bị';
  @override
  String get port => 'Cổng';
  @override
  String get network => 'Giao diện mạng';
  @override
  late final _Translations$settingsTab$network$networkOptions$vi networkOptions = _Translations$settingsTab$network$networkOptions$vi._(_root);
  @override
  String get discoveryTimeout => 'Thời gian chờ tìm thiết bị';
  @override
  String get useSystemName => 'Dùng tên thiết bị trong hệ thống';
  @override
  String get generateRandomAlias => 'Tạo tên thiết bị ngẫu nhiên';
  @override
  String portWarning({required Object defaultPort}) =>
      'Các thiết bị khác có thể không tìm thấy thiết bị này vì bạn đang dùng cổng tùy chỉnh (mặc định: ${defaultPort}).';
  @override
  String get encryption => 'Mã hóa';
  @override
  String get multicastGroup => 'Địa chỉ multicast';
  @override
  String multicastGroupWarning({required Object defaultMulticast}) =>
      'Các thiết bị khác có thể không tìm thấy thiết bị này vì bạn đang dùng địa chỉ multicast tùy chỉnh (mặc định: ${defaultMulticast}).';
}

// Path: settingsTab.other
class _Translations$settingsTab$other$vi extends Translations$settingsTab$other$en {
  _Translations$settingsTab$other$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Khác';
  @override
  String get support => 'Hỗ trợ LocalSend';
  @override
  String get donate => 'Ủng hộ';
  @override
  String get privacyPolicy => 'Chính sách quyền riêng tư';
  @override
  String get termsOfUse => 'Điều khoản sử dụng';
}

// Path: troubleshootPage.firewall
class _Translations$troubleshootPage$firewall$vi extends Translations$troubleshootPage$firewall$en {
  _Translations$troubleshootPage$firewall$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get symptom => 'Thiết bị này gửi được tập tin nhưng không nhận được tập tin từ các thiết bị khác.';
  @override
  String solution({required Object port}) => 'Có thể tường lửa đang chặn kết nối. Hãy cho phép các kết nối đến qua cổng ${port} cho cả UDP và TCP.';
  @override
  String get openFirewall => 'Mở cài đặt tường lửa';
}

// Path: troubleshootPage.noDiscovery
class _Translations$troubleshootPage$noDiscovery$vi extends Translations$troubleshootPage$noDiscovery$en {
  _Translations$troubleshootPage$noDiscovery$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get symptom => 'Thiết bị này không tìm thấy thiết bị nào khác.';
  @override
  String get solution =>
      'Kiểm tra xem các thiết bị có dùng chung mạng Wi-Fi và cùng cài đặt về cổng, địa chỉ multicast và mã hóa không. Thử nhập thủ công địa chỉ IP của thiết bị đích. Nếu kết nối được, bạn có thể thêm thiết bị đó vào danh sách yêu thích để LocalSend tự tìm thấy thiết bị vào lần sau.';
}

// Path: troubleshootPage.noConnection
class _Translations$troubleshootPage$noConnection$vi extends Translations$troubleshootPage$noConnection$en {
  _Translations$troubleshootPage$noConnection$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get symptom => 'Hai thiết bị không tìm thấy nhau và cũng không thể chia sẻ tập tin.';
  @override
  String get solution =>
      'Nếu cả hai thiết bị đều gặp sự cố, hãy kiểm tra xem chúng có dùng chung mạng Wi-Fi và cùng cài đặt về cổng, địa chỉ multicast và mã hóa không. Nếu tính năng cô lập thiết bị (AP Isolation) chặn liên lạc giữa các thiết bị, hãy tắt tính năng này trên bộ định tuyến.';
}

// Path: receiveHistoryPage.entryActions
class _Translations$receiveHistoryPage$entryActions$vi extends Translations$receiveHistoryPage$entryActions$en {
  _Translations$receiveHistoryPage$entryActions$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get open => 'Mở tập tin';
  @override
  String get showInFolder => 'Hiển thị trong thư mục';
  @override
  String get info => 'Thông tin';
  @override
  String get deleteFromHistory => 'Xóa khỏi lịch sử';
}

// Path: deviceDetailsPage.info
class _Translations$deviceDetailsPage$info$vi extends Translations$deviceDetailsPage$info$en {
  _Translations$deviceDetailsPage$info$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get name => 'Tên';
  @override
  String get version => 'Phiên bản';
  @override
  String protocol({required Object version}) => 'Giao thức v${version}';
}

// Path: deviceDetailsPage.channels
class _Translations$deviceDetailsPage$channels$vi extends Translations$deviceDetailsPage$channels$en {
  _Translations$deviceDetailsPage$channels$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Kênh kết nối';
  @override
  String get you => 'Bạn';
  @override
  String get outgoing => 'Chiều đi';
  @override
  String get incoming => 'Chiều đến';
  @override
  String get works => 'Hoạt động';
  @override
  String get notTested => 'Chưa kiểm tra';
  @override
  String get failed => 'Thất bại';
  @override
  String get notSeen => 'Chưa ghi nhận';
}

// Path: deviceDetailsPage.logs
class _Translations$deviceDetailsPage$logs$vi extends Translations$deviceDetailsPage$logs$en {
  _Translations$deviceDetailsPage$logs$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Nhật ký';
  @override
  String get empty => 'Chưa có mục nhật ký nào.';
  @override
  String outbound({required Object host, required Object protocol}) => 'Đã kết nối đến ${host} qua ${protocol}';
  @override
  String outboundFailed({required Object host, required Object protocol, required Object error}) =>
      'Không thể kết nối đến ${host} qua ${protocol}: ${error}';
  @override
  String inbound({required Object host, required Object protocol}) => 'Đã nhận kết nối từ ${host} qua ${protocol}';
  @override
  String multicastInbound({required Object host}) => 'Đã nhận thông báo multicast từ ${host}';
}

// Path: progressPage.total
class _Translations$progressPage$total$vi extends Translations$progressPage$total$en {
  _Translations$progressPage$total$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  late final _Translations$progressPage$total$title$vi title = _Translations$progressPage$total$title$vi._(_root);
  @override
  String count({required Object curr, required Object n}) => 'Tập tin: ${curr}/${n}';
  @override
  String size({required Object curr, required Object n}) => 'Dung lượng: ${curr}/${n}';
  @override
  String speed({required Object speed}) => 'Tốc độ: ${speed}/s';
}

// Path: progressPage.remainingTime
class _Translations$progressPage$remainingTime$vi extends Translations$progressPage$remainingTime$en {
  _Translations$progressPage$remainingTime$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String minutesUnit({required num m}) => (_root.$meta.cardinalResolver ?? PluralResolvers.cardinal('vi'))(
    m,
    other: '${m} phút',
  );
  @override
  String hoursUnit({required num h}) => (_root.$meta.cardinalResolver ?? PluralResolvers.cardinal('vi'))(
    h,
    other: '${h} giờ',
  );
  @override
  String minutes({required Object m, required Object ss}) => '${m}:${ss}';
  @override
  String hours({required num h, required num m}) =>
      '${_root.progressPage.remainingTime.hoursUnit(h: h)} ${_root.progressPage.remainingTime.minutesUnit(m: m)}';
}

// Path: whatsNewPage.changes
class _Translations$whatsNewPage$changes$vi extends Translations$whatsNewPage$changes$en {
  _Translations$whatsNewPage$changes$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  late final _Translations$whatsNewPage$changes$v1_18_0$vi v1_18_0 = _Translations$whatsNewPage$changes$v1_18_0$vi._(_root);
}

// Path: dialogs.addFile
class _Translations$dialogs$addFile$vi extends Translations$dialogs$addFile$en {
  _Translations$dialogs$addFile$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Thêm mục vào danh sách gửi';
  @override
  String get content => 'Bạn muốn thêm mục nào?';
}

// Path: dialogs.openFile
class _Translations$dialogs$openFile$vi extends Translations$dialogs$openFile$en {
  _Translations$dialogs$openFile$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Mở tập tin';
  @override
  String get content => 'Bạn có muốn mở tập tin vừa nhận được không?';
}

// Path: dialogs.addressInput
class _Translations$dialogs$addressInput$vi extends Translations$dialogs$addressInput$en {
  _Translations$dialogs$addressInput$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Nhập địa chỉ';
  @override
  String get hashtag => 'Số cuối IP (#)';
  @override
  String get ip => 'Địa chỉ IP';
  @override
  String get recentlyUsed => 'Đã dùng gần đây: ';
}

// Path: dialogs.cancelSession
class _Translations$dialogs$cancelSession$vi extends Translations$dialogs$cancelSession$en {
  _Translations$dialogs$cancelSession$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Hủy truyền tập tin';
  @override
  String get content => 'Bạn có chắc muốn hủy quá trình truyền tập tin không?';
}

// Path: dialogs.cannotOpenFile
class _Translations$dialogs$cannotOpenFile$vi extends Translations$dialogs$cannotOpenFile$en {
  _Translations$dialogs$cannotOpenFile$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Không thể mở tập tin';
  @override
  String content({required Object file}) => 'Không thể mở "${file}". Tập tin này có thể đã bị di chuyển, đổi tên hoặc xóa.';
}

// Path: dialogs.encryptionDisabledNotice
class _Translations$dialogs$encryptionDisabledNotice$vi extends Translations$dialogs$encryptionDisabledNotice$en {
  _Translations$dialogs$encryptionDisabledNotice$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Đã tắt mã hóa';
  @override
  String get content => 'Kết nối hiện dùng giao thức HTTP và không được mã hóa. Để sử dụng HTTPS, hãy bật lại tính năng mã hóa.';
}

// Path: dialogs.errorDialog
class _Translations$dialogs$errorDialog$vi extends Translations$dialogs$errorDialog$en {
  _Translations$dialogs$errorDialog$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => _root.general.error;
}

// Path: dialogs.favoriteDialog
class _Translations$dialogs$favoriteDialog$vi extends Translations$dialogs$favoriteDialog$en {
  _Translations$dialogs$favoriteDialog$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Yêu thích';
  @override
  String get noFavorites => 'Chưa có thiết bị nào trong danh sách yêu thích.';
  @override
  String get addFavorite => 'Thêm';
  @override
  String mismatch({required Object address}) => 'Thiết bị tại ${address} không khớp với thiết bị đã lưu trong danh sách yêu thích.';
}

// Path: dialogs.favoriteDeleteDialog
class _Translations$dialogs$favoriteDeleteDialog$vi extends Translations$dialogs$favoriteDeleteDialog$en {
  _Translations$dialogs$favoriteDeleteDialog$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Xóa khỏi mục yêu thích';
  @override
  String content({required Object name}) => 'Bạn có chắc muốn xóa “${name}” khỏi danh sách yêu thích không?';
}

// Path: dialogs.favoriteEditDialog
class _Translations$dialogs$favoriteEditDialog$vi extends Translations$dialogs$favoriteEditDialog$en {
  _Translations$dialogs$favoriteEditDialog$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get titleAdd => 'Thêm vào mục yêu thích';
  @override
  String get titleEdit => 'Cài đặt thiết bị yêu thích';
  @override
  String get name => 'Tên thiết bị';
  @override
  String get auto => '(tự động)';
  @override
  String get ip => 'Địa chỉ IP';
  @override
  String get port => 'Cổng';
  @override
  String get invalidPort => 'Nhập số nguyên từ 1 đến 65535.';
  @override
  String mismatch({required Object address}) => 'Thiết bị tại ${address} không khớp với thiết bị đã chọn.';
}

// Path: dialogs.fileInfo
class _Translations$dialogs$fileInfo$vi extends Translations$dialogs$fileInfo$en {
  _Translations$dialogs$fileInfo$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Thông tin tập tin';
  @override
  String get fileName => 'Tên tập tin:';
  @override
  String get path => 'Đường dẫn:';
  @override
  String get size => 'Dung lượng:';
  @override
  String get sender => 'Người gửi:';
  @override
  String get time => 'Thời gian:';
}

// Path: dialogs.fileNameInput
class _Translations$dialogs$fileNameInput$vi extends Translations$dialogs$fileNameInput$en {
  _Translations$dialogs$fileNameInput$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Nhập tên tập tin';
  @override
  String original({required Object original}) => 'Tên gốc: ${original}';
}

// Path: dialogs.historyClearDialog
class _Translations$dialogs$historyClearDialog$vi extends Translations$dialogs$historyClearDialog$en {
  _Translations$dialogs$historyClearDialog$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Xóa lịch sử';
  @override
  String get content => 'Bạn có chắc muốn xóa toàn bộ lịch sử không?';
}

// Path: dialogs.localNetworkUnauthorized
class _Translations$dialogs$localNetworkUnauthorized$vi extends Translations$dialogs$localNetworkUnauthorized$en {
  _Translations$dialogs$localNetworkUnauthorized$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => _root.dialogs.noPermission.title;
  @override
  String get description => 'LocalSend cần quyền quét mạng nội bộ để tìm các thiết bị khác. Vui lòng cấp quyền này trong phần cài đặt.';
  @override
  String get gotoSettings => 'Cài đặt';
}

// Path: dialogs.messageInput
class _Translations$dialogs$messageInput$vi extends Translations$dialogs$messageInput$en {
  _Translations$dialogs$messageInput$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Nhập tin nhắn';
  @override
  String get multiline => 'Nhiều dòng';
}

// Path: dialogs.noFiles
class _Translations$dialogs$noFiles$vi extends Translations$dialogs$noFiles$en {
  _Translations$dialogs$noFiles$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Chưa chọn tập tin';
  @override
  String get content => 'Vui lòng chọn ít nhất một tập tin.';
}

// Path: dialogs.noPermission
class _Translations$dialogs$noPermission$vi extends Translations$dialogs$noPermission$en {
  _Translations$dialogs$noPermission$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Ứng dụng chưa được cấp quyền';
  @override
  String get content => 'Bạn chưa cấp các quyền cần thiết cho LocalSend. Vui lòng cấp quyền trong phần cài đặt.';
}

// Path: dialogs.notAvailableOnPlatform
class _Translations$dialogs$notAvailableOnPlatform$vi extends Translations$dialogs$notAvailableOnPlatform$en {
  _Translations$dialogs$notAvailableOnPlatform$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Không khả dụng';
  @override
  String get content => 'Tính năng này chỉ có trên:';
}

// Path: dialogs.qr
class _Translations$dialogs$qr$vi extends Translations$dialogs$qr$en {
  _Translations$dialogs$qr$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Mã QR';
}

// Path: dialogs.quickActions
class _Translations$dialogs$quickActions$vi extends Translations$dialogs$quickActions$en {
  _Translations$dialogs$quickActions$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Thao tác nhanh';
  @override
  String get counter => 'Đánh số';
  @override
  String get prefix => 'Tiền tố';
  @override
  String get padZero => 'Thêm số 0 vào đầu số thứ tự';
  @override
  String get sortBeforeCount => 'Sắp xếp từ A đến Z trước khi đánh số';
  @override
  String get random => 'Ngẫu nhiên';
}

// Path: dialogs.quickSaveNotice
class _Translations$dialogs$quickSaveNotice$vi extends Translations$dialogs$quickSaveNotice$en {
  _Translations$dialogs$quickSaveNotice$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => _root.general.quickSave;
  @override
  String get content => 'LocalSend sẽ tự động chấp nhận các yêu cầu gửi tập tin. Bất kỳ ai trong cùng mạng nội bộ cũng có thể gửi tập tin cho bạn.';
}

// Path: dialogs.quickSaveFromFavoritesNotice
class _Translations$dialogs$quickSaveFromFavoritesNotice$vi extends Translations$dialogs$quickSaveFromFavoritesNotice$en {
  _Translations$dialogs$quickSaveFromFavoritesNotice$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => _root.general.quickSaveFromFavorites;
  @override
  List<String> get content => [
    'LocalSend sẽ tự động chấp nhận yêu cầu gửi tập tin từ các thiết bị trong danh sách yêu thích.',
  ];
}

// Path: dialogs.pin
class _Translations$dialogs$pin$vi extends Translations$dialogs$pin$en {
  _Translations$dialogs$pin$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Nhập mã PIN';
}

// Path: dialogs.sendModeHelp
class _Translations$dialogs$sendModeHelp$vi extends Translations$dialogs$sendModeHelp$en {
  _Translations$dialogs$sendModeHelp$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Chế độ gửi';
  @override
  String get single => 'Gửi tập tin cho một người. Sau khi gửi thành công, LocalSend sẽ bỏ chọn tất cả các mục.';
  @override
  String get multiple => 'Gửi tập tin cho nhiều người. LocalSend sẽ giữ nguyên các mục đã chọn sau khi gửi xong.';
  @override
  String get link => 'Người nhận có thể mở liên kết trong trình duyệt để tải các tập tin đã chọn mà không cần cài đặt LocalSend.';
}

// Path: dialogs.zoom
class _Translations$dialogs$zoom$vi extends Translations$dialogs$zoom$en {
  _Translations$dialogs$zoom$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get title => 'Địa chỉ URL';
}

// Path: settingsTab.general.brightnessOptions
class _Translations$settingsTab$general$brightnessOptions$vi extends Translations$settingsTab$general$brightnessOptions$en {
  _Translations$settingsTab$general$brightnessOptions$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get system => 'Hệ thống';
  @override
  String get dark => 'Tối';
  @override
  String get light => 'Sáng';
}

// Path: settingsTab.general.colorOptions
class _Translations$settingsTab$general$colorOptions$vi extends Translations$settingsTab$general$colorOptions$en {
  _Translations$settingsTab$general$colorOptions$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get system => 'Hệ thống';
  @override
  String get oled => 'OLED';
  @override
  String get custom => 'Tùy chỉnh';
}

// Path: settingsTab.general.languageOptions
class _Translations$settingsTab$general$languageOptions$vi extends Translations$settingsTab$general$languageOptions$en {
  _Translations$settingsTab$general$languageOptions$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get system => 'Hệ thống';
}

// Path: settingsTab.network.networkOptions
class _Translations$settingsTab$network$networkOptions$vi extends Translations$settingsTab$network$networkOptions$en {
  _Translations$settingsTab$network$networkOptions$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String get all => 'Tất cả';
  @override
  String get filtered => 'Đã lọc';
}

// Path: progressPage.total.title
class _Translations$progressPage$total$title$vi extends Translations$progressPage$total$title$en {
  _Translations$progressPage$total$title$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  String sending({required Object time}) => 'Tiến độ chung (còn ${time})';
  @override
  String get finishedError => 'Đã hoàn tất nhưng có lỗi';
  @override
  String get canceledSender => 'Người gửi đã hủy';
  @override
  String get canceledReceiver => 'Người nhận đã hủy';
}

// Path: whatsNewPage.changes.v1_18_0
class _Translations$whatsNewPage$changes$v1_18_0$vi extends Translations$whatsNewPage$changes$v1_18_0$en with WhatsNewStrings {
  _Translations$whatsNewPage$changes$v1_18_0$vi._(TranslationsVi root) : this._root = root, super.internal(root);

  final TranslationsVi _root; // ignore: unused_field

  // Translations
  @override
  List<String> get changes => [
    'Mã hóa không còn làm chậm quá trình truyền tập tin. Nếu trước đây bạn đã tắt mã hóa trên thiết bị này, LocalSend đã bật lại tính năng đó.',
    'LocalSend tự động chấp nhận yêu cầu từ các thiết bị yêu thích. Tính năng này được bật theo mặc định. Bạn có thể tắt trong phần cài đặt.',
    'Trên Android, LocalSend vẫn truyền tập tin khi ứng dụng chạy nền hoặc màn hình tắt. Trên iOS, bạn vẫn cần giữ LocalSend mở trên màn hình trong khi truyền.',
  ];
}
