/// How many files are uploaded at the same time to a receiver that does not
/// say how many it accepts. Such a receiver serves 8 connections per sender
/// and closes every further one without an answer; uploading fewer files
/// leaves room for the sender's other connections to it.
const defaultUploadsAtOnce = 4;

/// The most files that are uploaded at the same time, however many the
/// receiver accepts.
const maxUploadsAtOnce = 12;

/// How many files are uploaded at the same time to a receiver whose answer to
/// the upload request named [parallelUploads] (`null`: it named none).
int uploadsAtOnce(int? parallelUploads) {
  if (parallelUploads == null) {
    return defaultUploadsAtOnce;
  }
  return parallelUploads.clamp(1, maxUploadsAtOnce);
}
