//
//  HL7v3TLSTestMaterial.swift
//  HL7v3TransportTests
//
//  Synthetic localhost-only TLS fixtures: roots expire in 2046; the server expires on 2029-03-11,
//  within the Apple trust policy limit of 825 days for privately issued server certificates.
//  Scripts/make_tls_test_material.sh hl7v3 regenerates them.
//
//  Thales Matheus Mendonça Santos — September 2026
//

// Synthetic localhost-only TLS fixtures: roots expire in 2046; the server expires on 2029-03-11,
// within the Apple trust policy limit of 825 days for privately issued server certificates.
// Scripts/make_tls_test_material.sh hl7v3 regenerates them.
import Foundation

struct HL7v3TLSTestMaterial {
    let directory: URL
    let caCertificatePath: String
    let serverCertificatePath: String
    let serverPrivateKeyPath: String
    let wrongCACertificatePath: String

    static func write() throws -> HL7v3TLSTestMaterial {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HL7v3TLSTestMaterial-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let caCertificate = directory.appendingPathComponent("ca_cert.pem")
        let serverCertificate = directory.appendingPathComponent("server_cert.pem")
        let serverPrivateKey = directory.appendingPathComponent("server_key.pem")
        let wrongCACertificate = directory.appendingPathComponent("wrong_ca_cert.pem")

        try caCertificatePEM.write(to: caCertificate, atomically: true, encoding: .utf8)
        try serverCertificatePEM.write(to: serverCertificate, atomically: true, encoding: .utf8)
        try serverPrivateKeyPEM.write(to: serverPrivateKey, atomically: true, encoding: .utf8)
        try wrongCACertificatePEM.write(to: wrongCACertificate, atomically: true, encoding: .utf8)

        return HL7v3TLSTestMaterial(
            directory: directory,
            caCertificatePath: caCertificate.path,
            serverCertificatePath: serverCertificate.path,
            serverPrivateKeyPath: serverPrivateKey.path,
            wrongCACertificatePath: wrongCACertificate.path
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private let caCertificatePEM = """
-----BEGIN CERTIFICATE-----
MIIC+jCCAeKgAwIBAgIUER50246pCFOor5mC77Uz3AFnjWkwDQYJKoZIhvcNAQEL
BQAwHTEbMBkGA1UEAwwSSEw3djMgU3ludGhldGljIENBMB4XDTI2MTIwNzA3MDYz
M1oXDTQ2MTIwMjA3MDYzM1owHTEbMBkGA1UEAwwSSEw3djMgU3ludGhldGljIENB
MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAvCTGDybmDqfPxv/rtRlm
vFdttFskrDloaYR6Eq4uNFMc5efN0EQS/mA0PgC9lDRDAhB1zvauSF/NAr56oHPq
/ivvjF4k7v7kShyvg2SjD+K/lhWuLp8rlcQ4jyVNbbKKeXT/9V1YaTjgynPpew5i
ISOywSmAcMybCF7PctEqkVgZJZjGOfv3FA/M5OtqEK8DfksKCP8BR4j0Gvnxq26c
45yVCATTwWBOxjfo5kMkzUFBkZSe10ucosrC1cy+3FmyfMmMiarxTc85Fl5vrPAF
VcjyOiQiWxEF0J9QhyYvAvXhznDvVwO5gXN6y+zNKdO6muFEqmtlo/3SMjSPcAX6
LQIDAQABozIwMDAdBgNVHQ4EFgQUNHkFtpCQfgQtXlvYblqjnGHFySMwDwYDVR0T
AQH/BAUwAwEB/zANBgkqhkiG9w0BAQsFAAOCAQEArM5OfiZ0CPbwAgTOMND65nv0
Fa7QLd9ucx1CJPytj019+g8occQMCqC/4uUWqud+G1fcFoZuQg1Pgtcn+k9McBKq
6ZQiazOOXEPFCTyc7lSSEXKVIRY9oW9nz1DbjL+YtofsPCaHONn99rEtpgMLGIGT
PBNWZfb3QR0oRXX+6k3lRCUfz1c6P5Y4Fib/jyX7j/Il1tODJ1wcsmuk8ryQhNaD
S/harYXRG1p7Shxul4Kp4yHbw1sR+pPVfuFssyTpkGbIMiSa44I4aMNYgUhyfzkL
RSwyz/JOK8r3LXHMkBVMTzUNbNHlMXTTP+ZMCSt6X2zxdXoc/aAbUW/p05LLTQ==
-----END CERTIFICATE-----
"""

private let serverCertificatePEM = """
-----BEGIN CERTIFICATE-----
MIIDQDCCAiigAwIBAgIUP3BJXFntnnM744HJ79+KBpzRNF0wDQYJKoZIhvcNAQEL
BQAwHTEbMBkGA1UEAwwSSEw3djMgU3ludGhldGljIENBMB4XDTI2MTIwNzA3MDYz
M1oXDTI5MDMxMTA3MDYzM1owFDESMBAGA1UEAwwJbG9jYWxob3N0MIIBIjANBgkq
hkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAquTtMTwu7wAgXypacPtLML7YabCd0C5D
FmeTv8sT8x6HElfJou78eLp8OkvG2t2JUPiphiWyvnrfwKt0qgsSLCKDkmLCkml/
bBEb+R/2K1tx/NdYivH7uqONRcfkqCqQlz71je12llfpSIsRGh7EmQiYlinAyrd9
awiyw16F62K+EEVQRft3F5+M8gYyb+38mpnT96CP7vAuYnl2qKOuWmv1TFO4dlxk
/Nl65aan77ZV2XR+tAZfNsTRnPypL1rOdFuIEE/as51r/jqWolCDcHCnphJJYdaa
DL1LkPfHFmOjA/4UBIM9E+c+JybnCgWFwBMGlqCfFQZpL/O9OREt/wIDAQABo4GA
MH4wGgYDVR0RBBMwEYIJbG9jYWxob3N0hwR/AAABMBMGA1UdJQQMMAoGCCsGAQUF
BwMBMAsGA1UdDwQEAwIFoDAdBgNVHQ4EFgQUg01PyaKxz3uIyLuMfN6sbbKzQJkw
HwYDVR0jBBgwFoAUNHkFtpCQfgQtXlvYblqjnGHFySMwDQYJKoZIhvcNAQELBQAD
ggEBAFHgh+v73JbGr+jmK0jsbxif06Uj/rJ3TbFHyTqGEwN8GzFS590cM/Ms/Qt8
q7GiNDxkpeY59W4bEKatEXUrAjJM0mX37rxdo0A3QuNsb1+Po9S0+9O0khcPDXAN
Qwupk5jNvLE8Ya3z///9Q68d3E47en9c7HF7K7CxS164ktDpT+gpMV2DBwM4LAO/
OODf/Qdc8YgnxWx4/j0SfyMjZckS0Majo+kFLJ5WWibZf0XLGnpDIm95h7djn+yw
6f65JNoFx4OW2bRnAR/L1K2tSc5tX3THEtVYtGqLFSqJKhCiiI9yHgADGl+jTA3e
RLAjjmqXc8jVmojB/x36HwGgAZ0=
-----END CERTIFICATE-----
"""

private let serverPrivateKeyPEM = """
-----BEGIN PRIVATE KEY-----
MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQCq5O0xPC7vACBf
Klpw+0swvthpsJ3QLkMWZ5O/yxPzHocSV8mi7vx4unw6S8ba3YlQ+KmGJbK+et/A
q3SqCxIsIoOSYsKSaX9sERv5H/YrW3H811iK8fu6o41Fx+SoKpCXPvWN7XaWV+lI
ixEaHsSZCJiWKcDKt31rCLLDXoXrYr4QRVBF+3cXn4zyBjJv7fyamdP3oI/u8C5i
eXaoo65aa/VMU7h2XGT82XrlpqfvtlXZdH60Bl82xNGc/KkvWs50W4gQT9qznWv+
OpaiUINwcKemEklh1poMvUuQ98cWY6MD/hQEgz0T5z4nJucKBYXAEwaWoJ8VBmkv
8705ES3/AgMBAAECggEAOB3pd4f0P34yox1kyoHyXGTm6rnY8KIoXISRo2Lbv7Nw
FklmiI7isABIx9nXSEqEC2dEP61EZ0ExFXMX4bi19HE29Exi6TIkageqQGHK88zY
/vZ1+FZi25RWUSpFPyWPCmNdvgfSr6bZj30/Fe0xkLEebfzy9n5PfGTEUtxIrJTa
35DJIMEvVwgLb9ri5MVYhavonv2Bp5EQW3iMuhB1oswP8d6UtzZ6LqQ3SSoX/PTY
PkiMpGiC/LX2dalmiPZbOzEgj4UvAi00m0zCpBYNVShSPq8o9vp40xjslTInFeDa
jt0+9NkbclXG0mex4SWyEaX3R5+GiP4ITy7EuBLVuQKBgQDxTgW/7CcwphLWa0KK
wJaL89GjWLdM4oW1+stcqy8aOJerIBveYkrIL+eMkTcl4fKcfHLWETWuqObEVI4g
OChft2Xl32tV9EeM65QhX65LWNJ1Pce0oqVnI28kNgnRHxFfwMDHBdtTB0VG9TYf
0g6VDq1JSzwaHkT09S56n7fHJwKBgQC1TTGAPN8a4pbcP6kEilZcKTr3qOJXxpkK
6st8whaHhQxi/OKYR7ekIHo21EYAmVN8g/80Av7aF1DriJYrP1tySE6AuhBy40UE
kV02HTg30/vGazNxOAjkkmMKUo1daoZ8PwBBJsqA1Ukb+uxLzaP6PDB3N1zbUe3Q
sRhyjuLpaQKBgFPtOR65eh/3gxHEmI490Z63nLBdiNNa7fqPUe/XMjjCei3wqwC7
2xqpXrWLRE0Oux0mQ6KktbEb2bdrWUtnfNNdrDk5bdGldsVSomDBMJPQPtK8PBtd
fn3S2zMTAHMVhStylRojtVa5bqTxYHPM0XmScz7MxgingoBYTmQj7P19AoGAQETd
B1iMvjsUv37Rq4peks0K2kBD/FmqZvRUriUfV2sSuQRsTw8dSlE5Aba+GfhAYCNq
lEV7klQxm00P7sTG5fw71+YdbpyiGrxtDoHNK/05g1z9H2V9wYkjEsWw1yyr/99V
d8MIhiMVh5WrrjN3rX0osRovEJA6fYBJ6lI8ngECgYEAgb0vO4RXnp2J0xF4ch8b
J18fVnKXPhccRc0iI2pMFQaPqx0M+vIpt+2u0tImqMG3CsQ9/PwifDneGdX6T1pU
ZzKIx5bWFUq16qJEvFHSVNyvh/9Ry4Z+1/1BYjrSsE8VruRAMupIkNHw6QXAxf9h
OZgn9iQPEA0y8Oyc+51SrM4=
-----END PRIVATE KEY-----
"""

private let wrongCACertificatePEM = """
-----BEGIN CERTIFICATE-----
MIIDBjCCAe6gAwIBAgIUc8Oodx7HpJUPhHFSY8gFF4+cIoMwDQYJKoZIhvcNAQEL
BQAwIzEhMB8GA1UEAwwYSEw3djMgU3ludGhldGljIHdyb25nIENBMB4XDTI2MTIw
NzA3MDYzM1oXDTQ2MTIwMjA3MDYzM1owIzEhMB8GA1UEAwwYSEw3djMgU3ludGhl
dGljIHdyb25nIENBMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA7eM2
fG6g4/eZt7WdV9w00BdLQtrBD+vodLYIP+sB1V2qpt/uWtKWZJwmLU76EQI9L7LU
eJUozNgN7WgUoxo3bRQHJ7Mat0TG9WBc4CapFydS5tqRc1VG1GYW31US9t0iHZfF
hnhaLUw0gfu7Ftk1hmIDa/dsSq4KGlHUdYLHGIkcgTwINWkXEh92gvAGvXp34TTo
RohX5omeWCpuLVd8VSnY9VBFBSjtbrd2ttf55csMIF0C6+IXt4oyH9Jm9rzC04ND
yFL+uydh4YGNFrRxCHqrTFeUqaE7Dey0Eh6TnGv6MaspDek04atEQpGwmHhDjvAO
BnLzHXaBidppzw3c2QIDAQABozIwMDAdBgNVHQ4EFgQUC2bLcIl4l78b4cL2KNy+
IYnXy8AwDwYDVR0TAQH/BAUwAwEB/zANBgkqhkiG9w0BAQsFAAOCAQEALEVF0dM7
qJaZ2PK5FOzhhVmvP2pXg+xh638zDxqAt8rZ4N4XIpzQJJlPONJxjafDH4AgsAaf
RcjjUQ+5YloxdTzQoUOyrL/lwMTIa0Qnv+caIpf/CyIVGRp5beRxVhuy61p87dAG
D5103F8BBo3SAIw2o+U/fzie6jKBUFSP3r3oxfgp2/AGwVveXliGP/CIki70Do1S
PZU13wVVg9WrvXZZCVc3BJoeSSdyl59zVFE3x2960ICbIr5lgmZVGol2Pw/ru8L8
CbpYLgQSyFgaz/pf/kHqSMftcGy0azwWLMkOQgkK51q8mL9IkMT26i5nchjp+nQn
o+bTZ5zeDHXp+g==
-----END CERTIFICATE-----
"""
