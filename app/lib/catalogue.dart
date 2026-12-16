import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:cryptography/cryptography.dart';

typedef Json = Map<String, dynamic>;

void require(bool condition) {
  if (!condition) throw const FormatException('Invalid reader response');
}

bool nonempty(Object? value) => value is String && value.trim().isNotEmpty;
bool positive(Object? value) => value is int && value > 0;
bool identifier(Object? value) =>
    value is String &&
    RegExp(r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$').hasMatch(value);

class Catalogue {
  final int issued, expires;
  final List<Json> books;
  final bool connected;
  Catalogue._(this.issued, this.expires, this.books, this.connected);

  static Future<Catalogue> verify(
    Json response,
    String account,
    String installation,
    String publicKey,
  ) async {
    final proof = response['offline_authorization'] as Json;
    final bytes = base64Decode(proof['payload']);
    final key = SimplePublicKey(
      base64Decode(publicKey),
      type: KeyPairType.ed25519,
    );
    final signature = Signature(
      base64Decode(proof['signature']),
      publicKey: key,
    );
    require(
      key.bytes.length == 32 &&
          signature.bytes.length == 64 &&
          await Ed25519().verify(bytes, signature: signature),
    );
    final claims = jsonDecode(utf8.decode(bytes)) as Json;
    final issued = claims['iat'] as int;
    final expires = claims['exp'] as int;
    require(
      claims['sub'] == account &&
          claims['installation'] == installation &&
          issued > 0 &&
          expires == issued + 30 * 86400,
    );
    final catalogue = claims['catalogue'] as Json;
    require(
      catalogue['complete'] == true &&
          const DeepCollectionEquality().equals(
            catalogue,
            {...response}..remove('offline_authorization'),
          ),
    );
    final books = (catalogue['publications'] as List).cast<Json>();
    final ids = <String>{};
    void unique(dynamic id) => require(identifier(id) && ids.add(id));
    for (final book in books) {
      unique(book['id']);
      require(
        nonempty(book['title']) &&
            nonempty(book['language']) &&
            ['published', 'archived'].contains(book['status']),
      );
      for (final field in ['author', 'description', 'cover_url']) {
        require(book[field] == null || book[field] is String);
      }
      final scopes = (book['scopes'] as List).cast<Json>();
      require(scopes.isNotEmpty);
      for (final scope in scopes) {
        unique(scope['id']);
        require(
          nonempty(scope['key']) &&
              ['pdf', 'epub', 'mp3'].contains(scope['format']),
        );
        final file = scope['file'] as Json?;
        if (file == null) {
          require(
            scope.containsKey('file') && scope['availability'] == 'unavailable',
          );
        } else {
          unique(file['id']);
          require(
            scope['availability'] == 'available' &&
                positive(file['version']) &&
                positive(file['size_bytes']) &&
                nonempty(file['mime_type']) &&
                RegExp(r'^[0-9a-f]{64}$').hasMatch(file['sha256']),
          );
        }
      }
    }
    return Catalogue._(issued, expires, books, catalogue['connected'] == true);
  }
}
