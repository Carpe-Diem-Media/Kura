<?php
namespace Kura\Connect;

defined('ABSPATH') || exit;

const OPERATE_CAP = 'kura_manage_integration';

function operator_request(array $data): ?array {
    if (!fixture_enabled() || !current_user_can(OPERATE_CAP) || !defined('KURA_OPERATOR_KEY') || strlen(KURA_OPERATOR_KEY) < 32
        || (defined('KURA_MAPPING_KEY') && KURA_OPERATOR_KEY === KURA_MAPPING_KEY)
        || (defined('KURA_EVENT_KEY') && KURA_OPERATOR_KEY === KURA_EVENT_KEY)
        || (defined('KURA_SNAPSHOT_KEY') && KURA_OPERATOR_KEY === KURA_SNAPSHOT_KEY)
        || (defined('KURA_IDENTITY_KEY') && KURA_OPERATOR_KEY === KURA_IDENTITY_KEY)) return null;
    $body = wp_json_encode(array_merge($data, ['site' => KURA_SITE, 'time' => time(), 'staff_id' => get_current_user_id()]));
    $response = wp_remote_post(KURA_API_ORIGIN . '/v1/staff/integration', [
        'timeout' => 12, 'redirection' => 0, 'limit_response_size' => 8192, 'body' => $body,
        'headers' => ['Content-Type' => 'application/json', 'X-Kura-Operator' => hash_hmac('sha256', $body, KURA_OPERATOR_KEY)],
    ]);
    if (is_wp_error($response) || wp_remote_retrieve_response_code($response) !== 200) return null;
    $result = json_decode(wp_remote_retrieve_body($response), true);
    return is_array($result) ? $result : null;
}

add_action('admin_menu', static function () {
    if (fixture_enabled()) add_submenu_page('woocommerce', 'Kura integration', 'Kura integration', OPERATE_CAP,
        'kura-integration', __NAMESPACE__ . '\\integration_page');
});

function integration_page(): void {
    if (!fixture_enabled() || !current_user_can(OPERATE_CAP)) {
        error_log('Kura integration operator access denied.');
        wp_die('Integration permission required.');
    }
    echo '<div class="wrap"><h1>Kura integration</h1><form method="get"><input type="hidden" name="page" value="kura-integration"><label>Order ID <input type="number" min="1" name="order" required></label><button class="button">Load</button></form>';
    $order = filter_var($_GET['order'] ?? '', FILTER_VALIDATE_INT);
    if (!$order || $order < 1) { echo '</div>'; return; }
    if ($_SERVER['REQUEST_METHOD'] === 'POST') {
        check_admin_referer('kura_integration_' . $order);
        $command = sanitize_key(wp_unslash($_POST['command'] ?? ''));
        $reason = sanitize_text_field(wp_unslash($_POST['reason'] ?? ''));
        $correlation = wp_unslash($_POST['correlation_id'] ?? '');
        $item = $command === 'restore' ? filter_var($_POST['item_id'] ?? '', FILTER_VALIDATE_INT) : null;
        $event = wp_unslash($_POST['event_id'] ?? '');
        if (!in_array($command, ['replay', 'reconcile', 'restore', 'correct_owner'], true)
            || !$reason || strlen($reason) > 500 || !wp_is_uuid($correlation)
            || ($command === 'restore' && (!$item || $item < 1))
            || ($command === 'replay' && !wp_is_uuid($event))) {
            error_log('Kura integration operator request rejected.');
            wp_die('Invalid integration request.');
        }
        $result = operator_request(['command' => $command, 'order_id' => $order, 'reason' => $reason,
            'correlation_id' => $correlation, 'event_id' => $event, 'item_id' => $item]);
        // A lost response does not prove the remote transaction failed.
        add_option('kura_operation_' . $correlation, [
            'operator' => get_current_user_id(), 'order' => $order, 'item_id' => $item, 'command' => $command,
            'receipt' => $command === 'replay' ? $event : null, 'reason' => $reason,
            'outcome' => $result ? ($result['status'] ?? 'accepted') : 'unconfirmed',
            'result_receipt' => $result['event_id'] ?? null, 'recorded_at' => time(),
        ], '', false);
        if (!$result) {
            error_log('Kura integration operator request failed: ' . $command . ' operator wp:' . get_current_user_id() . ' correlation ' . $correlation);
            echo '<p role="alert">Request failed or its result is unknown. Reload status before retrying.</p>';
        } else echo '<p>Request accepted. Reload status to check processing.</p>';
    }
    $sale = wc_get_order($order);
    if ($sale instanceof \WC_Order && $sale->get_payment_method() === 'payfast'
        && $sale->has_status('completed') && eligible_order($sale) && !verified_payfast_receipt($sale)) {
        echo '<p role="alert">PayFast settlement requires review. No valid Kura receipt is available. '
            . 'Replaying this order cannot recover payment evidence. Check the merchant record before any access decision. '
            . 'Do not ask the customer to pay again.</p>';
    }
    global $wpdb;
    $table = event_table();
    $failures = $wpdb->get_results($wpdb->prepare(
        "SELECT event_id, attempts FROM $table WHERE state='exhausted' AND JSON_EXTRACT(body, '$.wp_order_id')=%d LIMIT 20",
        $order
    ));
    foreach ($failures as $failure) {
        printf('<p>Delivery %s exhausted after %d attempts.</p>', esc_html($failure->event_id), (int) $failure->attempts);
    }
    $data = operator_request(['command' => 'status', 'order_id' => $order, 'correlation_id' => wp_generate_uuid4()]);
    if (!isset($data['events']) || !is_array($data['events'])) {
        echo '<p role="alert">Status unavailable.</p></div>'; return;
    }
    echo '<h2>Order ' . esc_html((string) $order) . '</h2><ul>';
    foreach ($data['events'] as $event) {
        printf('<li>%s: %s, attempts %s, error %s</li>', esc_html($event['id'] ?? ''),
            esc_html($event['status'] ?? ''), esc_html((string) ($event['attempt_count'] ?? '')),
            esc_html($event['last_error_code'] ?? ''));
    }
    echo '</ul><form method="post">';
    wp_nonce_field('kura_integration_' . $order);
    echo '<input type="hidden" name="correlation_id" value="' . esc_attr(wp_generate_uuid4()) . '">';
    echo '<label>Action <select name="command"><option value="reconcile">Reconcile order</option><option value="replay">Replay terminal receipt</option><option value="restore">Restore one purchase line, including its blocks, or release its hold</option><option value="correct_owner">Move all grants to the verified order owner</option></select></label> ';
    echo '<label>Original order item ID for restoration <input type="number" min="1" name="item_id"></label> ';
    echo '<label>Receipt ID for replay <input name="event_id"></label> <label>Reason <input name="reason" maxlength="500" required></label> <button class="button">Submit</button></form></div>';
}
