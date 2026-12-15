<?php
namespace Kura\Connect;

defined('ABSPATH') || exit;

const PUBLICATION_CAP = 'kura_manage_publications';
const PUBLICATION_FIELDS = ['title', 'author', 'description', 'language', 'cover_url'];

function publication_request(string $command, array $input, string $reason = ''): array {
    return library_request('Publication', $command, $input, $reason);
}

function library_request(string $service, string $command, array $input, string $reason): array {
    $failure = ['error' => 'unavailable'];
    $capability = match ($service) {
        'Publication' => PUBLICATION_CAP,
        'Entitlement' => ENTITLEMENT_CAP,
    };
    $setting = 'KURA_' . strtoupper($service) . '_KEY';
    if (!current_user_can($capability) || !defined('KURA_SITE') || !defined('KURA_API_ORIGIN')
        || wp_parse_url(KURA_API_ORIGIN, PHP_URL_SCHEME) !== 'https'
        || !defined($setting) || strlen(constant($setting)) < 32) return $failure;
    foreach (['KURA_PUBLICATION_KEY', 'KURA_ENTITLEMENT_KEY', 'KURA_MAPPING_KEY', 'KURA_OPERATOR_KEY',
        'KURA_EVENT_KEY', 'KURA_IDENTITY_KEY', 'KURA_SNAPSHOT_KEY'] as $key) {
        if ($key !== $setting && defined($key) && constant($key) === constant($setting)) return $failure;
    }
    $body = wp_json_encode(['site' => KURA_SITE, 'staff_id' => get_current_user_id(), 'time' => time(),
        'command' => $command, 'input' => (object) $input, 'reason' => $reason]);
    $response = wp_remote_post(rtrim(KURA_API_ORIGIN, '/') . '/v1/staff/' . strtolower($service) . 's', [
        'timeout' => $command === 'check' ? 100 : 15, 'redirection' => 0, 'body' => $body,
        'headers' => ['Content-Type' => 'application/json',
            'X-Kura-' . $service => hash_hmac('sha256', $body, constant($setting))],
    ]);
    if (is_wp_error($response) || !in_array(wp_remote_retrieve_response_code($response), [200, 409], true)) return $failure;
    $result = json_decode(wp_remote_retrieve_body($response), true);
    return is_array($result) ? $result : $failure;
}

function approved_cover_url(string $url): bool {
    if ($url === '') return true;
    if (!defined('KURA_COVER_ORIGIN')) return false;
    $origin = wp_parse_url(KURA_COVER_ORIGIN);
    $parts = wp_parse_url($url);
    if (!$origin || !$parts || ($origin['scheme'] ?? '') !== 'https' || ($parts['scheme'] ?? '') !== 'https'
        || empty($origin['host']) || empty($parts['host']) || isset($origin['user']) || isset($origin['pass'])
        || isset($parts['user']) || isset($parts['pass']) || isset($parts['query']) || isset($parts['fragment'])
        || isset($origin['query']) || isset($origin['fragment']) || !in_array($origin['path'] ?? '', ['', '/'], true)) return false;
    return strtolower($origin['host']) === strtolower($parts['host'])
        && ($origin['port'] ?? 443) === ($parts['port'] ?? 443);
}

function publication_attachment_url(int $id): ?string {
    if ($id < 1 || !wp_attachment_is_image($id)) return null;
    $url = wp_get_attachment_url($id);
    return is_string($url) ? $url : null;
}

