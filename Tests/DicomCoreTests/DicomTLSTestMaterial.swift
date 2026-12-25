//
//  DicomTLSTestMaterial.swift
//  DicomCoreTests
//
//  Represents DICOM TLS Test Material metadata and state.
//  Synthetic TLS fixtures: the two CAs expire in December 2046; the 825-day server certificate, the most
//  Apple's trust evaluation accepts, expires on 2029-03-11. Scripts/make_tls_test_material.sh regenerates them.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import Foundation

struct DicomTLSTestMaterial {
    let directory: URL
    let caCertificatePath: String
    let serverCertificatePath: String
    let serverPrivateKeyPath: String
    let wrongCACertificatePath: String

    static func write() throws -> DicomTLSTestMaterial {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DicomTLSTestMaterial-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let caCertificate = directory.appendingPathComponent("ca_cert.pem")
        let serverCertificate = directory.appendingPathComponent("server_cert.pem")
        let serverPrivateKey = directory.appendingPathComponent("server_key.pem")
        let wrongCACertificate = directory.appendingPathComponent("wrong_ca_cert.pem")

        try caCertificatePEM.write(to: caCertificate, atomically: true, encoding: .utf8)
        try serverCertificatePEM.write(to: serverCertificate, atomically: true, encoding: .utf8)
        try serverPrivateKeyPEM.write(to: serverPrivateKey, atomically: true, encoding: .utf8)
        try wrongCACertificatePEM.write(to: wrongCACertificate, atomically: true, encoding: .utf8)

        return DicomTLSTestMaterial(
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
MIIDADCCAeigAwIBAgIUSdlzQonlEP83Q2wWYLNkTo8suZcwDQYJKoZIhvcNAQEL
BQAwIDEeMBwGA1UEAwwVRElDT00gRGVjb2RlciBUZXN0IENBMB4XDTI2MTIwNzA2
MjEyM1oXDTQ2MTIwMjA2MjEyM1owIDEeMBwGA1UEAwwVRElDT00gRGVjb2RlciBU
ZXN0IENBMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAnrmkvfXcmbdD
VHgTEqpAEFr8+WdL8PjVLhzD0yNxnJ7O6Ow8TeOfGLGizAXB/e7tUWzn+SxhtC9W
+ctlBVDmG9zM27IFmus0BhZDcT0kiPqQP5WsOltmQyvEpZ8Sd/e+vR2FNFQIWtTU
V/5fK3itnkQSVGKpYZCCMTbeGALWSo5UyLqXDzdXuPaouJLATMm9QgHwUBcFYX9A
8TTuzF3YiV33aCg3U8z2DooGFXJekCY0bifIAxnAlXdsBDGvU59gKWmsdZFOVvG1
4fZu+N+bCoPbAajWISoYwXqgKnMj7gbv1QwOMSp4RbJo0qXSw0xfctYgH+a5GZPa
sqC4EZKM8wIDAQABozIwMDAdBgNVHQ4EFgQUgNtWEqTMIgktvt3bIpBWYrxSrpow
DwYDVR0TAQH/BAUwAwEB/zANBgkqhkiG9w0BAQsFAAOCAQEAhJISS/iC416u2iwa
y3pq2Vi+8nDUj4j7cnarLlV90RHPgFuAjWDZ2sLPFDxbEHO7mbsYtJE8qamKHD5m
/NmgF/oZVniBUfgg69U/qsaPYYV2yZ2sa/rpDfN3wWNrLsOFf6ULgk2x8Y/WflsA
Nz+IKIw6+nj+n3aEwORyouFWMw2MT1KTTqV58uWGknGvhuTFw/nEX3VXnDKOn+Eo
R4AWQ5oUMk8tEVZ9NAGUsszA10KHjyCVOIz7Gb6+bD7B2QTakeCDahV1wlXFDbsz
n8SIzD6IHqjwxnftA3nXzNZexFy+4koH7KY1BIrDj7geYKri0x6SzyB28jicO0Nb
p8XHNQ==
-----END CERTIFICATE-----
"""

private let serverCertificatePEM = """
-----BEGIN CERTIFICATE-----
MIIDQzCCAiugAwIBAgIUVMeTDwiR4wpvp1Z5a+BljSA6ryIwDQYJKoZIhvcNAQEL
BQAwIDEeMBwGA1UEAwwVRElDT00gRGVjb2RlciBUZXN0IENBMB4XDTI2MTIwNzA2
MjEyM1oXDTI5MDMxMTA2MjEyM1owFDESMBAGA1UEAwwJbG9jYWxob3N0MIIBIjAN
BgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA0OyOQKsbV1RzvE0AaQwjYCOtFzLY
eUPfO/FXY2L4ehC8JNsIorfVa3FZaI6Mor6wEHKCWTuKRa9KblVIHVRHWzEfIohE
nNLWKBQya7WsGxKDFoc/RztEpP3TP8j/aGJQo/hmAN4BBSmieM/l/DjFdl1fmHA/
DWj/x5Cvl0FZf+3GsO/7QLiPVsFF5v5xsn/0NueI+e1SPr+M99Fpo20qwqTCwYeS
mhH0tbHwLJaMNEgBKoawLRG5aCcC5YmCzfhBPU61rVjOzf8ae86yOSdZSDbEc5X4
0wduBq/31G0INKHLZXBMygYnQiIBvi+zuTsVFZcIHCLsCR7gbk624/hdfQIDAQAB
o4GAMH4wGgYDVR0RBBMwEYIJbG9jYWxob3N0hwR/AAABMBMGA1UdJQQMMAoGCCsG
AQUFBwMBMAsGA1UdDwQEAwIFoDAdBgNVHQ4EFgQUTK/JhsWyWxfNxTQzPgJAZe4n
fY0wHwYDVR0jBBgwFoAUgNtWEqTMIgktvt3bIpBWYrxSrpowDQYJKoZIhvcNAQEL
BQADggEBAJS6ghSPUZWXEpkkf5chZEoepA2Y9UJAZyxFV5gYWB7AVz/MtB0QNCDv
U0zuOQr8iod8PTxyDUE5RvjucRiInZfhwgGMaI32SP0cmoXP+eWalzzcD+86X0n0
ZBUfrS+FsX9fxiJRmlFqRnbluZvKzuXzwWn+F3flIJxvBUH81OgiBOc8KMrpH7dg
1fADq49wrefUEOsMeEaT6mOnhE7fTY33Cs71gYwjC024DIHZ+WGuc3TrAVvOsG4E
hoW5tAtQVv9/B/nkWMIH4v3lbsY2j6CIBoyHqCEl5q+H/xGuNe1NirZlUfMIKviv
SuMAB/5SbIOjBftkMOjqwdT46R+zTYU=
-----END CERTIFICATE-----
"""

private let serverPrivateKeyPEM = """
-----BEGIN PRIVATE KEY-----
MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQDQ7I5AqxtXVHO8
TQBpDCNgI60XMth5Q9878VdjYvh6ELwk2wiit9VrcVlojoyivrAQcoJZO4pFr0pu
VUgdVEdbMR8iiESc0tYoFDJrtawbEoMWhz9HO0Sk/dM/yP9oYlCj+GYA3gEFKaJ4
z+X8OMV2XV+YcD8NaP/HkK+XQVl/7caw7/tAuI9WwUXm/nGyf/Q254j57VI+v4z3
0WmjbSrCpMLBh5KaEfS1sfAslow0SAEqhrAtEbloJwLliYLN+EE9TrWtWM7N/xp7
zrI5J1lINsRzlfjTB24Gr/fUbQg0octlcEzKBidCIgG+L7O5OxUVlwgcIuwJHuBu
Trbj+F19AgMBAAECggEAB9SJ21YeYvZFFS5coNNF4yVLKDatYtQeooA/2nd74RVN
++KirviNXObFZ1QKZNIZRrCH/qCq5MQ2Wa7EEmdVek87v79UNP147c0d+6f2MJiP
xbEhd8G6p6VkvLwDiI3AwHh/mDI53w/pqTX/hGW7Tt2ehtfUISRJi9j6H8Tg/hih
sHZL11fcm+zclBOA7XzNVujcHpvzboAsQz8+y/g6iWBRwJRIL31yhgHOi48wvSFE
a12v0VijbrBCoLXsc+dz4BAnVav9dMK+Pu771/TBwkVoRYZ6K9BVsxsZJEP8CRxV
YgOv8qivV9j9JXZJGSvprL+v9j2NsIcL7NKqgtibqQKBgQD0R7T1YP8rBU/OVIfo
UUhoxjhKVgi4AgxRBUbDPcN/duafYXDjOli9Fb5HAWj8xyZMJX/rw172xV+TxzkR
ITXOl9fgMT3v2/mOBzmT6thPLGn9dXIBuxFurXjNa4WE+QA5iic+nOrrqXvqOrgt
y+0ek95V32/f81qLXfV+e7NNCQKBgQDa8plkY/aThxh1n9jlxnJRpumOD+M+SmUJ
7aRqL3az9inxxnwr61FN/E/XZ+p8tfUexFgsS20BZY2v5Yhr2zOAbaY238mQGZR3
C4bjlPz3gG/UyIsgXKuAg6EwDVSaiwmPUaZ+/RJE8m3dGeUpEWQTDBfUqiIG5DW7
m5UJPqVd1QKBgA81J57fGwOioQVHXe6ooMllDbwS/xf1iK7ClVUyUylsTY8+kbiT
uVKMN/xTqiWSgF/dNcmHsDHMt9aLYJIgbykdauMaLbDxEOg2qu76f9zt9utAlIhn
DP7G7e5b80QD/G+YmjjbrARf2McMQMsZFvoAWqcd8ekPTWO/xbjKGq+BAoGAdu4W
kmiWVPaqO6JzgAS2rlG7RhatOnXQwn7as29KzGBn0lQduQGe7Xyjpf9laQ6xsl+3
AYCLGpoeR7Cn1OaB6D4nbmFLLMIoWi3hvJd+fba/iFbS8+ZCppFZqi9jiHsD21zf
0tUG6nrBYLujNhajRJFqFHPB/fpSkbDmWNo1m20CgYEA1GJXaUDhyX0SPwd+L83n
Ac6nTbNsiQq1aJ1JYC9Go8mETCt1l5m27QNO4oT1xPjVSKeBTlacUgX0dnNH+kSD
PXCS1Vb2A2ZZFLu2nh6mjaZL7ShIgaqjxnNdXBwqEnYYaBp8f3ZRhoZQZ6Uawejr
quosvHfiB0n44GVlqgyX/GA=
-----END PRIVATE KEY-----
"""

private let wrongCACertificatePEM = """
-----BEGIN CERTIFICATE-----
MIIDAjCCAeqgAwIBAgIUR6nIN/QJF6GyqrarTP47rLZ1ZvIwDQYJKoZIhvcNAQEL
BQAwITEfMB0GA1UEAwwWRElDT00gRGVjb2RlciBXcm9uZyBDQTAeFw0yNjEyMDcw
NjIxMjNaFw00NjEyMDIwNjIxMjNaMCExHzAdBgNVBAMMFkRJQ09NIERlY29kZXIg
V3JvbmcgQ0EwggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQCazG7S0PEg
MEtleq5Pw944YvuCjWBHmtc5zgrt8o67+1j2IrbErjRUxiSDBozrmuibKVrTkQeX
TuyvcuJv11BBqYhBnLmlnoV9k7Wo1jq2g16hLINEklUD5FgIVubVX9O2YvDzdoMU
FQj3GjaTF3AYOvZG3JL5cflrt1NtFvZczXHkgd1VhBpGyue3N3VFBcjYhZjaRov+
kApQm1Ujr3QB87P0qDTDNclAsCDy2TSkVr8jF0LfSuV23Gz6V+BINneOe4jKREgT
K82KImwFXK1ZNeyEMMhVQY7YKBm3Z7JQMruf1nocF/xOGG9QZ6J1mgToiKx2k9pi
dYK0jHPItbVhAgMBAAGjMjAwMB0GA1UdDgQWBBRmsBu/HJkSo7LS3h+3+E8/Lv4M
LzAPBgNVHRMBAf8EBTADAQH/MA0GCSqGSIb3DQEBCwUAA4IBAQBcAvvIj3c1l1Zu
h882QbrXrONux3JDta5jdghD/TTf0/Jwm2a3ZHAxuCZ4gGlp0+N0GNedyW7VX8Lh
mezo+EchB+XClX5Uoaq9NtWvMN9Khb9aNcta+57Hd7uj6WRmoynzfhTihstHgu5O
vozNyI5bgWKb0M5PICdCqS7r3mUvyQ+gzzJ1mxkr7pjAGu40O97aOJz779ugV4p9
wEhMaqMiDRFjOCGUqrQKWYPP62Y+VP7aJGrmd2L/1Bjfpfae71wqBfkY9JCHqk/t
wPrzloHMAVSlG7L5X5eBkTyCbKiM24OIDsvB18+Bqa5mYIJD/kJRQn02rce2Fs45
CtJiWqhY
-----END CERTIFICATE-----
"""
