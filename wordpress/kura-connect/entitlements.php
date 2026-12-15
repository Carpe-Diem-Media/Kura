<?php
namespace Kura\Connect;

defined('ABSPATH') || exit;

const ENTITLEMENT_CAP = 'kura_manage_entitlements';

if (wp_get_environment_type() === 'production') return;

add_action('admin_menu', static function () {
    add_submenu_page('woocommerce', 'Kura entitlements', 'Kura entitlements', ENTITLEMENT_CAP,
        'kura-entitlements', __NAMESPACE__ . '\\entitlement_page');
});

function entitlement_submit(): array {
    if (!current_user_can(ENTITLEMENT_CAP)) wp_die('Entitlement permission required.');
    $post = wp_unslash($_POST);
    $command = $post['command'] ?? '';
    if ($command === 'lookup') {
        check_admin_referer('kura_lookup');
        $identity = trim($post['identity'] ?? '');
    } else {
        if (!in_array($command, ['grant', 'revoke'], true)) wp_die('Unknown entitlement command.');
        $identity = $post['reader'] ?? '';
        $operation = $post['operation'] ?? '';
        $target = $post['target'] ?? '';
        check_admin_referer("kura_$command:$identity:$operation:" . ($command === 'revoke' ? $target : ''));
        $reason = sanitize_text_field($post['reason'] ?? '');
        if ($reason === '' || strlen($reason) > 500) wp_die('Enter a reason of up to 500 bytes.');
        $result = library_request('Entitlement', $command,
            ['reader' => $identity, 'operation' => $operation, 'target' => $target], $reason);
        if (isset($result['error'])) return $result;
    }
    return library_request('Entitlement', 'lookup', ['identity' => $identity], '');
}

function entitlement_form(string $reader, string $command, string $grant = '', array $scopes = []): void {
    $operation = wp_generate_uuid4();
    echo '<form method="post">';
    wp_nonce_field("kura_$command:$reader:$operation:$grant");
    foreach (compact('reader', 'command', 'operation') as $name => $value) {
        echo '<input type="hidden" name="' . esc_attr($name) . '" value="' . esc_attr($value) . '">';
    }
    if ($command === 'grant') {
        echo '<label>Published scope <select name="target" required><option value="">Select a scope</option>';
        foreach ($scopes as $scope) {
            echo '<option value="' . esc_attr($scope['id']) . '">' . esc_html(scope_label($scope)) . '</option>';
        }
        echo '</select></label> ';
    } else {
        echo '<input type="hidden" name="target" value="' . esc_attr($grant) . '">';
    }
    echo '<label>Reason <input name="reason" required maxlength="500"></label> ';
    submit_button($command === 'grant' ? 'Grant access' : 'Revoke this grant', 'secondary', 'submit', false);
    echo '</form>';
}

function scope_label(array $scope): string {
    return $scope['title'] . ' (' . strtoupper($scope['format']) . ', ' . $scope['key'] . ')';
}

function entitlement_page(): void {
    if (!current_user_can(ENTITLEMENT_CAP)) wp_die('Entitlement permission required.');
    $data = $_SERVER['REQUEST_METHOD'] === 'POST' ? entitlement_submit() : null;
    echo '<div class="wrap"><h1>Kura entitlements</h1><form method="post">';
    wp_nonce_field('kura_lookup');
    echo '<input type="hidden" name="command" value="lookup"><label>Verified login email or reader UUID
        <input class="regular-text" name="identity" required></label> ';
    submit_button('Find reader', 'primary', 'submit', false);
    echo '</form>';
    if (isset($data['error'])) {
        echo $data['error'] === 'not_found' ? '<p>No matching reader.</p>' :
            '<p>Could not confirm the result. Check the reader before trying again.</p>';
    } elseif ($data) {
        $store = $data['store_id'] ? '#' . $data['store_id'] . ($data['email'] ? ' claimed' : ' unclaimed')
            . ($data['store_disabled'] ? ' (restricted)' : '') : 'None';
        echo '<h2>Reader ' . esc_html($data['id']) . '</h2><p>Verified login email: ' . esc_html($data['email'] ?? 'None')
            . '<br>Account: ' . esc_html($data['status']) . '<br>Store association: ' . esc_html($store) . '</p>';
        if ($data['status'] === 'active' && $data['scopes']) entitlement_form($data['id'], 'grant', '', $data['scopes']);
        echo '<h2>Individual grants</h2>';
        if (!$data['grants']) echo '<p>No grants.</p>';
        foreach ($data['grants'] as $grant) {
            echo '<h3>' . esc_html(scope_label($grant['scope'])) . '</h3><p>Effective scope access: '
                . ($grant['effective'] ? 'Yes' : 'No') . '<br>Grant ' . esc_html($grant['id']) . ' &middot; '
                . esc_html($grant['source_kind'] . ' / ' . $grant['status']) . ($grant['operator_block'] ? ' (operator block)' : '')
                . '<br>Granted: ' . esc_html($grant['granted_at']) . '<br>Revoked: ' . esc_html($grant['revoked_at'] ?? 'Never') . '</p>';
            echo '<details><summary>Recent changes (up to 10)</summary><ul>';
            foreach ($grant['history'] as $change) {
                echo '<li>' . esc_html(implode(' | ', [$change['inserted_at'], $change['kind'], $change['actor_ref'], $change['reason']])) . '</li>';
            }
            echo '</ul></details>';
            if ($grant['status'] === 'active') entitlement_form($data['id'], 'revoke', $grant['id']);
        }
    }
    echo '</div>';
}
