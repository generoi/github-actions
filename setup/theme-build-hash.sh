#!/usr/bin/env bash
# Compute an exact SHA-256 content hash of every frontend build input for a
# list of compiled output directories (THEME_BUILD_PATHS).
#
# Must run on the bare git checkout BEFORE any caches are restored or packages
# installed, so untracked directories (vendor/, node_modules/, build/) can never
# influence the key.
#
# Inputs (environment):
#   THEME_BUILD_PATHS         Newline-separated list of relative output dirs
#                             (e.g. "web/app/themes/wp-gds-theme/build")
#   THEME_BUILD_EXTRA_INPUTS  Optional newline-separated list of extra files or
#                             directories to hash (e.g. "composer.lock")
#   NODE_PACKAGE_MANAGER      Optional ("pnpm" or "npm"; auto-detected if unset)
#
# Output (stdout):
#   64-character lowercase SHA-256 hex digest.

set -euo pipefail

if command -v sha256sum >/dev/null 2>&1; then
  sha256_file() { sha256sum -- "$1" | awk '{print $1}'; }
  sha256_stdin() { sha256sum | awk '{print $1}'; }
elif command -v shasum >/dev/null 2>&1; then
  sha256_file() { shasum -a 256 -- "$1" | awk '{print $1}'; }
  sha256_stdin() { shasum -a 256 | awk '{print $1}'; }
else
  echo "::error::Neither sha256sum nor shasum is available" >&2
  exit 1
fi

normalize_path() {
  local raw="$1"
  local label="$2"
  local trimmed
  trimmed=$(printf '%s' "$raw" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  [ -z "$trimmed" ] && return 1

  case "$trimmed" in
    /*|\\*)
      echo "::error::${label} must be a relative path, got: ${raw}" >&2
      exit 1
      ;;
  esac

  local normalized
  normalized=$(printf '%s' "$trimmed" | sed 's|\\|/|g; s|^\(\./\)*||; s|/*$||')
  if [ -z "$normalized" ] || [ "$normalized" = "." ]; then
    echo "::error::${label} entry must not be empty or '.', got: ${raw}" >&2
    exit 1
  fi

  case "/${normalized}/" in
    */../*|*//*)
      echo "::error::${label} contains an invalid path segment: ${raw}" >&2
      exit 1
      ;;
  esac

  printf '%s' "$normalized"
}

if [ -z "${THEME_BUILD_PATHS:-}" ]; then
  echo "::error::THEME_BUILD_PATHS is empty" >&2
  exit 1
fi

pm="${NODE_PACKAGE_MANAGER:-}"
if [ -z "$pm" ]; then
  if [ -f pnpm-lock.yaml ]; then
    pm="pnpm"
  else
    pm="npm"
  fi
fi

build_paths=()
while IFS= read -r line || [ -n "$line" ]; do
  if p=$(normalize_path "$line" "theme_build_paths"); then
    build_paths+=("$p")
  fi
done <<< "$THEME_BUILD_PATHS"

if [ "${#build_paths[@]}" -eq 0 ]; then
  echo "::error::THEME_BUILD_PATHS contained no valid paths" >&2
  exit 1
fi

extra_inputs=()
if [ -n "${THEME_BUILD_EXTRA_INPUTS:-}" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    if p=$(normalize_path "$line" "theme_build_extra_inputs"); then
      extra_inputs+=("$p")
    fi
  done <<< "$THEME_BUILD_EXTRA_INPUTS"
fi

# Collect every candidate input file (NUL-delimited) into a temp file so we can
# sort and deduplicate cleanly without word-splitting or glob issues.
raw_list=$(mktemp)
sorted_list=$(mktemp)
cleanup() { rm -f "$raw_list" "$sorted_list"; }
trap cleanup EXIT

# 1. Root-level Node, lockfile, workspace, and shared bundler configs.
while IFS= read -r -d '' f; do
  case "$f" in
    */*) continue ;;
    .nvmrc|.node-version|.npmrc|.browserslistrc|\
    package.json|package-lock.json|pnpm-lock.yaml|pnpm-workspace.yaml|yarn.lock|\
    webpack.*|vite.config.*|bud.config.*|postcss.config.*|tailwind.config.*|\
    tsconfig.json|tsconfig.*.json|jsconfig.json|babel.config.*|.babelrc|.babelrc.*)
      printf '%s\0' "$f" >> "$raw_list"
      ;;
  esac
done < <(git ls-files -z)

# 2. Every git-tracked file under each output path's package directory
#    (excluding only the output dir itself, node_modules/, vendor/, storage/,
#    and theme-level composer.json / composer.lock). Hashing the entire package
#    tree ensures JS/TS/JSX/Vue/SCSS/CSS/SVG/fonts/images/block.json/theme.json
#    and Blade/PHP files (for Tailwind content scanning) can never be missed.
for out_path in "${build_paths[@]}"; do
  pkg_dir=$(dirname "$out_path")
  if [ "$pkg_dir" = "." ]; then
    for candidate in resources src assets; do
      if [ -d "$candidate" ]; then
        git ls-files -z -- "$candidate" >> "$raw_list"
      fi
    done
    continue
  fi

  while IFS= read -r -d '' f; do
    case "$f" in
      "${out_path}"|"${out_path}/"*|\
      "${pkg_dir}/node_modules/"*|\
      "${pkg_dir}/vendor/"*|\
      "${pkg_dir}/storage/"*|\
      "${pkg_dir}/composer.json"|"${pkg_dir}/composer.lock")
        continue
        ;;
      *)
        printf '%s\0' "$f" >> "$raw_list"
        ;;
    esac
  done < <(git ls-files -z -- "$pkg_dir")
done

# 3. Any explicit extra input files or directories (e.g. composer.lock or a
#    shared plugin directory imported by a custom webpack config).
for extra in "${extra_inputs[@]+"${extra_inputs[@]}"}"; do
  matched=0
  while IFS= read -r -d '' f; do
    matched=1
    printf '%s\0' "$f" >> "$raw_list"
  done < <(git ls-files -z -- "$extra")

  if [ "$matched" -eq 0 ] && { [ -f "$extra" ] || [ -L "$extra" ]; }; then
    printf '%s\0' "$extra" >> "$raw_list"
  fi
done

LC_ALL=C sort -zu "$raw_list" > "$sorted_list"

{
  printf 'theme-build-v1\n'
  printf 'pm=%s\n' "$pm"
  printf '%s\n' "${build_paths[@]}" | LC_ALL=C sort -u | sed 's/^/out=/'

  while IFS= read -r -d '' f; do
    if [ -L "$f" ]; then
      printf 'L %s -> %s\n' "$f" "$(readlink "$f")"
    elif [ -f "$f" ]; then
      printf 'F %s  %s\n' "$(sha256_file "$f")" "$f"
    fi
  done < "$sorted_list"
} | sha256_stdin
