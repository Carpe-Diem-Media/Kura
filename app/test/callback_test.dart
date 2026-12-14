import 'package:flutter_test/flutter_test.dart';
import 'package:reader_lab/reader_api.dart';

void main() {
  test('only the selected callback can redeem the pending state', () {
    const enabled = bool.fromEnvironment('KURA_04D');
    const host = enabled ? 'kura-04d-link.voelgoed.co.za' : 'reader.invalid';
    const other = enabled ? 'reader.invalid' : 'kura-04d-link.voelgoed.co.za';
    final state = 'fixture.${'z' * 43}';
    final login = Login();
    const wp = enabled
        ? 'https://kura-04d-wp.voelgoed.co.za'
        : 'https://wp.invalid';
    login.start({
      'state': state,
      'url': '$wp/wp-admin/admin-post.php?action=kura_authorize&state=$state',
    });
    final fragment = '#code=${'b' * 43}&state=$state';
    for (final path in [
      'https://$other/login',
      'https://$host.evil.invalid/login',
      'https://$host:443/login',
      'http://$host/login',
      'https://$host/login/',
      'https://$host/login?redirect=1',
    ]) {
      expect(() => login.exchange('$path$fragment'), throwsFormatException);
    }
    expect(
      login.exchange('https://$host/login$fragment')['verifier'],
      login.verifier,
    );
  });
}
