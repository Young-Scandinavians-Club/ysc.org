#!/usr/bin/env bash
# Pre-install Tailwind and esbuild CLIs into _build with OpenSSL (curl/npm).
#
# The Mix wrappers tailwind 0.5.2 and esbuild 0.10.1 download those binaries
# with Erlang httpc and hardcode TLS `depth: 2`. GitHub and npm currently
# serve Let's Encrypt Generation Y chains deeper than 2, so `mix assets.deploy`
# fails in Alpine Docker with:
#   {:bad_cert, :max_path_length_reached}
# Sandbox builds on main 6da17e8a (run 52219580563 / jobs 161489582470 and
# 161489582330) hit this while downloading tailwindcss-linux-x64-musl.
#
# `mix tailwind PROFILE` / `mix esbuild PROFILE` skip the download when the
# binary already exists at the Mix wrapper's default `_build` path. We do
# not set `config :tailwind, :path` or `config :esbuild, :path`.
#
# Canonical copy lives in etc/scripts/install_asset_clis.sh.
# query_console/install_asset_clis.sh must stay byte-identical because the
# query_console Docker context is query_console/ only.
#
# Usage:
#   ./etc/scripts/install_asset_clis.sh --tailwind 4.3.3 --esbuild 0.17.11
#   ./etc/scripts/install_asset_clis.sh --tailwind 4.1.7 --esbuild 0.25.4 --print-plan
#   ./etc/scripts/install_asset_clis.sh --self-test
set -euo pipefail

DEST_DIR="_build"
TAILWIND_VERSION=""
ESBUILD_VERSION=""
PRINT_PLAN=0

uname_m() {
  if [ -n "${INSTALL_ASSET_CLIS_UNAME_M:-}" ]; then
    printf '%s\n' "${INSTALL_ASSET_CLIS_UNAME_M}"
    return
  fi
  uname -m
}

is_alpine() {
  if [ "${INSTALL_ASSET_CLIS_ALPINE:-}" = "1" ]; then
    return 0
  fi
  if [ -n "${INSTALL_ASSET_CLIS_ALPINE:-}" ]; then
    return 1
  fi
  [ -f /etc/alpine-release ]
}

cpu_arch() {
  case "$(uname_m)" in
    x86_64 | amd64) printf 'x64\n' ;;
    aarch64 | arm64) printf 'arm64\n' ;;
    *)
      echo "install_asset_clis.sh: unsupported architecture: $(uname_m)" >&2
      return 1
      ;;
  esac
}

tailwind_target() {
  local arch
  arch="$(cpu_arch)"
  if is_alpine; then
    printf 'linux-%s-musl\n' "${arch}"
  else
    printf 'linux-%s\n' "${arch}"
  fi
}

esbuild_target() {
  local arch
  arch="$(cpu_arch)"
  printf 'linux-%s\n' "${arch}"
}

tailwind_url() {
  local version="$1"
  printf 'https://github.com/tailwindlabs/tailwindcss/releases/download/v%s/tailwindcss-%s\n' \
    "${version}" "$(tailwind_target)"
}

tailwind_dest() {
  local version="$1"
  printf '%s/tailwind-%s-%s\n' "${DEST_DIR}" "$(tailwind_target)" "${version}"
}

esbuild_pkg() {
  local version="$1"
  printf '@esbuild/%s@%s\n' "$(esbuild_target)" "${version}"
}

esbuild_dest() {
  printf '%s/esbuild-%s\n' "${DEST_DIR}" "$(esbuild_target)"
}

