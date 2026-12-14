#!/usr/bin/env bash
set -euo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/theme-build-hash.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cd "$tmp"
git init -q
git config user.email "test@example.test"
git config user.name "Test"

# Scaffold a realistic multi-workspace Bedrock/Sage repo (like herrfors/solarplexius/generogrowth)
mkdir -p \
  web/app/themes/gds/resources/scripts \
  web/app/themes/gds/resources/views \
  web/app/themes/gds/storage/framework \
  web/app/themes/herrforsnat/resources/styles \
  web/app/plugins/wp-teliatunnus/resources/blocks \
  web/app/plugins/unrelated-plugin \
  .github/workflows

echo "22" > .nvmrc
echo '{"private":true}' > package.json
echo "lockfileVersion: '9.0'" > pnpm-lock.yaml
echo "packages: [web/app/themes/gds, web/app/themes/herrforsnat, web/app/plugins/wp-teliatunnus]" > pnpm-workspace.yaml
echo "export function discoverBlocks() {}" > webpack.shared.mjs
echo '{"require":{}}' > composer.json
echo '{"content-hash":"abc"}' > composer.lock
echo "<?php // deploy" > deploy.php
echo "name: CI" > .github/workflows/test.yml

echo "console.log('gds');" > web/app/themes/gds/resources/scripts/app.js
echo "<div>hello</div>" > web/app/themes/gds/resources/views/index.blade.php
echo '{"version":3}' > web/app/themes/gds/theme.json
echo "export default {};" > web/app/themes/gds/webpack.config.js
echo '{"name":"gds"}' > web/app/themes/gds/package.json
echo '{"content-hash":"theme-php-1"}' > web/app/themes/gds/composer.lock
ln -s app.js web/app/themes/gds/resources/scripts/alias.js

echo "body { color: red; }" > web/app/themes/herrforsnat/resources/styles/app.scss
echo '{"name":"block"}' > web/app/plugins/wp-teliatunnus/resources/blocks/block.json
echo "<?php // unrelated third-party plugin" > web/app/plugins/unrelated-plugin/plugin.php

git add -A
git commit -q -m "initial"

PATHS=$'web/app/themes/gds/build\nweb/app/themes/herrforsnat/build\nweb/app/plugins/wp-teliatunnus/build'

assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [ "$expected" != "$actual" ]; then
    echo "FAIL ($label): expected '$expected', got '$actual'" >&2
    exit 1
  fi
  echo "PASS: $label"
}

assert_ne() {
  local label="$1" a="$2" b="$3"
  if [ "$a" = "$b" ]; then
    echo "FAIL ($label): expected hashes to differ, both were '$a'" >&2
    exit 1
  fi
  echo "PASS: $label"
}

hash_now() {
  THEME_BUILD_PATHS="$PATHS" THEME_BUILD_EXTRA_INPUTS="${EXTRA:-}" bash "$SCRIPT"
}

base=$(hash_now)
assert_eq "64-char sha256" "64" "${#base}"
assert_eq "deterministic repeat" "$base" "$(hash_now)"

# 1. PHP-only / Composer / workflow / unrelated plugin edits MUST NOT bust cache
echo '{"content-hash":"xyz"}' > composer.lock
echo "<?php // updated deploy" > deploy.php
echo "<?php // updated plugin" > web/app/plugins/unrelated-plugin/plugin.php
echo '{"content-hash":"theme-php-2"}' > web/app/themes/gds/composer.lock
assert_eq "composer/deploy/unrelated-plugin/theme-composer-lock do not bust cache" "$base" "$(hash_now)"

# 2. Untracked vendor/, node_modules/, build/ MUST NOT affect hash
mkdir -p vendor/foo node_modules/bar web/app/themes/gds/build
echo "x" > vendor/foo/package-lock.json
echo "x" > node_modules/bar/index.js
echo "x" > web/app/themes/gds/build/app.js
assert_eq "untracked vendor/node_modules/build do not affect hash" "$base" "$(hash_now)"

