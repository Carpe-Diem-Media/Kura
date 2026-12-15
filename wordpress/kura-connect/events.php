<?php
namespace Kura\Connect;

defined('ABSPATH') || exit;

function event_table(): string {
    global $wpdb;
    return $wpdb->prefix . 'kura_events';
}

function install_events(): void {
    global $wpdb;
    require_once ABSPATH . 'wp-admin/includes/upgrade.php';
    $table = event_table();
    dbDelta("CREATE TABLE $table (
        event_id varchar(36) NOT NULL,
        body text NOT NULL,
        attempts int unsigned NOT NULL DEFAULT 0,
        next_attempt bigint unsigned NOT NULL DEFAULT 0,
        state varchar(16) NOT NULL DEFAULT 'pending',
        PRIMARY KEY  (event_id),
        KEY pending (state,next_attempt)
    ) ENGINE=InnoDB;");
    update_option('kura_events_version', 1, false);
}

function event_configured(): bool {
    return fixture_enabled() && defined('KURA_EVENT_KEY') && strlen(KURA_EVENT_KEY) >= 32
        && defined('KURA_SNAPSHOT_KEY') && strlen(KURA_SNAPSHOT_KEY) >= 32
        && KURA_EVENT_KEY !== KURA_SNAPSHOT_KEY
        && (!defined('KURA_IDENTITY_KEY') || (KURA_EVENT_KEY !== KURA_IDENTITY_KEY && KURA_SNAPSHOT_KEY !== KURA_IDENTITY_KEY))
        && (!defined('KURA_MAPPING_KEY') || (KURA_EVENT_KEY !== KURA_MAPPING_KEY && KURA_SNAPSHOT_KEY !== KURA_MAPPING_KEY))
        && defined('KURA_SITE') && KURA_SITE !== '' && defined('KURA_API_ORIGIN')
        && str_starts_with(KURA_API_ORIGIN, 'https://');
}

function queue_event(string $type, int $id): ?string {
    global $wpdb;
    if (!event_configured() || $id <= 0 || !in_array($type, ['order.changed', 'account.changed'], true)) return null;
    $event = ['event_id' => wp_generate_uuid4(), 'source_site' => KURA_SITE, 'type' => $type,
        $type === 'order.changed' ? 'wp_order_id' : 'wp_user_id' => $id];
    $body = wp_json_encode($event, JSON_UNESCAPED_SLASHES);
    if (!is_string($body) || strlen($body) > 2048 || !$wpdb->insert(event_table(), ['event_id' => $event['event_id'], 'body' => $body])) return null;
    if (function_exists('as_enqueue_async_action')) as_enqueue_async_action('kura_deliver_event', [$event['event_id']], 'kura');
    return $event['event_id'];
}

function deliver_event(string $id): void {
    global $wpdb;
    if (!event_configured()) return;
    $table = event_table();
    // Claim before network I/O. A process death leaves a bounded lease for repair.
    $claimed = $wpdb->query($wpdb->prepare("UPDATE $table SET attempts=attempts+1,next_attempt=%d WHERE event_id=%s AND state='pending' AND attempts<6 AND next_attempt<=%d", time() + 300, $id, time()));
    if ($claimed !== 1) return;
    $row = $wpdb->get_row($wpdb->prepare("SELECT body,attempts FROM $table WHERE event_id=%s", $id));
    $timestamp = (string) time();
    $response = wp_remote_post(KURA_API_ORIGIN . '/v1/integrations/woocommerce/events', [
        'timeout' => 5, 'redirection' => 0, 'limit_response_size' => 4096,
        'headers' => ['Content-Type' => 'application/json', 'X-Kura-Time' => $timestamp,
            'X-Kura-Signature' => hash_hmac('sha256', 'event.' . $timestamp . '.' . $row->body, KURA_EVENT_KEY)],
        'body' => $row->body,
    ]);
    $ack = is_wp_error($response) ? null : json_decode(wp_remote_retrieve_body($response), true);
    $ok = is_array($ack) && in_array(wp_remote_retrieve_response_code($response), [200, 202], true)
        && ($ack['event_id'] ?? null) === $id && ($ack['payload_hash'] ?? null) === hash('sha256', $row->body)
        && in_array($ack['status'] ?? null, ['received', 'retryable', 'applied', 'rejected', 'exhausted'], true);
    $state = $ok ? 'accepted' : ((int) $row->attempts >= 6 ? 'exhausted' : 'pending');
    $next = time() + min(3600, 30 * (2 ** ((int) $row->attempts - 1)));
    $wpdb->update($table, ['state' => $state, 'next_attempt' => $next], ['event_id' => $id]);
    if ($state === 'pending' && function_exists('as_schedule_single_action')) as_schedule_single_action($next, 'kura_deliver_event', [$id], 'kura');
}
add_action('kura_deliver_event', __NAMESPACE__ . '\\deliver_event');

