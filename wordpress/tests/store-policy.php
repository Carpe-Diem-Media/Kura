<?php
namespace Kura\Connect;

defined('KURA_TEST_FIXTURE') && KURA_TEST_FIXTURE === true || exit;

// One site policy governs both native password authentication and Kura.
function store_allowed(int $id): bool {
    return !get_user_meta($id, '_store_suspended', true);
}
add_filter('wp_authenticate_user', static function ($user) {
    return $user instanceof \WP_User && !store_allowed($user->ID) ? new \WP_Error('suspended') : $user;
});
add_filter('kura_store_access', static fn ($allowed, $id) => store_allowed($id), 10, 2);
function suspend_customer(int $id, bool $suspended): void {
    update_user_meta($id, '_store_suspended', $suspended);
    do_action('kura_store_access_changed', $id);
}
