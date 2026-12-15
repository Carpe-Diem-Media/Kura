<?php
namespace Kura\Connect;

require_once ABSPATH . 'wp-admin/includes/template.php';
publication_denied(__NAMESPACE__ . '\\entitlement_page');
wp_get_current_user()->add_cap(ENTITLEMENT_CAP);
$_POST = ['command' => 'lookup', 'identity' => 'reader@example.invalid'];
$_REQUEST['_wpnonce'] = 'wrong';
publication_denied(__NAMESPACE__ . '\\entitlement_submit');
$_REQUEST['_wpnonce'] = wp_create_nonce('kura_lookup');
remove_all_filters('pre_http_request');
$reader = wp_generate_uuid4();
$scope = ['id' => wp_generate_uuid4(), 'title' => '<script>Book</script>', 'key' => 'book', 'format' => 'pdf'];
$grant = wp_generate_uuid4();
$requests = [];
add_filter('pre_http_request', static function ($response, $args, $url) use (&$requests, $reader, $scope, $grant) {
    check($url === KURA_API_ORIGIN . '/v1/staff/entitlements', 'entitlement endpoint');
    $body = json_decode($args['body'], true);
    check($body['staff_id'] === 1 && $body['site'] === KURA_SITE &&
        hash_equals(hash_hmac('sha256', $args['body'], KURA_ENTITLEMENT_KEY), $args['headers']['X-Kura-Entitlement']), 'entitlement signature');
    $requests[] = $body;
    $result = $body['command'] === 'lookup' ?
        ['id' => $reader, 'email' => 'reader@example.invalid', 'status' => 'active', 'store_id' => 7,
         'store_disabled' => false, 'scopes' => [$scope], 'grants' => [
            ['id' => $grant, 'scope' => $scope, 'source_kind' => 'purchase', 'effective' => true,
             'status' => 'active', 'operator_block' => false, 'granted_at' => '2026-12-01', 'history' => []]]] :
        ['id' => $grant];
    return ['response' => ['code' => 200], 'body' => wp_json_encode($result)];
}, 10, 3);
ob_start();
entitlement_page();
$html = ob_get_clean();
check(str_contains($html, 'Effective scope access: Yes') && str_contains($html, '#7 claimed')
    && str_contains($html, '&lt;script&gt;Book') && !str_contains($html, '<script>Book'), 'escaped entitlement view');
preg_match_all('/name="operation" value="([^"]+)"/', $html, $operations);
foreach (['grant', 'revoke'] as $index => $command) {
    $operation = $operations[1][$index];
    $target = $index ? $grant : $scope['id'];
    $_POST = compact('reader', 'operation', 'target', 'command') + ['staff_id' => 99, 'reason' => 'Case 42'];
    $_REQUEST['_wpnonce'] = wp_create_nonce("kura_$command:$reader:$operation:" . ($index ? $grant : ''));
    entitlement_submit();
    $sent = $requests[count($requests) - 2];
    check($sent['command'] === $command && $sent['input'] === compact('reader', 'operation', 'target')
        && $sent['reason'] === 'Case 42', 'single grant command');
    $_POST['operation'] = wp_generate_uuid4();
    publication_denied(__NAMESPACE__ . '\\entitlement_submit');
}
echo "Entitlement administration passed.\n";