usage() {
  echo "Usage: $0 --tailwind VERSION --esbuild VERSION [--dest-dir DIR] [--print-plan]" >&2
  echo "       $0 --self-test" >&2
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "${1}" in
      --tailwind)
        TAILWIND_VERSION="${2:-}"
        shift 2
        ;;
      --esbuild)
        ESBUILD_VERSION="${2:-}"
        shift 2
        ;;
      --dest-dir)
        DEST_DIR="${2:-}"
        shift 2
        ;;
      --print-plan)
        PRINT_PLAN=1
        shift
        ;;
      -h | --help)
        usage
        return 2
        ;;
      *)
        echo "install_asset_clis.sh: unknown argument: ${1}" >&2
        usage
        return 1
        ;;
    esac
  done

  if [ -z "${TAILWIND_VERSION}" ] || [ -z "${ESBUILD_VERSION}" ]; then
    echo "install_asset_clis.sh: --tailwind and --esbuild are required" >&2
    usage
    return 1
  fi
  if [ -z "${DEST_DIR}" ]; then
    echo "install_asset_clis.sh: --dest-dir must not be empty" >&2
    return 1
  fi
}

print_plan() {
  printf 'tailwind_url=%s\n' "$(tailwind_url "${TAILWIND_VERSION}")"
  printf 'tailwind_dest=%s\n' "$(tailwind_dest "${TAILWIND_VERSION}")"
  printf 'esbuild_pkg=%s\n' "$(esbuild_pkg "${ESBUILD_VERSION}")"
  printf 'esbuild_dest=%s\n' "$(esbuild_dest)"
}

run_curl() {
  local dest="$1"
  local url="$2"
  if declare -F install_asset_clis_curl >/dev/null 2>&1; then
    install_asset_clis_curl "${dest}" "${url}"
    return
  fi
  curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors -o "${dest}" "${url}"
}

run_npm_pack() {
  local pkg="$1"
  local workdir="$2"
  if declare -F install_asset_clis_npm_pack >/dev/null 2>&1; then
    install_asset_clis_npm_pack "${pkg}" "${workdir}"
    return
  fi
  (cd "${workdir}" && npm pack "${pkg}")
}

install_tailwind() {
  local dest url
  dest="$(tailwind_dest "${TAILWIND_VERSION}")"
  url="$(tailwind_url "${TAILWIND_VERSION}")"
  echo "install_asset_clis.sh: downloading ${url} -> ${dest}"
  run_curl "${dest}" "${url}"
  chmod +x "${dest}"
}

