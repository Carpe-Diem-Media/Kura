import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:http/http.dart' as http;

import 'catalogue.dart';

String encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
String randomId() {
  final random = Random.secure();
  return encode(List.generate(32, (_) => random.nextInt(256)));
}

const _acceptance = !kReleaseMode && bool.fromEnvironment('KURA_04D');
const _callback = _acceptance
    ? 'https://kura-04d-link.voelgoed.co.za/login'
    : 'https://reader.invalid/login';

class Login {
  final String verifier = randomId();
  String get challenge => encode(sha256.convert(ascii.encode(verifier)).bytes);
  late final String state;

  Uri start(Json response) {
    state = response['state'] as String;
    require(RegExp(r'^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]{43}$').hasMatch(state));
    const origin = String.fromEnvironment(
      'KURA_WP_ORIGIN',
      defaultValue: 'https://wp.invalid',
    );
    if (_acceptance) {
      require(origin == 'https://kura-04d-wp.voelgoed.co.za');
    }
    final url = Uri.parse(origin);
    require(
      url.isScheme('https') &&
          url.origin == origin &&
          response['url'] ==
              '$origin/wp-admin/admin-post.php?action=kura_authorize&state=$state',
    );
    return Uri.parse(response['url']);
  }

  Json exchange(String callback) {
    require(callback.startsWith(_callback));
    final match = RegExp(r'^#code=([A-Za-z0-9_-]{43})&state=([A-Za-z0-9_.-]+)$')
        .firstMatch(callback.substring(_callback.length));
    require(match != null && match.group(2) == state);
    return {'code': match!.group(1), 'state': state, 'verifier': verifier};
  }
}

class Denied implements Exception {
  final int status;
  Denied([this.status = 403]);
}

class ReaderApi {
  final Uri origin;
  final http.Client Function() clientFactory;
  ReaderApi(this.origin, {this.clientFactory = http.Client.new});

  Future<Json> request(
    String path, {
    Json? body,
    String? token,
    String? installation,
  }) async {
    require(
      (!_acceptance ||
              origin.toString() == 'https://kura-04d-api.voelgoed.co.za') &&
          origin.isScheme('https') &&
          origin.userInfo.isEmpty &&
          origin.host.isNotEmpty,
    );
    final client = clientFactory();
    Future<Json> send() async {
      final request = http.Request(
        path == '/v1/library' ? 'GET' : 'POST',
        origin.resolve(path),
      );
      request.followRedirects = false;
      if (token != null) request.headers['authorization'] = 'Bearer $token';
      if (installation != null) {
        request.headers['x-kura-installation'] = installation;
      }
      if (body != null) {
        request.headers['content-type'] = 'application/json';
        request.bodyBytes = utf8.encode(jsonEncode(body));
      }
      final response = await client.send(request);
      if (response.statusCode == 204 && path == '/v1/auth/logout') return {};
      final json =
          jsonDecode(await utf8.decoder.bind(response.stream).join()) as Json;
      if ((response.statusCode == 401 && json['error'] == 'unauthorized') ||
          (response.statusCode == 403 && json['error'] == 'forbidden')) {
        throw Denied(response.statusCode);
      }
      require(response.statusCode == 200);
      return json;
    }

    try {
      return await send().timeout(const Duration(seconds: 15));
    } finally {
      client.close();
    }
  }
}
