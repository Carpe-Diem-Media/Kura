<?php
namespace Kura\Connect;

defined('ABSPATH') || exit;

const DELIVERY = '_kura_delivery';
const DELIVERY_ERROR = 'Kura requires a virtual product with Downloadable off and no WooCommerce files. Use a separate product for ordinary downloads.';

function delivery_ids($item): array {
    return $item->is_type('variation') ? [$item->get_parent_id(), $item->get_id()] : [$item->get_id(), 0];
}

function compatible_delivery($item): bool {
    return $item->get_virtual('edit') && !$item->get_downloadable('edit') && !$item->get_downloads('edit');
}

function kura_enabled($item): bool {
    return $item->get_meta(DELIVERY, true, 'edit') === 'yes';
}

function delivery_fields($item): void {
    if (!$item || !defined('KURA_SITE') || !current_user_can(MAP_CAP)) return;
    [$product, $variation] = delivery_ids($item);
    $local = local_offer($product, $variation);
    $enabled = kura_enabled($item);
    $name = 'kura_delivery[' . $item->get_id() . ']';
    echo $variation ? '<div class="form-row form-row-full">' : '<div class="options_group show_if_simple">';
    printf('<input type="hidden" name="%1$s" value="no"><label><input type="checkbox" name="%1$s" value="yes" %2$s> Deliver through Kura</label>',
        esc_attr($name), checked($enabled, true, false));
    if ($enabled || $local !== null) {
        if (!$enabled || !compatible_delivery($item)) {
            echo '<p role="alert">Enable delivery. ' . esc_html(DELIVERY_ERROR) . '</p>';
        }
        $status = match (true) {
            $local === null => 'Missing mapping',
            empty($local['revision']) => 'Unconfirmed mapping',
            !$local['scope_ids'] => 'Withdrawn',
            default => 'Approved checkout revision ' . $local['revision'],
        };
        echo '<p>' . esc_html($status) . '</p>';
        if (!empty($local['scope_ids'])) {
            $data = staff_request('inspect', ['wp_product_id' => $product, 'wp_variation_id' => $variation]);
            $options = array_column($data['options'] ?? [], null, 'id');
            foreach ($local['scope_ids'] as $id) {
                $scope = $options[$id] ?? null;
                echo '<p>' . esc_html($scope ? $scope['title'] . ' / ' . $scope['key'] . ' (' . $scope['format'] . ')' : 'Scope ' . $id) . '</p>';
            }
        }
    }
    printf('<a href="%s">Manage Kura scopes</a></div>', esc_url(admin_url("admin.php?page=kura-scopes&product=$product&variation=$variation")));
}

add_action('woocommerce_product_options_general_product_data', static function () {
    global $product_object;
    if ($product_object && $product_object->is_type('simple')) delivery_fields($product_object);
});
add_action('woocommerce_product_after_variable_attributes', static function ($loop, $data, $variation) {
    delivery_fields(wc_get_product($variation->ID));
}, 10, 3);

function save_delivery($item): void {
    if (!defined('KURA_SITE') || !$item->is_type(['simple', 'variation'])) return;
    $old = wc_get_product($item->get_id());
    if (!$old) return;
    $choice = $_POST['kura_delivery'][$item->get_id()] ?? null;
    $local = local_offer(...delivery_ids($item));
    $enabled = kura_enabled($old);
    // WooCommerce has already checked the edit nonce and product permissions.
    if (current_user_can(MAP_CAP) && in_array($choice, ['yes', 'no'], true)) {
        if ($choice === 'no' && $enabled && $local !== null) {
            \WC_Admin_Meta_Boxes::add_error('Withdraw the mapping in Kura scopes. Keep this offer reserved for Kura.');
        } else {
            $enabled = $choice === 'yes';
        }
    }
    if (($enabled || $local !== null) && (!compatible_delivery($item) || $old->get_downloads('edit'))) {
        \WC_Admin_Meta_Boxes::add_error(DELIVERY_ERROR);
        $item->set_virtual($old->get_virtual('edit'));
        $item->set_downloadable($old->get_downloadable('edit'));
        $item->set_downloads($old->get_downloads('edit'));
        return;
    }
    if ($enabled) $item->update_meta_data(DELIVERY, 'yes');
    elseif (kura_enabled($old)) $item->delete_meta_data(DELIVERY);
}
add_action('woocommerce_admin_process_product_object', __NAMESPACE__ . '\\save_delivery');
add_action('woocommerce_admin_process_variation_object', __NAMESPACE__ . '\\save_delivery');

// Bulk edits and imports can save products without invoking either editor hook.
add_action('woocommerce_before_product_object_save', static function ($item) {
    if (!defined('KURA_SITE') || !$item->get_id() || !$item->is_type(['simple', 'variation'])
        || compatible_delivery($item) || !array_intersect(['virtual', 'downloadable', 'downloads'], array_keys($item->get_changes()))) return;
    if (kura_enabled($item) || local_offer(...delivery_ids($item)) !== null) {
        throw new \WC_Data_Exception('kura_delivery_conflict', DELIVERY_ERROR);
    }
});

function approved_delivery($item, ?array $offer): bool {
    return kura_enabled($item) && compatible_delivery($item) && !empty($offer['scope_ids']) && $offer['revision'] > 0;
}

add_filter('woocommerce_is_purchasable', static function ($allowed, $item) {
    if (!$allowed || !defined('KURA_SITE') || !$item->is_type(['simple', 'variation'])) return $allowed;
    $ids = delivery_ids($item);
    $offer = local_offer(...$ids);
    if ($offer === null && !kura_enabled($item)) return $allowed;
    return approved_delivery($item, $offer) && exact_offer(...$ids);
}, 10, 2);
