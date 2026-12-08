#!/usr/bin/env bash
# Renovate postUpgradeTasks (renovate.json): regenerates the module READMEs after an update, so a changed
# variable default (e.g. an image tag with a "# renovate:" comment) doesn't leave the terraform-docs section
# stale and fail the pre-commit check of the PR. Runs inside the Renovate container of the central run in
# dreitier/basement, which allows exactly this command (RENOVATE_ALLOWED_COMMANDS there).
# terraform-docs version: the rev of the pre-commit hook, so both always render the same.
set -euo pipefail

version=$(awk '/repo: https:\/\/github.com\/terraform-docs\/terraform-docs/ { found = 1; next }
               found && /rev:/ { print $2; exit }' .pre-commit-config.yaml)
[ -n "${version}" ] || { echo "terraform-docs rev not found in .pre-commit-config.yaml" >&2; exit 1; }

case "$(uname -m)" in
  x86_64) arch=amd64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) echo "unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac

base="https://github.com/terraform-docs/terraform-docs/releases/download/${version}"
archive="terraform-docs-${version}-linux-${arch}.tar.gz"
tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT

download() {  # url file – the Renovate image always has node, curl/wget are optional
  if command -v curl >/dev/null; then
    curl -fsSL -o "$2" "$1"
  elif command -v wget >/dev/null; then
    wget -q -O "$2" "$1"
  else
    node -e 'fetch(process.argv[1]).then(r => { if (!r.ok) throw new Error(r.status); return r.arrayBuffer(); })
               .then(b => require("fs").writeFileSync(process.argv[2], Buffer.from(b)))' "$1" "$2"
  fi
}

download "${base}/${archive}" "${tmp}/${archive}"
download "${base}/terraform-docs-${version}.sha256sum" "${tmp}/sha256sum"
(cd "${tmp}" && grep " ${archive}\$" sha256sum | sha256sum -c -)
tar -xzf "${tmp}/${archive}" -C "${tmp}" terraform-docs

# same call as the pre-commit hook terraform-docs-go
"${tmp}/terraform-docs" --config=.terraform-docs.yml ./
