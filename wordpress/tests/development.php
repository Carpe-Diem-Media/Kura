<?php
namespace Kura\Connect;

// Run in separate CLI processes against the network-isolated WooCommerce fixture.
if (PHP_SAPI !== 'cli') exit;
$case = $argv[1];
define('ABSPATH', '/usr/src/wordpress/');
define('DB_HOST', '127.0.0.1');
define('DB_NAME', 'kura_fixture');
define('DB_USER', 'root');
define('DB_PASSWORD', '');
define('DB_CHARSET', 'utf8mb4');
define('WP_HTTP_BLOCK_EXTERNAL', true);
define('DISABLE_WP_CRON', true);
define('WP_ENVIRONMENT_TYPE', 'local');
define('KURA_TEST_FIXTURE', true);
define('KURA_SITE', 'fixture');
define('KURA_04D', $case !== 'disabled');
define('KURA_API_ORIGIN', 'https://kura-04d-api.voelgoed.co.za');
define('KURA_WP_ORIGIN', 'https://kura-04d-wp.voelgoed.co.za');
define('KURA_CALLBACK', 'https://kura-04d-link.voelgoed.co.za/login' . ($case === 'invalid' ? '/' : ''));
define('WP_HOME', KURA_WP_ORIGIN);
define('WP_SITEURL', WP_HOME);
foreach (['EVENT', 'SNAPSHOT', 'MAPPING', 'IDENTITY'] as $purpose) {
    define("KURA_{$purpose}_KEY", bin2hex(random_bytes(32)));
}
$_SERVER['HTTP_HOST'] = 'kura-04d-wp.voelgoed.co.za';
$_SERVER['REQUEST_URI'] = '/';
$_SERVER['HTTPS'] = 'on';
$table_prefix = 'proof_';
require ABSPATH . 'wp-settings.php';
add_filter('pre_wp_mail', '__return_true');
require __DIR__ . '/fixture-authority.php';
require __DIR__ . '/../kura-connect/kura-connect.php';
$enabled = $case === 'enabled';
if (configured() !== $enabled || event_configured() !== $enabled) {
    throw new \RuntimeException('Unexpected development authority');
}
echo "Development fixture $case passed\n";
