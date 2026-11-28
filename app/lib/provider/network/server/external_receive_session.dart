/// A receive session whose file bytes are not delivered by LocalSend's own HTTP server,
/// for example the iOS App Clip sender that Android downloads from.
///
/// While such a session owns the server's single receive slot, [ServerService] keeps it
/// in [ServerState.session] so the regular receive and progress pages display it,
/// and routes the user's decisions from those pages to this owner.
abstract class ExternalReceiveSession {
  String get sessionId;

  /// The user accepted the offer. [fileNameMap] maps file ids to the desired names.
  Future<void> accept(Map<String, String> fileNameMap);

  /// The user declined the offer before any file was requested.
  void decline();

  /// The user cancelled a running transfer.
  void cancel();

  /// The user closed a session that is no longer transferring.
  void close();
}