function publication_cover(array $post, string $id): ?string {
    $source = $post['cover_source'] ?? 'manual';
    if ($source === 'manual') {
        $url = trim(sanitize_text_field($post['cover_url'] ?? ''));
        if ($id !== '' && !approved_cover_url($url)) {
            $current = publication_request('details', ['id' => $id]);
            if (isset($current['cover_url']) && is_string($current['cover_url']) && $current['cover_url'] === $url) return $url;
        }
    } elseif ($source === 'media') {
        $attachment = filter_var($post['cover_attachment'] ?? '', FILTER_VALIDATE_INT);
        $url = publication_attachment_url((int) $attachment);
    } elseif ($source === 'product' && $id !== '') {
        if (!current_user_can(MAP_CAP)) return null;
        $product = filter_var($post['cover_product'] ?? '', FILTER_VALIDATE_INT);
        $variation = filter_var($post['cover_variation'] ?? '', FILTER_VALIDATE_INT);
        if (!$product || $product < 1 || $variation === false || $variation < 0 || !exact_offer($product, $variation)) return null;
        $details = publication_request('details', ['id' => $id]);
        $offer = staff_request('inspect', ['wp_product_id' => $product, 'wp_variation_id' => $variation]);
        if (!$offer || empty($offer['revision']) || !isset($details['scopes']) || !is_array($details['scopes'])
            || !array_intersect($offer['scope_ids'], array_column($details['scopes'], 'id'))) return null;
        $item = wc_get_product($variation ?: $product);
        $attachment = $item ? $item->get_image_id() : 0;
        if (!$attachment && $variation) $attachment = wc_get_product($product)->get_image_id();
        $url = publication_attachment_url((int) $attachment);
    } else return null;
    return is_string($url) && approved_cover_url($url) ? $url : null;
}

function publication_upload(string $scope, string $path, string $reason): array {
    $size = filesize($path);
    if (!$size || $size > 128 * MB_IN_BYTES) return ['error' => 'too_large'];
    $file = publication_request('register', ['scope_id' => $scope, 'size_bytes' => $size], $reason);
    if (!isset($file['upload_url'], $file['id'])) return ['error' => $file['error'] ?? 'unavailable'];

    // Keep the signed URL on the server. The signature binds both length and create-only PUT.
    $url = $file['upload_url'];
    $parts = wp_parse_url($url);
    if (($parts['scheme'] ?? '') !== 'https' || !preg_match('/^[a-f0-9]{32}\.r2\.cloudflarestorage\.com$/D', $parts['host'] ?? '')
        || isset($parts['user']) || isset($parts['port'])) return ['error' => 'upload_failed'];
    $bytes = file_get_contents($path);
    if ($bytes === false || strlen($bytes) !== $size) return ['error' => 'upload_failed'];
    $put = wp_remote_request($url, ['method' => 'PUT', 'redirection' => 0, 'timeout' => 120,
        'headers' => ['If-None-Match' => '*', 'Content-Length' => (string) $size], 'body' => $bytes, 'data_format' => 'body']);
    if (is_wp_error($put) || wp_remote_retrieve_response_code($put) !== 200) return ['error' => 'upload_failed'];
    return publication_request('check', ['id' => $file['id']], $reason);
}

function catalogue_url(string $id = ''): string {
    $url = admin_url('admin.php?page=kura-publications');
    return $id ? add_query_arg('publication', $id, $url) : $url;
}

add_action('admin_menu', static function () {
    $hook = add_submenu_page('woocommerce', 'Kura publications', 'Kura publications', PUBLICATION_CAP,
        'kura-publications', __NAMESPACE__ . '\\publication_page');
    if (!$hook) return;
    add_action('load-' . $hook, __NAMESPACE__ . '\\publication_submit');
    add_action('load-' . $hook, __NAMESPACE__ . '\\publication_media');
});

function publication_media(): void {
    wp_enqueue_media();
    wp_add_inline_script('media-editor', <<<'JS'
jQuery(function ($) {
    $('.kura-cover-select').on('click', function () {
        const form = $(this).closest('form');
        const frame = wp.media({title: 'Choose cover image', multiple: false, library: {type: 'image'}});
        frame.on('select', function () {
            const item = frame.state().get('selection').first().toJSON();
            form.find('.kura-cover-attachment').val(item.id);
            form.find('.kura-cover-name').text(item.filename);
            form.find('input[name=cover_source][value=media]').prop('checked', true);
        });
        frame.open();
    });
});
JS
    );
}

