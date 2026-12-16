<?php
namespace Kura\Connect;

defined('ABSPATH') || exit;

function account_table(): string {
    global $wpdb;
    return $wpdb->prefix . 'kura_accounts';
}

// The previous isolated fixture stored its authority alongside the tracking marker.
// Missing reactivation metadata meant zero. Other gaps require source review.
function upgrade_fixture_readers(): bool {
    global $wpdb;
    if (!fixture_enabled() || is_multisite()) return false;
    $table = account_table();
    $upgrading = (int) get_option('kura_accounts_version') < 2;
    $ids = $wpdb->get_col($wpdb->prepare(
        "SELECT DISTINCT user_id FROM $wpdb->usermeta WHERE meta_key='_kura_reader' AND meta_value=%s", KURA_SITE));
    if ($wpdb->last_error) return false;
    foreach ($ids as $id) {
        $meta = get_user_meta((int) $id);
        if ($wpdb->last_error) return false;
        $revision = $meta['_kura_fixture_revision'] ?? [];
        $access = $meta['_kura_fixture_access'] ?? [];
        $reactivated = $meta['_kura_fixture_reactivated'] ?? ['0'];
        $valid = ($meta['_kura_reader'] ?? []) === [KURA_SITE]
            && count($revision) === 1 && count($reactivated) === 1
            && in_array($access, [['active'], ['disabled']], true)
            && filter_var($revision[0], FILTER_VALIDATE_INT) > 0
            && filter_var($reactivated[0], FILTER_VALIDATE_INT) !== false
            && $reactivated[0] >= 0 && $reactivated[0] <= $revision[0]
            && ($access === ['active'] || $reactivated[0] < $revision[0]);
        $state = $valid ? ($access === ['disabled'] ? 'held' : 'active') : 'review';
        // Version 1 could have started an existing reader over at revision one.
        // After cutover only review rows may consume restored evidence.
        $prior = $wpdb->get_row($wpdb->prepare("SELECT * FROM $table WHERE user_id=%d", $id));
        if ($wpdb->last_error) return false;
        if ($prior && !$upgrading && $prior->state !== 'review') continue;
        if ($prior?->state === 'deleted') {
            $state = 'deleted';
        } elseif ($valid && in_array($prior?->state, ['disabled', 'held'], true)) {
            $state = 'held';
        }
        $values = [
            'revision' => max((int) ($prior->revision ?? 0), $valid ? (int) $revision[0] : 0),
            'reactivated' => max((int) ($prior->reactivated ?? 0), $valid ? (int) $reactivated[0] : 0),
            'state' => $state, 'fingerprint' => '', 'tracked' => 1,
        ];
        $written = $prior
            ? $wpdb->update($table, $values, ['user_id' => $id, 'state' => $prior->state, 'revision' => $prior->revision])
            : $wpdb->insert($table, ['user_id' => $id] + $values);
        if ($written === false) return false;
    }
    return true;
}

function install_accounts(): void {
    if (!fixture_enabled() || is_multisite()) return;
    require_once ABSPATH . 'wp-admin/includes/upgrade.php';
    $table = account_table();
    dbDelta("CREATE TABLE $table (
        user_id bigint unsigned NOT NULL,
        revision bigint unsigned NOT NULL,
        reactivated bigint unsigned NOT NULL DEFAULT 0,
        state varchar(12) NOT NULL,
        fingerprint char(64) NOT NULL,
        tracked tinyint NOT NULL DEFAULT 0,
        PRIMARY KEY  (user_id),
        KEY readers (tracked,user_id)
    ) ENGINE=InnoDB;");
    if (upgrade_fixture_readers()) update_option('kura_accounts_version', 2, false);
}
add_action('init', static function () {
    if (fixture_enabled() && (int) get_option('kura_accounts_version') !== 2) install_accounts();
}, 15);

