<?php
/**
 * Plugin Name: Lab REST - users
 * Description: GET /?rest_route=/lab/v1/users  (header X-Lab-Token) -> registered users, for n8n.
 */
if (!defined('ABSPATH')) {
    exit;
}

add_action('rest_api_init', function () {
    register_rest_route('lab/v1', '/users', [
        'methods'             => 'GET',
        'permission_callback' => function (WP_REST_Request $request) {
            $expected = getenv('WP_LAB_TOKEN');
            $given    = (string) $request->get_header('X-Lab-Token');
            return $expected && $given !== '' && hash_equals($expected, $given);
        },
        'callback'            => function () {
            $users = get_users([
                'number'  => 1000,
                'orderby' => 'registered',
                'order'   => 'DESC',
            ]);
            $out = array_map(function ($u) {
                return [
                    'id'         => (int) $u->ID,
                    'username'   => $u->user_login,
                    'email'      => $u->user_email,
                    // user_registered is stored in UTC
                    'registered' => gmdate('c', strtotime($u->user_registered . ' UTC')),
                    'roles'      => array_values($u->roles),
                ];
            }, $users);
            return ['count' => count($out), 'users' => $out];
        },
    ]);
});
