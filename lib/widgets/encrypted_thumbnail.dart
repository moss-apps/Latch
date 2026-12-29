import 'vault_thumbnail.dart';

export 'vault_thumbnail.dart' show VaultThumbnail;

/// Backwards-compatible name for the unified thumbnail widget. It now also
/// loads generated thumbnails for unencrypted videos.
typedef EncryptedThumbnail = VaultThumbnail;