function snapshot_account(int $id, bool $policy_changed = false): ?array {
    global $wpdb;
    if (!fixture_enabled() || $id <= 0 || is_multisite()) return null;
    $table = account_table();
    if ((int) get_option('kura_accounts_version') !== 2) return null;
    // Read the version first. A competing writer invalidates this observation.
    for ($attempt = 0; $attempt < 3; $attempt++) {
        $prior = $wpdb->get_row($wpdb->prepare("SELECT * FROM $table WHERE user_id=%d", $id));
        if ($wpdb->last_error || $prior?->state === 'review') return null;
        $user = $wpdb->get_row($wpdb->prepare(
            "SELECT user_email,display_name,user_status,SHA2(user_pass,256) credential,
             (SELECT SHA2(meta_value,256) FROM $wpdb->usermeta WHERE user_id=%d AND meta_key='session_tokens') sessions
             FROM $wpdb->users WHERE ID=%d", $id, $id));
        if ($wpdb->last_error || (!$user && !$prior)) return null;
        if ($user && $prior?->state === 'deleted') return null;

        $state = 'deleted';
        if ($user) {
            // Require a current decision. Losing the policy must never lift a restriction.
            $allowed = apply_filters('kura_store_access', null, $id);
            if (!is_bool($allowed)) return null;
            $state = $allowed && (int) $user->user_status === 0 ? 'active' : 'disabled';
            // A permissive first native read is not evidence of reinstatement.
            if ($prior?->state === 'held' && (!$policy_changed || $state !== 'active')) $state = 'held';
        }
        $fingerprint = hash('sha256', serialize([KURA_SITE, $state, $user]));
        $revision = (int) ($prior->revision ?? 0);
        $reactivated = (int) ($prior->reactivated ?? 0);
        if ($fingerprint !== ($prior->fingerprint ?? null)) {
            $revision++;
            if (in_array($prior?->state, ['disabled', 'held'], true) && $state === 'active') $reactivated = $revision;
            $values = ['revision' => $revision, 'reactivated' => $reactivated,
                'state' => $state, 'fingerprint' => $fingerprint];
            $written = $prior
                ? $wpdb->update($table, $values, ['user_id' => $id, 'revision' => $prior->revision])
                : $wpdb->query($wpdb->prepare("INSERT IGNORE INTO $table (user_id,revision,state,fingerprint)
                    VALUES (%d,1,%s,%s)", $id, $state, $fingerprint));
            if ($written === false) return null;
            if (!$written) continue;
        }
        return ['wp_user_id' => $id, 'email' => $user->user_email ?? '', 'display_name' => $user->display_name ?? '',
            'security_revision' => $revision, 'access' => $state === 'active' ? 'active' : 'disabled',
            'reactivated_at_revision' => $reactivated];
    }
    return null;
}

function remember_reader(int $id, ?array $expected = null): bool {
    global $wpdb;
    $current = snapshot_account($id);
    if (!$current || ($expected && $expected !== $current)) return false;
    return $wpdb->update(account_table(), ['tracked' => 1], ['user_id' => $id]) !== false;
}

function notify_account(int $id, bool $policy_changed = false): void {
    global $wpdb;
    if (!fixture_enabled()) return;
    $table = account_table();
    $tracked = $wpdb->get_var($wpdb->prepare("SELECT tracked FROM $table WHERE user_id=%d", $id));
    if ($tracked === null) return;
    $account = snapshot_account($id, $policy_changed);
    if (!$account || !$tracked || !event_configured()) return;
    $key = 'kura_account_marker_' . $id;
    $marker = (string) $account['security_revision'];
    if (get_option($key) !== $marker && queue_event('account.changed', $id)) update_option($key, $marker, false);
}

add_action('kura_store_access_changed', static function ($id) { notify_account($id, true); }, 20);
foreach (['profile_update', 'deleted_user'] as $hook) {
    add_action($hook, __NAMESPACE__ . '\\notify_account', 20);
}
add_action('wp_set_password', static function ($ignored, $id) { notify_account($id); }, 20, 2);
foreach (['added_user_meta', 'updated_user_meta', 'deleted_user_meta'] as $hook) {
    add_action($hook, static function ($meta, $id, $key) {
        if ($key === 'session_tokens') notify_account($id);
    }, 20, 3);
}
