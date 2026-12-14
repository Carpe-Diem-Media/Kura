import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:http/http.dart' as http;

import 'catalogue.dart';

String encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
String randomId() {
  final random = Random.secure();
  return encode(List.generate(32, (_) => random.nextInt(256)));
}

const _acceptance = !kReleaseMode && bool.fromEnvironment('KURA_04D');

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
      final status = response.statusCode;
      if (path.startsWith('/v1/auth/') && (status == 401 || status == 403)) {
        throw Denied(status);
      }
      final json =
          jsonDecode(await utf8.decoder.bind(response.stream).join()) as Json;
      // Only a Kura denial can invalidate cached access. A proxy can also send 403.
      if ((status == 401 && json['error'] == 'unauthorized') ||
          (status == 403 && json['error'] == 'forbidden')) {
        throw Denied(status);
      }
      require(
        status == 200 ||
            (status == 202 &&
                (path == '/v1/auth/otp/request' ||
                    path == '/v1/auth/email/request')),
      );
      return json;
    }

    try {
      return await send().timeout(const Duration(seconds: 15));
    } finally {
      client.close();
    }
  }
}
