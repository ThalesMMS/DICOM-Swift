#!/usr/bin/env bash
# Issues #3437 and #3438: regenerates the synthetic TLS fixtures of a test material file and replaces its
# four PEM literals: a test CA, a localhost server certificate signed by it (with its private key) and an
# unrelated CA. Offline; the CA keys are discarded, so nothing else can be signed.
#
# Usage: Scripts/make_tls_test_material.sh [dicom|mllp|hl7v3]...
#
#   dicom   Tests/DicomCoreTests/DicomTLSTestMaterial.swift (the default when no material is named)
#   mllp    Tests/HL7MLLPTests/MLLPTLSTestMaterial.swift
#   hl7v3   Tests/HL7v3TransportTests/HL7v3TLSTestMaterial.swift
#
# Each material gets its own keys. The date in the header comment of the file is not rewritten: copy the
# server certificate's notAfter the script prints into it.
#
# Environment:
#   OPENSSL                 the openssl executable (default: openssl; OpenSSL 3 or later)
#   DICOM_TLS_CA_DAYS       validity of the two CAs (default 7300, twenty years)
#   DICOM_TLS_SERVER_DAYS   validity of the server certificate (default 825, the most Apple's trust
#                           evaluation accepts in a TLS server certificate, also under a private CA:
#                           a longer one fails the handshake with errSSLBadCert, -9808)
#
# Afterwards run the TLS classes of the material by name:
#   dicom   swift test --filter 'DicomTLSSessionTests|DicomStorageSCPTests|DicomDIMSEServiceSCUTests|DicomAuditSyslogLoopbackTests'
#   mllp    swift test --filter 'MLLPLoopbackTests'
#   hl7v3   swift test --filter 'HL7v3TransportLoopbackTests|SOAPEnvelopeTests'
set -euo pipefail

OPENSSL="${OPENSSL:-openssl}"
CA_DAYS="${DICOM_TLS_CA_DAYS:-7300}"
SERVER_DAYS="${DICOM_TLS_SERVER_DAYS:-825}"
TESTS="$(cd "$(dirname "$0")/.." && pwd)/Tests"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
umask 077

make_ca() { # name subject
    "$OPENSSL" req -x509 -newkey rsa:2048 -nodes -sha256 -days "$CA_DAYS" \
        -keyout "$1_key.pem" -out "$1_cert.pem" -subj "$2" \
        -addext "basicConstraints=critical,CA:TRUE" 2>/dev/null
}

make_material() { # target, CA subject, unrelated CA subject
TARGET="$1"
mkdir "$WORK/$(basename "$TARGET")"
cd "$WORK/$(basename "$TARGET")"
make_ca ca "$2"
make_ca wrong_ca "$3"

"$OPENSSL" req -newkey rsa:2048 -nodes -sha256 -keyout server_key.pem -out server.csr -subj "/CN=localhost" 2>/dev/null
cat > server.ext <<'EOF'
subjectAltName=DNS:localhost,IP:127.0.0.1
extendedKeyUsage=serverAuth
keyUsage=digitalSignature,keyEncipherment
subjectKeyIdentifier=hash
authorityKeyIdentifier=keyid
EOF
"$OPENSSL" x509 -req -in server.csr -CA ca_cert.pem -CAkey ca_key.pem -CAcreateserial \
    -sha256 -days "$SERVER_DAYS" -extfile server.ext -out server_cert.pem 2>/dev/null

python3 - "$TARGET" <<'EOF'
import re, sys

target = sys.argv[1]
source = open(target).read()
for name, file in [("caCertificatePEM", "ca_cert.pem"), ("serverCertificatePEM", "server_cert.pem"),
                   ("serverPrivateKeyPEM", "server_key.pem"), ("wrongCACertificatePEM", "wrong_ca_cert.pem")]:
    pem = open(file).read().strip()
    source, count = re.subn(r'(let %s = """\n).*?(\n""")' % name, lambda m: m.group(1) + pem + m.group(2),
                            source, flags=re.S)
    if count != 1:
        sys.exit("%s: literal not found in %s" % (name, target))
open(target, "w").write(source)
EOF

for certificate in ca_cert.pem server_cert.pem wrong_ca_cert.pem; do
    "$OPENSSL" x509 -in "$certificate" -noout -subject -enddate
done
echo "Updated $TARGET"
}

[ $# -gt 0 ] || set -- dicom
for material in "$@"; do
    case "$material" in
        dicom) make_material "$TESTS/DicomCoreTests/DicomTLSTestMaterial.swift" \
                   "/CN=DICOM Decoder Test CA" "/CN=DICOM Decoder Wrong CA" ;;
        mllp) make_material "$TESTS/HL7MLLPTests/MLLPTLSTestMaterial.swift" \
                   "/CN=Isis synthetic MLLP test CA" "/CN=Isis synthetic unrelated CA" ;;
        hl7v3) make_material "$TESTS/HL7v3TransportTests/HL7v3TLSTestMaterial.swift" \
                   "/CN=HL7v3 Synthetic CA" "/CN=HL7v3 Synthetic wrong CA" ;;
        *) echo "Unknown material: $material (dicom, mllp or hl7v3)" >&2; exit 64 ;;
    esac
done
