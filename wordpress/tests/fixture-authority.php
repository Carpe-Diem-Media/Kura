<?php
namespace Kura\Connect;

defined('KURA_TEST_FIXTURE') && KURA_TEST_FIXTURE === true || exit;
// These authorities exist only in this network-isolated synthetic fixture.
function fixture_account(int $id): ?array {
    $user = get_userdata($id);
    if (!$user || !get_user_meta($id, '_kura_fixture_revision', true)) return null;
    return ['wp_user_id' => $id, 'email' => $user->user_email, 'display_name' => $user->display_name,
        'security_revision' => (int) get_user_meta($id, '_kura_fixture_revision', true),
        'access' => get_user_meta($id, '_kura_fixture_access', true),
        'reactivated_at_revision' => (int) get_user_meta($id, '_kura_fixture_reactivated', true)];
}
function fixture_settled($order): bool {
    return $order->get_meta('_kura_fixture_settlement') === 'verified';
}