function repair_events(): void {
    global $wpdb;
    if (!event_configured()) return;
    $table = event_table();
    // Recover a worker that died on its last claim without silently resetting its budget.
    $wpdb->query($wpdb->prepare("UPDATE $table SET state='exhausted' WHERE state='pending' AND attempts>=6 AND next_attempt<=%d LIMIT 100", time()));
    $ids = $wpdb->get_col($wpdb->prepare("SELECT event_id FROM $table WHERE state='pending' AND attempts<6 AND next_attempt<=%d ORDER BY next_attempt LIMIT 100", time()));
    foreach ($ids as $id) if (!as_has_scheduled_action('kura_deliver_event', [$id], 'kura')) as_enqueue_async_action('kura_deliver_event', [$id], 'kura');
    // Advance bounded pages, then wrap so changes behind the cursor are revisited.
    $page = max(1, (int) get_option('kura_repair_page', 1));
    $orders = wc_get_orders(['limit' => 100, 'offset' => ($page - 1) * 50, 'orderby' => 'ID', 'order' => 'ASC', 'return' => 'ids']);
    foreach ($orders as $id) notify_order((int) $id);
    update_option('kura_repair_page', count($orders) < 100 ? 1 : $page + 1, false);

    $page = max(1, (int) get_option('kura_reader_page', 1));
    $readers = get_users(['meta_key' => '_kura_reader', 'meta_value' => KURA_SITE, 'fields' => 'ID',
        'number' => 100, 'paged' => $page, 'orderby' => 'ID', 'order' => 'ASC']);
    foreach ($readers as $id) notify_account((int) $id);
    update_option('kura_reader_page', count($readers) < 100 ? 1 : $page + 1, false);
}
add_action('kura_repair_events', __NAMESPACE__ . '\\repair_events');
add_action('init', static function () {
    if (!event_configured()) return;
    if ((int) get_option('kura_events_version') !== 1) install_events();
    if (function_exists('as_has_scheduled_action') && !as_has_scheduled_action('kura_repair_events', [], 'kura'))
        as_schedule_recurring_action(time() + 60, 3600, 'kura_repair_events', [], 'kura');
}, 20);

function eligible_order($order): bool {
    foreach ($order->get_items('line_item') as $item) {
        $sold = purchase_snapshot($item);
        if ($sold['state'] === 'reader') return true;
    }
    return false;
}
function notify_order(int $id): void {
    if (!event_configured()) return;
    $order = wc_get_order($id);
    if (!$order) return;
    if (!eligible_order($order) && get_option('kura_order_marker_' . $id, false) === false) return;
    $synthetic = $order->get_payment_method() === '' && fixture_settled($order);
    if ($order->get_customer_id() && $order->is_paid() && $synthetic) {
        remember_reader($order->get_customer_id());
    }
    $lines = [];
    foreach ($order->get_items('line_item') as $item) {
        $sold = purchase_snapshot($item);
        $lines[] = [$item->get_id(), line_identity($item), $sold];
    }
    $refunds = refund_evidence($order);
    if ($refunds === null) return;
    $marker = hash('sha256', serialize([$synthetic, $order->get_payment_method(), $order->get_transaction_id(),
        $order->get_meta(PAYFAST_RECEIPT), $order->get_meta('_paystack_txn_ref'), $order->get_meta('_payflex_order_id'),
        $order->get_status(), $order->get_customer_id(), $order->get_date_paid()?->getTimestamp(), $refunds, $lines]));
    $key = 'kura_order_marker_' . $id;
    if (get_option($key) !== $marker && queue_event('order.changed', $id)) update_option($key, $marker, false);
}
function remember_reader(int $id): void {
    if (event_configured() && get_user_meta($id, '_kura_reader', true) !== KURA_SITE) {
        update_user_meta($id, '_kura_reader', KURA_SITE);
    }
}
function notify_account(int $id): void {
    if (!event_configured() || get_user_meta($id, '_kura_reader', true) !== KURA_SITE) return;
    $user = get_userdata($id);
    if (!$user) return;
    $marker = hash('sha256', serialize([$user->user_email, $user->display_name, snapshot_account($id)]));
    $key = 'kura_account_marker_' . $id;
    if (get_option($key) !== $marker && queue_event('account.changed', $id)) update_option($key, $marker, false);
}
foreach (['woocommerce_payment_complete', 'woocommerce_order_status_changed', 'woocommerce_order_refunded', 'woocommerce_update_order'] as $hook) {
    add_action($hook, static function ($value) {
        try {
            notify_order((int) $value);
        } catch (\Throwable $failure) {
            error_log('Kura order notification deferred to repair');
        }
    });
}
add_action('woocommerce_update_order_refund', static function ($id, $refund) {
    try {
        if ($refund instanceof \WC_Order_Refund) notify_order((int) $refund->get_parent_id());
    } catch (\Throwable $failure) {
        error_log('Kura order notification deferred to repair');
    }
}, 20, 2);
add_action('woocommerce_refund_deleted', static function ($refund_id, $order_id) {
    try {
        notify_order((int) $order_id);
    } catch (\Throwable $failure) {
        error_log('Kura order notification deferred to repair');
    }
}, 20, 2);
foreach (['profile_update', 'deleted_user', 'wp_set_password'] as $hook) {
    add_action($hook, static function ($first, $second = null) use ($hook) {
        $id = (int) ($hook === 'wp_set_password' ? $second : $first);
        notify_account($id);
    }, 20, 2);
}

