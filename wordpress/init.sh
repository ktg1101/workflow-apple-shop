#!/bin/sh
# One-shot WordPress bootstrap (runs in the wp-init container as www-data).
# Idempotent: safe to run on every `docker compose up`.
set -eu

WP="wp --path=/var/www/html"

echo "[wp-init] waiting for wp-config.php (created by the wordpress container)..."
i=0
until [ -f /var/www/html/wp-config.php ]; do
  i=$((i + 1)); [ "$i" -gt 90 ] && { echo "[wp-init] timeout waiting for wp-config.php"; exit 1; }
  sleep 2
done

echo "[wp-init] waiting for the database..."
i=0
until $WP db check >/dev/null 2>&1; do
  i=$((i + 1)); [ "$i" -gt 60 ] && { echo "[wp-init] database not reachable"; exit 1; }
  sleep 2
done

if ! $WP core is-installed >/dev/null 2>&1; then
  echo "[wp-init] installing WordPress at ${WP_PUBLIC_URL}"
  $WP core install \
    --url="${WP_PUBLIC_URL}" \
    --title="User Lab" \
    --admin_user="${WP_ADMIN_USER}" \
    --admin_password="${WP_ADMIN_PASSWORD}" \
    --admin_email="${WP_ADMIN_EMAIL}" \
    --skip-email
else
  echo "[wp-init] WordPress already installed"
fi

# Anyone can register as a subscriber (the Playwright users sign up this way).
$WP option update users_can_register 1
$WP option update default_role subscriber
# Keep the lab site out of search engines.
$WP option update blog_public 0

# Sample posts, so the home page has links to browse and pages long enough to scroll
# (needed for click / scroll-depth heatmaps). No internet access required.
COUNT="$($WP post list --post_type=post --post_status=publish --format=count)"
if [ "$COUNT" -lt 10 ]; then
  echo "[wp-init] creating sample posts"
  PARA="Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua. Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat."
  BODY=""
  n=0
  while [ "$n" -lt 12 ]; do BODY="${BODY}<p>${PARA}</p>"; n=$((n + 1)); done
  p=1
  while [ "$p" -le 12 ]; do
    $WP post create --post_status=publish --post_title="Sample post ${p}" --post_content="${BODY}" --porcelain >/dev/null
    p=$((p + 1))
  done
fi

echo "[wp-init] done"
