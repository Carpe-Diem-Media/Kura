import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reader_lab/reader_api.dart';

void main() {
  test(
    'OTP requests accept 202 and denial does not depend on an error body',
    () async {
      var status = 202;
      final api = ReaderApi(
        Uri.https('api.invalid'),
        clientFactory: () => MockClient((request) async {
          expect(request.url.scheme, 'https');
          expect(request.followRedirects, false);
          return http.Response(status == 202 ? '{}' : '', status);
        }),
      );
      expect(
        await api.request(
          '/v1/auth/otp/request',
          body: {'email': 'reader@example.com'},
        ),
        isEmpty,
      );
      expect(
        await api.request(
          '/v1/auth/email/request',
          token: 'fixture',
          body: {'email': 'reader@example.com'},
        ),
        isEmpty,
      );
      status = 401;
      await expectLater(
        api.request('/v1/auth/otp/verify', body: {}),
        throwsA(isA<Denied>()),
      );
    },
  );
}