function publication_submit(): void {
    if ($_SERVER['REQUEST_METHOD'] !== 'POST') return;
    if (!current_user_can(PUBLICATION_CAP)) wp_die('Publication permission required.');
    $id = sanitize_text_field(wp_unslash($_GET['publication'] ?? ''));
    check_admin_referer('kura_publication_' . $id);
    $post = wp_unslash($_POST);
    $command = sanitize_key($post['command'] ?? '');
    $reason = sanitize_text_field($post['reason'] ?? '');
    $target = sanitize_text_field($post['target'] ?? '');
    if ($reason === '' || strlen($reason) > 500) wp_die('Enter a reason of up to 500 bytes.');
    switch ($command) {
        case 'create':
        case 'edit':
            $input = [];
            foreach (PUBLICATION_FIELDS as $field) {
                $input[$field] = $field === 'description' ? sanitize_textarea_field($post[$field] ?? '') : sanitize_text_field($post[$field] ?? '');
            }
            $cover = publication_cover($post, $id);
            if ($cover === null) {
                wp_safe_redirect(add_query_arg('result', 'invalid_cover', catalogue_url($id)));
                exit;
            }
            $input['cover_url'] = $cover;
            if ($command === 'edit') $input['id'] = $id;
            break;
        case 'scope':
            $input = ['publication_id' => $id, 'key' => sanitize_text_field($post['key'] ?? ''), 'format' => sanitize_key($post['format'] ?? '')];
            break;
        case 'publish':
        case 'archive':
        case 'republish':
            $input = ['id' => $id];
            break;
        case 'check':
        case 'release':
        case 'replace':
            $input = ['id' => $target];
            break;
        case 'upload':
            $upload = $_FILES['publication_file'] ?? [];
            if (($upload['error'] ?? null) !== UPLOAD_ERR_OK || !is_uploaded_file($upload['tmp_name'])) {
                $result = ['error' => 'upload_failed'];
            } else {
                $result = publication_upload($target, $upload['tmp_name'], $reason);
            }
            break;
        default:
            wp_die('Unknown publication command.');
    }
    $result ??= publication_request($command, $input, $reason);
    if ($command === 'create' && isset($result['id'])) $id = $result['id'];
    $notice = $result['error'] ?? (($result['status'] ?? '') === 'rejected' ? 'rejected' : 'saved');
    if ($command === 'archive' && $notice === 'invalid_operation') $notice = 'blocked';
    wp_safe_redirect(add_query_arg('result', $notice, catalogue_url($id)));
    exit;
}

function publication_form(string $id, string $command, string $label, string $target = '', array $values = []): void {
    echo '<form method="post" enctype="multipart/form-data" action="' . esc_url(catalogue_url($id)) . '">';
    wp_nonce_field('kura_publication_' . $id);
    echo '<input type="hidden" name="command" value="' . esc_attr($command) . '"><input type="hidden" name="target" value="' . esc_attr($target) . '">';
    if (in_array($command, ['edit','create'], true)) {
        foreach (PUBLICATION_FIELDS as $field) {
            if ($field === 'cover_url') continue;
            $value = $values[$field] ?? ($field === 'language' ? 'af' : '');
            echo '<p><label>' . esc_html(ucfirst($field)) . '<br>';
            if ($field === 'description') {
                echo '<textarea name="description" class="large-text" rows="4">' . esc_textarea($value) . '</textarea>';
            } else {
                echo '<input class="regular-text" name="' . esc_attr($field) . '" value="' . esc_attr($value) . '"'
                    . (in_array($field, ['title','language'], true) ? ' required' : '') . '>';
            }
            echo '</label></p>';
        }
        echo '<fieldset><legend>Cover source</legend><p><label><input type="radio" name="cover_source" value="manual" checked> Manual public HTTPS URL</label> <input class="regular-text" name="cover_url" value="' . esc_attr($values['cover_url'] ?? '') . '"></p>';
        echo '<p><label><input type="radio" name="cover_source" value="media"> Media Library image</label> <input type="hidden" name="cover_attachment" class="kura-cover-attachment"><button type="button" class="button kura-cover-select">Choose image</button> <span class="kura-cover-name"></span></p>';
        if ($id !== '' && current_user_can(MAP_CAP)) echo '<p><label><input type="radio" name="cover_source" value="product"> Adopt a mapped WooCommerce product image</label> <label>Product ID <input type="number" min="1" name="cover_product"></label> <label>Variation ID (0 for simple) <input type="number" min="0" name="cover_variation" value="0"></label></p>';
        echo '<p>Cover URLs must use the configured approved public HTTPS origin.</p></fieldset>';
    } elseif ($command === 'scope') {
        echo '<label>Permanent scope key <input name="key" required></label> <label>Format <select name="format">';
        foreach (['epub','pdf','mp3'] as $format) echo '<option value="' . esc_attr($format) . '">' . esc_html(strtoupper($format)) . '</option>';
        echo '</select></label> ';
    } elseif ($command === 'upload') {
        echo '<label>New version <input type="file" name="publication_file" required></label> ';
    }
    echo '<label>Reason <input name="reason" required maxlength="500"></label> <button class="button">' . esc_html($label) . '</button></form>';
}

