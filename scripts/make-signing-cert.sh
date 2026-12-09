#!/usr/bin/env bash
# Makes the self-signed code signing certificate that every Halcyon build is signed with.
#
# Why: macOS remembers privacy permissions (Accessibility, Screen Recording, audio capture,
# Automation...) by the app's "designated requirement". An ad-hoc signature's requirement is
# the hash of that exact build, so every new build looked like a new app and asked again.
# Signed with the same certificate, every build has the same requirement
# (identifier "com.petrbytes.halcyon" and certificate leaf = <this certificate>), so
# permissions granted once stay granted across updates. It costs nothing and needs no Apple
# Developer account. It does not notarize the app: the first launch of a download still
# needs "Open Anyway".
#
# Usage: scripts/make-signing-cert.sh <output-dir>
#   Writes halcyon-signing.p12 (certificate + private key, password "halcyon"),
#   halcyon-signing.p12.base64 (paste this into the MACOS_SIGNING_P12 repository secret)
#   and halcyon-signing.cer (the public certificate).
#
# Keep the .p12 private and keep a backup: a new certificate means every user grants the
# permissions once more. Anyone holding the key could sign an app that macOS would treat as
# Halcyon, so never commit it.
set -euo pipefail

OUT="${1:?usage: $0 <output-dir>}"
mkdir -p "$OUT"
CN="${CERT_NAME:-Halcyon Code Signing}"
PASS="${P12_PASSWORD:-halcyon}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $CN
O = PetrBytes
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
CNF

# 30 years: the signature carries no timestamp, so the certificate should outlive the app.
openssl req -x509 -newkey rsa:2048 -nodes -days 10950 -sha256 \
  -config "$TMP/cert.cnf" -keyout "$TMP/key.pem" -out "$OUT/halcyon-signing.cer" 2>/dev/null

# SHA1/3DES protection: the macOS keychain can't read OpenSSL 3's default (AES) PKCS#12.
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$OUT/halcyon-signing.cer" -name "$CN" \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
  -passout "pass:$PASS" -out "$OUT/halcyon-signing.p12"
base64 < "$OUT/halcyon-signing.p12" | tr -d '\n' > "$OUT/halcyon-signing.p12.base64"

echo "Certificate: $CN"
openssl x509 -in "$OUT/halcyon-signing.cer" -noout -fingerprint -sha1
echo "Wrote $OUT/halcyon-signing.p12, .p12.base64 and .cer"
