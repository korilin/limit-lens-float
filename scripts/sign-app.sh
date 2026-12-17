#!/bin/bash
set -euo pipefail
set +x
umask 077
app=$1
dir="$HOME/Library/Application Support/LimitLens Float/Signing"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lens-sign.XXXXXXXX")
chain="$tmp/build.keychain-db"
original=()
cleanup() {
  if [[ ${#original[@]} -gt 0 ]]; then
    /usr/bin/security list-keychains -d user -s "${original[@]}"
  fi
  if [[ -f "$chain" ]]; then /usr/bin/security delete-keychain "$chain" || return 1; fi
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
if [[ -n "${LENS_CERTIFICATE_BASE64:-}" || -n "${GITHUB_ACTIONS:-}" ]]; then
  while IFS= read -r path; do
    [[ -n "$path" ]] && original+=("$path")
  done < <(/usr/bin/security list-keychains -d user | sed -E 's/^[[:space:]]*"//; s/"$//')
  : "${LENS_CERTIFICATE_BASE64:?missing signing certificate}" "${LENS_P12_PASSWORD:?missing password}" "${SIGNING_IDENTITY:?missing fingerprint}"
  printf '%s' "$LENS_CERTIFICATE_BASE64" | /usr/bin/base64 -D > "$tmp/identity.p12"
  unset LENS_CERTIFICATE_BASE64
  cert="$tmp/identity.p12"
  pass=$LENS_P12_PASSWORD
  unset LENS_P12_PASSWORD
  identity=$SIGNING_IDENTITY
else
  cert="$dir/identity.p12"
  identity=$(cat "$dir/fingerprint")
  pass=$(/usr/bin/security find-generic-password -s com.korilin.limit-lens-float.signing -a p12 -w "$HOME/Library/Keychains/login.keychain-db")
fi
[[ "$identity" =~ ^[0-9A-F]{40}$ && "$pass" =~ ^[0-9a-f]{64}$ && -s "$cert" ]] || exit 1
# Only use generated hex secrets and fixed relative paths in security's command language.
cp "$cert" "$tmp/import.p12"
password=$(/usr/bin/openssl rand -hex 32)
(
  cd "$tmp"
  printf 'create-keychain -p %s "%s"\nunlock-keychain -p %s "%s"\nimport import.p12 -k "%s" -f pkcs12 -P %s -T /usr/bin/codesign\nset-key-partition-list -S apple-tool:,apple:,codesign: -s -k %s "%s"\n' \
    "$password" "$chain" "$password" "$chain" "$chain" "$pass" "$password" "$chain" | /usr/bin/security -i >/dev/null 2>&1
)
unset pass password
if [[ ${#original[@]} -gt 0 ]]; then
  /usr/bin/security list-keychains -d user -s "$chain" "${original[@]}"
fi
echo "Checking signing identity"
[[ -f "$chain" ]] && /usr/bin/security find-identity -p codesigning "$chain" | grep -F "$identity" >/dev/null || {
  echo "临时钥匙串导入失败或签名指纹不匹配" >&2
  exit 1
}
echo "Signing application"
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
  /usr/bin/codesign --force --timestamp=none --sign "$identity" "$app"
else
  /usr/bin/codesign --force --timestamp=none --keychain "$chain" --sign "$identity" "$app"
fi
echo "Verifying certificate fingerprint"
/usr/bin/codesign --verify --strict -R="identifier \"com.korilin.limit-lens-float\" and certificate leaf = H\"$identity\"" "$app"
/usr/bin/codesign -dr- "$app"