function publication_page(): void {
    if (!current_user_can(PUBLICATION_CAP)) wp_die('Publication permission required.');
    $id = sanitize_text_field(wp_unslash($_GET['publication'] ?? ''));
    $data = $id ? publication_request('details', ['id' => $id]) : publication_request('list', []);
    $messages = [
        'saved' => 'Changes saved.',
        'invalid_cover' => 'Cover not saved. Check the approved public origin, image and current product mapping.',
        'blocked' => 'Archive failed. Withdraw active offers and confirm the removals in Kura scopes, then retry.',
        'too_large' => 'Choose a nonempty file up to 128 MiB.',
        'upload_failed' => 'Upload failed. Check the server upload limit. If a version is pending, check it before uploading a new version.',
        'verification_unavailable' => 'Verification could not finish. Retry the pending check. If the upload never completed, upload a new version.',
        'rejected' => 'File rejected. Check its format and size and upload a corrected new version.',
        'invalid_operation' => 'Change refused. Check the fields and current state. Publishing requires an available file.',
        'unavailable' => 'Request unconfirmed. Reload before retrying and check the API or upload configuration.',
    ];
    echo '<div class="wrap"><h1>Kura publications</h1>';
    $notice = sanitize_key(wp_unslash($_GET['result'] ?? ''));
    if (isset($messages[$notice])) echo '<div class="notice notice-' . ($notice === 'saved' ? 'success' : 'error') . '"><p>' . esc_html($messages[$notice]) . '</p></div>';
    if ($id) echo '<p><a href="' . esc_url(catalogue_url()) . '">All publications</a></p>';
    if (isset($data['error'])) {
        echo '<p>Cannot load the catalogue. Check the publication service and staff configuration.</p>';
    } elseif (!$id) {
        echo '<ul>';
        foreach ($data['publications'] as $pub) {
            echo '<li><a href="' . esc_url(catalogue_url($pub['id'])) . '">' . esc_html($pub['title']) . '</a> — ' . esc_html($pub['status']) . '</li>';
        }
        echo '</ul><h2>New draft</h2>';
        publication_form('', 'create', 'Create draft');
    } else {
        echo '<h2>' . esc_html($data['title'] . ' — ' . $data['status']) . '</h2>';
        publication_form($id, 'edit', 'Save metadata', '', $data);
        $action = ['draft' => 'publish', 'published' => 'archive', 'archived' => 'republish'][$data['status']];
        publication_form($id, $action, ucfirst($action));
        echo '<h2>Publication scopes</h2>';
        publication_form($id, 'scope', 'Add scope');
        foreach ($data['scopes'] as $scope) {
            echo '<h3>' . esc_html($scope['key'] . ' — ' . strtoupper($scope['format'])) . '</h3>';
            publication_form($id, 'upload', 'Upload and verify', $scope['id']);
            $current = in_array('available', array_column($scope['files'], 'status'), true);
            foreach ($scope['files'] as $file) {
                echo '<p>' . esc_html('Version ' . $file['version'] . ' — ' . $file['status'] . ' — ' . size_format($file['size_bytes'])) . '</p>';
                if ($file['status'] === 'pending') publication_form($id, 'check', 'Retry verification', $file['id']);
                if ($file['status'] === 'verified') publication_form($id, $current ? 'replace' : 'release',
                    $current ? 'Replace available file' : 'Release file', $file['id']);
            }
        }
    }
    echo '</div>';
}
