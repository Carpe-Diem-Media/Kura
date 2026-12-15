<?php
namespace Kura\Connect;
define('ABSPATH', __DIR__);
define('KURA_COVER_ORIGIN', 'https://covers.example');
define('KURA_API_ORIGIN', 'https://api.example');
define('KURA_SITE', 'fixture');
define('KURA_MAPPING_KEY', str_repeat('m', 32));
define('KURA_PUBLICATION_KEY', str_repeat('p', 32));
function add_action(...$args) {}
function wp_parse_url($url, $component = -1) { return parse_url($url, $component); }
function current_user_can($cap) { return true; }
function get_current_user_id() { return 1; }
function wp_json_encode($value) { return json_encode($value); }
function sanitize_text_field($value) { return $value; }
function wp_is_uuid($id) { return $id === 'scope-1' || $id === 'scope-2'; }
function is_wp_error($response) { return false; }
function wp_remote_retrieve_response_code($response) { return 200; }
function wp_remote_retrieve_body($response) { return json_encode($response); }
function wp_remote_post($url, $args) {
    $body = json_decode($args['body'], true);
    if (str_ends_with($url, '/offer')) return ['source_site' => 'fixture', 'wp_product_id' => $body['offer']['wp_product_id'],
        'wp_variation_id' => $body['offer']['wp_variation_id'], 'revision' => 1, 'scope_ids' => $GLOBALS['mapped_scopes']];
    return ['cover_url' => 'https://old.example/cover.jpg', 'scopes' => [['id' => 'scope-1']]];
}
function wc_get_product($id) { return $id === 10 || $id === 20 ? new Product($id) : null; }
class Product {
    function __construct(private int $id) {}
    function get_status() { return 'publish'; }
    function is_type($type) { return $type === 'simple'; }
    function get_image_id() { return $this->id; }
}
function wp_attachment_is_image($id) { return in_array($id, [10, 20], true); }
function wp_get_attachment_url($id) { return 'https://covers.example/' . $id . '.jpg'; }
require __DIR__ . '/../kura-connect/offers.php';
require __DIR__ . '/../kura-connect/publications.php';
function check_cover($condition, $name) { if (!$condition) throw new \RuntimeException($name); }
check_cover(approved_cover_url('https://covers.example/10.jpg'), 'approved origin');
foreach (['http://covers.example/10.jpg', 'https://covers.example.evil/10.jpg', 'https://user@covers.example/10.jpg', 'https://covers.example:444/10.jpg', 'https://covers.example/10.jpg?signature=secret'] as $url) {
    check_cover(!approved_cover_url($url), 'reject unapproved URL');
}
check_cover(publication_cover(['cover_source' => 'media', 'cover_attachment' => '10'], '') === 'https://covers.example/10.jpg', 'media selection');
check_cover(publication_cover(['cover_source' => 'media', 'cover_attachment' => '99'], '') === null, 'non-image rejected');
check_cover(publication_cover(['cover_source' => 'manual', 'cover_url' => 'https://covers.example/manual.jpg'], '') === 'https://covers.example/manual.jpg', 'manual override');
check_cover(publication_cover(['cover_source' => 'manual', 'cover_url' => 'https://old.example/cover.jpg'], 'publication') === 'https://old.example/cover.jpg', 'existing cover preserved');
check_cover(publication_cover(['cover_source' => 'manual', 'cover_url' => 'https://old.example/other.jpg'], 'publication') === null, 'unapproved replacement rejected');
$GLOBALS['mapped_scopes'] = ['scope-1'];
foreach ([10, 20] as $product) {
    check_cover(publication_cover(['cover_source' => 'product', 'cover_product' => $product, 'cover_variation' => 0], 'publication') === "https://covers.example/$product.jpg", 'explicit product selection');
}
$GLOBALS['mapped_scopes'] = ['scope-2'];
check_cover(publication_cover(['cover_source' => 'product', 'cover_product' => 10, 'cover_variation' => 0], 'publication') === null, 'unrelated mapping rejected');
echo "Cover selection passed.\n";