install_esbuild() {
  local dest pkg workdir tarball
  dest="$(esbuild_dest)"
  pkg="$(esbuild_pkg "${ESBUILD_VERSION}")"
  workdir="$(mktemp -d)"
  echo "install_asset_clis.sh: packing ${pkg} -> ${dest}"
  run_npm_pack "${pkg}" "${workdir}"
  tarball=""
  for candidate in "${workdir}"/*.tgz; do
    if [ -f "${candidate}" ]; then
      tarball="${candidate}"
      break
    fi
  done
  if [ -z "${tarball}" ]; then
    echo "install_asset_clis.sh: npm pack did not produce a tarball in ${workdir}" >&2
    rm -rf "${workdir}"
    return 1
  fi
  tar -xzf "${tarball}" -C "${workdir}"
  if [ ! -f "${workdir}/package/bin/esbuild" ]; then
    echo "install_asset_clis.sh: packed ${pkg} is missing package/bin/esbuild" >&2
    rm -rf "${workdir}"
    return 1
  fi
  cp "${workdir}/package/bin/esbuild" "${dest}"
  chmod +x "${dest}"
  rm -rf "${workdir}"
}

install_clis() {
  mkdir -p "${DEST_DIR}"
  install_tailwind
  install_esbuild
}

self_test() {
  local tmp out dest_dir

  if out="$(parse_args 2>&1)"; then
    echo "install_asset_clis.sh: expected missing --tailwind/--esbuild to fail" >&2
    return 1
  fi
  if [[ "${out}" != *"--tailwind and --esbuild are required"* ]]; then
    echo "install_asset_clis.sh: unexpected missing-arg error: ${out}" >&2
    return 1
  fi

  if out="$(parse_args --tailwind 4.3.3 2>&1)"; then
    echo "install_asset_clis.sh: expected missing --esbuild to fail" >&2
    return 1
  fi

  parse_args --tailwind 4.3.3 --esbuild 0.17.11 --dest-dir /tmp/asset-clis-plan
  INSTALL_ASSET_CLIS_UNAME_M=x86_64
  INSTALL_ASSET_CLIS_ALPINE=1
  export INSTALL_ASSET_CLIS_UNAME_M INSTALL_ASSET_CLIS_ALPINE
  out="$(print_plan)"
  if [[ "${out}" != *"tailwind_url=https://github.com/tailwindlabs/tailwindcss/releases/download/v4.3.3/tailwindcss-linux-x64-musl"* ]] ||
    [[ "${out}" != *"tailwind_dest=/tmp/asset-clis-plan/tailwind-linux-x64-musl-4.3.3"* ]] ||
    [[ "${out}" != *"esbuild_pkg=@esbuild/linux-x64@0.17.11"* ]] ||
    [[ "${out}" != *"esbuild_dest=/tmp/asset-clis-plan/esbuild-linux-x64"* ]]; then
    echo "install_asset_clis.sh: unexpected alpine/x86_64 plan: ${out}" >&2
    return 1
  fi

  INSTALL_ASSET_CLIS_UNAME_M=aarch64
  out="$(print_plan)"
  if [[ "${out}" != *"tailwindcss-linux-arm64-musl"* ]] ||
    [[ "${out}" != *"esbuild_pkg=@esbuild/linux-arm64@0.17.11"* ]]; then
    echo "install_asset_clis.sh: unexpected alpine/arm64 plan: ${out}" >&2
    return 1
  fi

  tmp="$(mktemp -d)"
  dest_dir="${tmp}/_build"
  parse_args --tailwind 4.3.3 --esbuild 0.17.11 --dest-dir "${dest_dir}"
  INSTALL_ASSET_CLIS_UNAME_M=x86_64
  install_asset_clis_curl() {
    printf 'fake-tailwind:%s' "${2}" >"${1}"
  }
  install_asset_clis_npm_pack() {
    mkdir -p "${2}/package/bin"
    printf 'fake-esbuild:%s' "${1}" >"${2}/package/bin/esbuild"
    tar -czf "${2}/esbuild-linux-x64-0.17.11.tgz" -C "${2}" package
  }
  install_clis
  if [ ! -x "${dest_dir}/tailwind-linux-x64-musl-4.3.3" ]; then
    echo "install_asset_clis.sh: expected executable tailwind dest" >&2
    rm -rf "${tmp}"
    return 1
  fi
  if [ ! -x "${dest_dir}/esbuild-linux-x64" ]; then
    echo "install_asset_clis.sh: expected executable esbuild dest" >&2
    rm -rf "${tmp}"
    return 1
  fi
  out="$(cat "${dest_dir}/tailwind-linux-x64-musl-4.3.3")"
  if [[ "${out}" != fake-tailwind:https://github.com/tailwindlabs/tailwindcss/releases/download/v4.3.3/tailwindcss-linux-x64-musl ]]; then
    echo "install_asset_clis.sh: unexpected tailwind payload: ${out}" >&2
    rm -rf "${tmp}"
    return 1
  fi
  out="$(cat "${dest_dir}/esbuild-linux-x64")"
  if [[ "${out}" != "fake-esbuild:@esbuild/linux-x64@0.17.11" ]]; then
    echo "install_asset_clis.sh: unexpected esbuild payload: ${out}" >&2
    rm -rf "${tmp}"
    return 1
  fi
  rm -rf "${tmp}"

  echo "install_asset_clis.sh: self-test passed"
}

case "${1:-}" in
  --self-test)
    self_test
    ;;
  "")
    usage
    exit 1
    ;;
  *)
    parse_args "$@"
    if [ "${PRINT_PLAN}" -eq 1 ]; then
      print_plan
    else
      install_clis
    fi
    ;;
esac