# 3. Theme JS change MUST bust cache
echo "console.log('gds-v2');" > web/app/themes/gds/resources/scripts/app.js
h_js=$(hash_now)
assert_ne "theme JS change busts cache" "$base" "$h_js"
git checkout -q -- web/app/themes/gds/resources/scripts/app.js

# 4. Theme Blade template change (Tailwind safety) MUST bust cache
echo "<div class='p-4'>hello</div>" > web/app/themes/gds/resources/views/index.blade.php
assert_ne "theme Blade change busts cache" "$base" "$(hash_now)"
git checkout -q -- web/app/themes/gds/resources/views/index.blade.php

# 5. theme.json change MUST bust cache
echo '{"version":3,"settings":{}}' > web/app/themes/gds/theme.json
assert_ne "theme.json change busts cache" "$base" "$(hash_now)"
git checkout -q -- web/app/themes/gds/theme.json

# 6. Secondary workspace package change (herrforsnat & wp-teliatunnus) MUST bust cache
echo "body { color: blue; }" > web/app/themes/herrforsnat/resources/styles/app.scss
assert_ne "second theme change busts cache" "$base" "$(hash_now)"
git checkout -q -- web/app/themes/herrforsnat/resources/styles/app.scss

echo '{"name":"block-v2"}' > web/app/plugins/wp-teliatunnus/resources/blocks/block.json
assert_ne "workspace plugin block.json change busts cache" "$base" "$(hash_now)"
git checkout -q -- web/app/plugins/wp-teliatunnus/resources/blocks/block.json

# 7. Root webpack.shared.mjs / pnpm-lock.yaml / .nvmrc changes MUST bust cache
echo "export function discoverBlocks() { return 1; }" > webpack.shared.mjs
assert_ne "root webpack.shared.mjs change busts cache" "$base" "$(hash_now)"
git checkout -q -- webpack.shared.mjs

echo "lockfileVersion: '9.1'" > pnpm-lock.yaml
assert_ne "root pnpm-lock.yaml change busts cache" "$base" "$(hash_now)"
git checkout -q -- pnpm-lock.yaml

echo "24" > .nvmrc
assert_ne "root .nvmrc change busts cache" "$base" "$(hash_now)"
git checkout -q -- .nvmrc

# 8. Symlink target change MUST bust cache
ln -sf other.js web/app/themes/gds/resources/scripts/alias.js
assert_ne "symlink target change busts cache" "$base" "$(hash_now)"
git checkout -q -- web/app/themes/gds/resources/scripts/alias.js

# 9. File rename MUST bust cache
git mv web/app/themes/gds/resources/scripts/app.js web/app/themes/gds/resources/scripts/main.js
assert_ne "file rename busts cache" "$base" "$(hash_now)"
git mv web/app/themes/gds/resources/scripts/main.js web/app/themes/gds/resources/scripts/app.js

# 10. Changing THEME_BUILD_PATHS MUST bust cache
h_subset=$(THEME_BUILD_PATHS="web/app/themes/gds/build" bash "$SCRIPT")
assert_ne "changing THEME_BUILD_PATHS busts cache" "$base" "$h_subset"

# 11. THEME_BUILD_EXTRA_INPUTS includes extra files (e.g. composer.lock)
h_extra1=$(EXTRA="composer.lock" hash_now)
echo '{"content-hash":"extra-change"}' > composer.lock
h_extra2=$(EXTRA="composer.lock" hash_now)
assert_ne "THEME_BUILD_EXTRA_INPUTS change busts cache" "$h_extra1" "$h_extra2"

# 12. Reject unsafe paths
for bad in "/etc/passwd" "../escape" "web/../etc" "."; do
  if THEME_BUILD_PATHS="$bad" bash "$SCRIPT" >/dev/null 2>&1; then
    echo "FAIL: unsafe path '$bad' was accepted!" >&2
    exit 1
  fi
done
echo "PASS: unsafe paths rejected"

echo "ALL TESTS PASSED"
