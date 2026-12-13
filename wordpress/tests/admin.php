<?php
namespace Kura\Connect;

// Run inside the isolated HPOS fixture, with WordPress's actual user and nonce checks.
add_filter('wp_die_handler', static fn () => static function () {
    throw new \RuntimeException('denied');
});
function denied_page(): void {
    ob_start();
    try {
        integration_page();
        throw new \RuntimeException('unauthorized page accepted');
    } catch (\RuntimeException $e) {
        check($e->getMessage() === 'denied', 'staff request denied');
    } finally {
        ob_end_clean();
    }
}
denied_page();
wp_get_current_user()->add_cap(OPERATE_CAP);
$_GET['order'] = (string) $retry;
$_SERVER['REQUEST_METHOD'] = 'POST';
$_POST = ['command' => 'reconcile', 'reason' => 'missed delivery', 'correlation_id' => wp_generate_uuid4()];
$_REQUEST['_wpnonce'] = 'invalid';
denied_page();
$_REQUEST['_wpnonce'] = wp_create_nonce('kura_integration_' . $retry);
remove_all_filters('pre_http_request');
$commands = [];
add_filter('pre_http_request', static function ($response, $args, $url) use (&$commands, $retry) {
    check($url === KURA_API_ORIGIN . '/v1/staff/integration', 'operator endpoint');
    $body = json_decode($args['body'], true);
    check($body['staff_id'] === 1 && $body['order_id'] === $retry && $body['site'] === KURA_SITE
        && hash_equals(hash_hmac('sha256', $args['body'], KURA_OPERATOR_KEY), $args['headers']['X-Kura-Operator']),
        'signed operator and order');
    if ($body['command'] === 'restore') {
        check($body['item_id'] === first_item($retry)->get_id(), 'signed original line ID');
        $commands[] = 'restore';
        return ['response' => ['code' => 200], 'body' => '{"status":"queued","event_id":"fixture-receipt"}'];
    }
    $commands[] = $body['command'];
    return ['response' => ['code' => 200], 'body' => '{"events":[]}'];
}, 10, 3);
ob_start();
integration_page();
ob_end_clean();
check($commands === ['reconcile', 'status'], 'authorized reconciliation and status');
$audit = get_option('kura_operation_' . $_POST['correlation_id']);
check($audit['order'] === $retry && $audit['operator'] === 1 && $audit['reason'] === 'missed delivery'
    && $audit['outcome'] === 'accepted', 'scoped operation recorded');
$_POST['command'] = 'restore';
$_POST['correlation_id'] = wp_generate_uuid4();
denied_page();
$_POST['item_id'] = (string) first_item($retry)->get_id();
ob_start();
integration_page();
ob_end_clean();
$audit = get_option('kura_operation_' . $_POST['correlation_id']);
check($audit['item_id'] === first_item($retry)->get_id() && $audit['outcome'] === 'queued'
    && $audit['result_receipt'] === 'fixture-receipt', 'targeted recovery receipt recorded');
echo "WooCommerce staff checks passed.\n";