function fixture_enabled(): bool {
    return function_exists(__NAMESPACE__ . '\\fixture_settled') && function_exists(__NAMESPACE__ . '\\fixture_account')
        && defined('KURA_TEST_FIXTURE') && KURA_TEST_FIXTURE === true && defined('WP_HTTP_BLOCK_EXTERNAL') && WP_HTTP_BLOCK_EXTERNAL
        && defined('KURA_SITE') && KURA_SITE === 'fixture' && defined('KURA_API_ORIGIN')
        && (KURA_API_ORIGIN === 'https://kura.invalid' || development_fixture())
        && wp_get_environment_type() === 'local';
}
function snapshot_account(int $id): ?array {
    if (!fixture_enabled()) return null;
    return fixture_account($id);
}
function canonical_snapshot(array $event): ?array {
    $id = (int) ($event['wp_user_id'] ?? 0);
    $base = ['source_site' => KURA_SITE, 'type' => $event['type'], 'complete' => true];
    if ($event['type'] === 'account.changed') {
        $account = snapshot_account($id);
        return $account ? $base + ['wp_user_id' => $id, 'account' => $account] : null;
    }
    $order = wc_get_order((int) ($event['wp_order_id'] ?? 0));
    if (!$order) return null;
    $id = $order->get_customer_id();
    $account = snapshot_account($id);
    if (!$account) return null;
    $lines = [];
    $manifest = $order->get_meta(SOLD, true, 'edit');
    $remaining = is_array($manifest['lines'] ?? null) ? $manifest['lines'] : null;
    if ($remaining === null || count($order->get_meta(SOLD, false, 'edit')) !== 1
        || ($manifest['site'] ?? null) !== KURA_SITE || ($manifest['order'] ?? null) !== $order->get_id()) return null;
    foreach ($order->get_items('line_item') as $item) {
        $sold = purchase_snapshot($item);
        $evidence = array_diff_key($sold, ['site' => true, 'order' => true]);
        $index = array_search($evidence, $remaining, true);
        if ($index === false) return null;
        unset($remaining[$index]);
        $lines[] = ['id' => $item->get_id(), 'product' => $item->get_product_id(), 'variation' => $item->get_variation_id(),
            'quantity' => $item->get_quantity(), 'state' => $sold['state'], 'revision' => $sold['revision'] ?? null, 'scope_ids' => $sold['scope_ids'] ?? []];
    }
    if ($remaining) return null;
    $refunds = refund_evidence($order);
    if ($refunds === null) return null;
    $settled = settled_order($order);
    // A provider outage must not suppress independently confirmed refunds.
    if ($settled === null && !$refunds['count']) return null;
    $settled ??= false;
    if ($settled) remember_reader($id);
    return $base + ['wp_order_id' => $order->get_id(), 'wp_user_id' => $id, 'status' => $order->get_status(),
        'paid' => $order->is_paid(), 'refunded' => $refunds['count'] > 0, 'settled' => $settled,
        'line_count' => count($lines), 'lines' => $lines, 'refunds' => $refunds, 'account' => $account];
}
function valid_event(array $event): bool {
    $type = $event['type'] ?? null;
    $subject = $type === 'order.changed' ? 'wp_order_id' : ($type === 'account.changed' ? 'wp_user_id' : null);
    $keys = array_keys($event); sort($keys);
    $expected = ['event_id', 'source_site', 'type', $subject]; sort($expected);
    return $subject && $keys === $expected && ($event['source_site'] ?? null) === KURA_SITE
        && is_string($event['event_id'] ?? null) && preg_match('/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/D', $event['event_id'])
        && is_int($event[$subject]) && $event[$subject] > 0;
}
add_action('rest_api_init', static function () {
    register_rest_route('kura/v1', '/snapshot', [
        'methods' => 'POST',
        'permission_callback' => static function (\WP_REST_Request $request) {
            $body = $request->get_body(); $time = $request->get_header('x-kura-time');
            return event_configured() && strlen($body) <= 2048 && preg_match('/^[0-9]{1,12}$/D', $time)
                && abs(time() - (int) $time) <= 300
                && hash_equals(hash_hmac('sha256', 'snapshot.' . $time . '.' . $body, KURA_SNAPSHOT_KEY), (string) $request->get_header('x-kura-signature'));
        },
        'callback' => static function (\WP_REST_Request $request) {
            $body = $request->get_body(); $event = json_decode($body, true);
            // Exact re-encoding rules reject duplicate keys and unexpected representations.
            if (!is_array($event) || !valid_event($event) || wp_json_encode($event, JSON_UNESCAPED_SLASHES) !== $body)
                return new \WP_REST_Response(['error' => 'invalid'], 400);
            $snapshot = canonical_snapshot($event);
            return new \WP_REST_Response($snapshot ?? ['error' => 'unavailable'], $snapshot ? 200 : 503, ['Cache-Control' => 'private, no-store']);
        },
    ]);
});
