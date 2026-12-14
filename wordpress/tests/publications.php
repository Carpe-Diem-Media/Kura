<?php
namespace Kura\Connect;

// The HPOS fixture installs a throwing wp_die handler in admin.php.
function publication_denied(callable $action): void {
    try {
        $action();
        throw new \RuntimeException('unauthorized catalogue operation accepted');
    } catch (\RuntimeException $error) {
        check($error->getMessage() === 'denied', 'publication permission or nonce denied');
    }
}
publication_denied(__NAMESPACE__ . '\\publication_page');
wp_get_current_user()->add_cap(PUBLICATION_CAP);
$_GET = [];
$_POST = ['command' => 'create', 'title' => 'Fixture', 'reason' => 'First draft', 'staff_id' => 88, 'status' => 'published'];
$_REQUEST['_wpnonce'] = 'wrong';
publication_denied(__NAMESPACE__ . '\\publication_submit');
$_REQUEST['_wpnonce'] = wp_create_nonce('kura_publication_');
remove_all_filters('pre_http_request');
$commands = [];
$put_status = 412;
$id = wp_generate_uuid4();
$upload = 'https://' . str_repeat('0', 32) . '.r2.cloudflarestorage.com/fixture/synthetic';
add_filter('pre_http_request', static function ($response, $args, $url) use (&$commands, &$put_status, $id, $upload) {
    if ($url === $upload) {
        check($args['method'] === 'PUT' && $args['redirection'] === 0 && $args['headers']['If-None-Match'] === '*'
            && $args['body'] === file_get_contents(__FILE__) && (int) $args['headers']['Content-Length'] === filesize(__FILE__), 'conditional file PUT');
        return ['response' => ['code' => $put_status], 'body' => ''];
    }
    check($url === KURA_API_ORIGIN . '/v1/staff/publications', 'publication endpoint');
    $body = json_decode($args['body'], true);
    check($body['staff_id'] === 1 && $body['site'] === KURA_SITE &&
        hash_equals(hash_hmac('sha256', $args['body'], KURA_PUBLICATION_KEY), $args['headers']['X-Kura-Publication']), 'publication signature');
    $commands[] = $body['command'];
    if ($body['command'] === 'create') {
        check($body['input']['title'] === 'Fixture' && !isset($body['input']['status']) && $body['reason'] === 'First draft', 'allowed metadata only');
    }
    $result = match ($body['command']) {
        'create' => ['id' => $id, 'status' => 'draft'],
        'register' => ['id' => $id, 'upload_url' => $upload],
        'check' => ['id' => $id, 'status' => 'verified'],
        'details' => ['id' => $id, 'title' => '<script>book</script>', 'status' => 'draft',
            'scopes' => [['id' => $id, 'key' => 'book', 'format' => 'pdf', 'files' => [
                ['id' => $id, 'version' => 1, 'size_bytes' => 15, 'status' => 'verified']]]]],
    };
    return ['response' => ['code' => 200], 'body' => wp_json_encode($result)];
}, 10, 3);
add_filter('wp_redirect', static function ($url) use ($id) {
    check(str_contains($url, $id) && str_contains($url, 'result=saved'), 'redirect to saved publication');
    throw new \RuntimeException('redirected');
});
try {
    publication_submit();
    throw new \RuntimeException('missing redirect');
} catch (\RuntimeException $error) {
    check($error->getMessage() === 'redirected', 'valid submission');
}
$_GET['publication'] = $id;
ob_start();
publication_page();
$html = ob_get_clean();
check(str_contains($html, 'Release file') && str_contains($html, '&lt;script&gt;book') && !str_contains($html, '<script>book'), 'escape and display lifecycle');
check(publication_upload($id, __FILE__, 'First file')['error'] === 'upload_failed', 'failed upload');
check($commands === ['create','details','register'], 'failed PUT stops verification');
$put_status = 200;
check(publication_upload($id, __FILE__, 'New version')['status'] === 'verified' && end($commands) === 'check', 'verify after upload');
echo "Publication administration passed.\n";
