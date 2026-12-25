//
//  MLLPTLSTestMaterial.swift
//  HL7MLLPTests
//
//  Synthetic TLS fixtures: roots expire in 2046; the 825-day leaf expires on 2029-03-11.
//  Scripts/make_tls_test_material.sh mllp regenerates them.
//
//  Thales Matheus Mendonça Santos — September 2026
//

// Synthetic TLS fixtures: roots expire in 2046; the 825-day leaf expires on 2029-03-11.
// Scripts/make_tls_test_material.sh mllp regenerates them.
import Foundation

struct MLLPTLSTestMaterial {
    let directory: URL
    let caCertificatePath: String
    let serverCertificatePath: String
    let serverPrivateKeyPath: String
    let wrongCACertificatePath: String

    static func write() throws -> MLLPTLSTestMaterial {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MLLPTLSTestMaterial-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let caCertificate = directory.appendingPathComponent("ca_cert.pem")
        let serverCertificate = directory.appendingPathComponent("server_cert.pem")
        let serverPrivateKey = directory.appendingPathComponent("server_key.pem")
        let wrongCACertificate = directory.appendingPathComponent("wrong_ca_cert.pem")

        try caCertificatePEM.write(to: caCertificate, atomically: true, encoding: .utf8)
        try serverCertificatePEM.write(to: serverCertificate, atomically: true, encoding: .utf8)
        try serverPrivateKeyPEM.write(to: serverPrivateKey, atomically: true, encoding: .utf8)
        try wrongCACertificatePEM.write(to: wrongCACertificate, atomically: true, encoding: .utf8)

        return MLLPTLSTestMaterial(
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
MIIDDDCCAfSgAwIBAgIUAd6t74RpmM3D3yB+mn5IZvYwo5EwDQYJKoZIhvcNAQEL
BQAwJjEkMCIGA1UEAwwbSXNpcyBzeW50aGV0aWMgTUxMUCB0ZXN0IENBMB4XDTI2
MTIwNzA3MDYzM1oXDTQ2MTIwMjA3MDYzM1owJjEkMCIGA1UEAwwbSXNpcyBzeW50
aGV0aWMgTUxMUCB0ZXN0IENBMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKC
AQEApik1reIP0xsNMly5Vp7Oa2p4mEFyN6SPa+T6orUR1k1qK5y/OxovxmLODVpo
XLLBobyB2iLJJwFzelqotgTH5BjIR/aGMr9hsnRtfAjqfA//fewo9vghm5JSO60x
ZbuSuCYKG/RnhAj1c13hj8aIBCz48SkztrsEIquJiUF7ZSOCMo9UckfgVWZrjcsE
jzO5YFPJncS8lTHMcHZ3D5CBRaq0zJRUGjh+PTgr6i4ZvE3oE82GviBsF9EGPze7
gL+4yASSPBkk0YsGgHkIcClhoZRIXcQa9QYds6xWGjS1zPMxo76H3jJkk9DCS7PY
7qLEZr31eSunmSb7dsmhmYFSmQIDAQABozIwMDAdBgNVHQ4EFgQUd6IzZ02Ko8iN
m9KdBZSCfPXPNyowDwYDVR0TAQH/BAUwAwEB/zANBgkqhkiG9w0BAQsFAAOCAQEA
DIiPryKMjmS3sODRLwsCx1Z04cHdkmREVx2P9VUBfXuPS7GEgFIBtL6iz0b0axVY
sjq4BP/pKdIpToqhG3cE9sobFJJnIPm/xT6I5ZbvffIcic3YYIXbCqEGnUSYvtCM
O7lunGmGq2fAJKp2ynlOEvrjK1J6Tr6p9l9OsHVtdn0gksvJ6vSx46f/XUCucjZA
EweLVvFEAF4+LyJ7EO5EF3yWQf+bQ/4VtGidfIQ4jZDnzgqHLGqbQAGR+Tf/TiIY
Q5vUsas3ZBKnvEURmd1mQpgZW+JvFkhC/MLSCyrm3kHOAw/XhxB6jjHfoj6t+2og
tw1qzvBFD4ic1V/IVdM2sQ==
-----END CERTIFICATE-----
"""

private let serverCertificatePEM = """
-----BEGIN CERTIFICATE-----
MIIDSTCCAjGgAwIBAgIUDJCOl6t6qNhDhfpzAG19kzpOvhQwDQYJKoZIhvcNAQEL
BQAwJjEkMCIGA1UEAwwbSXNpcyBzeW50aGV0aWMgTUxMUCB0ZXN0IENBMB4XDTI2
MTIwNzA3MDYzM1oXDTI5MDMxMTA3MDYzM1owFDESMBAGA1UEAwwJbG9jYWxob3N0
MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAr/GcysRKAJDc/d/WwetQ
DZDWQ12+hBIdz6hqn4VnX+gdwGrA34UAkcolF7mW8mJua8UyJS91Jc2xj0wwWn4h
hY4biHXWkzBPYVk4iRKA/7ZoWbiFqxd0sI/e4GqQCc88Y6qHhlbwHcj8fAkN8JYY
FSbUQdmRLhNTFz+lrQG+C3QFmigDEBaEvKkVVGIsBZ4l3e+94MS4SXCTaIH2vIbV
23SXiRTNQ8hzvKiqanEsE+QOcbnMspZdxdJQC7oA3n1Smaen/5hXjZs+GIO8qkh5
nxq6er8fiHmoR9HW3MLS7j+DV2IYswZliZV6jgpuTtLKz8YqIAdmGIkzYpsi+SDN
OwIDAQABo4GAMH4wGgYDVR0RBBMwEYIJbG9jYWxob3N0hwR/AAABMBMGA1UdJQQM
MAoGCCsGAQUFBwMBMAsGA1UdDwQEAwIFoDAdBgNVHQ4EFgQU2UIMSh0OZF0NviJy
7d1H+2vT0GgwHwYDVR0jBBgwFoAUd6IzZ02Ko8iNm9KdBZSCfPXPNyowDQYJKoZI
hvcNAQELBQADggEBAEL23Yu6q61ZBl/QdJFKOKHHacfRiQVPkFmD/Oy2q77Jcidk
GkZhLU4mcNJt+XdsrrdWOMlREUtPkhnhlnSHOVyH8AB0IZdFFkX5LkZXH0pn2lgP
kO/YrgmJm+XBSNx2iTNNGCILZ0wbbNWaHYQbrzdn6aYohFWJGTH7tPW4gPMbG7jy
2oh3cN3iwdudbluopIMWjCeeQQDfA8KPP0T8WwSh0Ea/W2vY5ELC5TJhCliCl3Bq
aOCHuCo10sYTLEKRud19qmeLWnXNvQGGoWcIxXZ/fgRi+Kn26zy5fjqClhNhccV0
gVtgsRYrgG/Edfx/lOaP8HB6OR9ACHo3EoDu+6o=
-----END CERTIFICATE-----
"""

private let serverPrivateKeyPEM = """
-----BEGIN PRIVATE KEY-----
MIIEvAIBADANBgkqhkiG9w0BAQEFAASCBKYwggSiAgEAAoIBAQCv8ZzKxEoAkNz9
39bB61ANkNZDXb6EEh3PqGqfhWdf6B3AasDfhQCRyiUXuZbyYm5rxTIlL3UlzbGP
TDBafiGFjhuIddaTME9hWTiJEoD/tmhZuIWrF3Swj97gapAJzzxjqoeGVvAdyPx8
CQ3wlhgVJtRB2ZEuE1MXP6WtAb4LdAWaKAMQFoS8qRVUYiwFniXd773gxLhJcJNo
gfa8htXbdJeJFM1DyHO8qKpqcSwT5A5xucyyll3F0lALugDefVKZp6f/mFeNmz4Y
g7yqSHmfGrp6vx+IeahH0dbcwtLuP4NXYhizBmWJlXqOCm5O0srPxiogB2YYiTNi
myL5IM07AgMBAAECggEADf8U/4Zk8q2Tfvi3D18mU6XxfZNwC/aa+4GE1eLZaeY/
s6ZqaH2eoXpov/3qFach7J3X0uB3G8ZEuUcQ06oUBZlb9FuXcccWkYJ0/maD75O1
sml87LLlfAQ98TFY+wbK4YzX0iaJXH04JK/dtYVjLg+UNBbYN0efRQqxpdUtJqD2
2SwMNKlfjYV+exVbC/e8fhFY0njqD6kXvSltEvZkLBMhKKqcX/RFjZCTlfyzCclm
kEdd7VDoIxwEZk5vudQ6x5Lbe8LnCAMmUPeVILDSECofGKvQiq1BlGNMj2AZkZYc
ONrhWQxBqDjpzPYP2sdRnsG4i/484BJnXiM7pAA1SQKBgQDiQxYhy40vs+nR7Tpi
bGP+xDznYOgzBSeKAarJ/Z8ce4hefoKUmUmQQBOE8mmDkrKzSGqejT58pMJTLH4B
i9202o5oNJ/gnq/wYG7MRULt1UVJLlnhrJnsLtPF+g1oW1TppfPoriBDraUTkFpe
cRLmin1B9VnuVnCoTsOeAAhqGQKBgQDHEX7e5oY6ZpsS9XCzEZ1Rm+EZPV0rZ2+J
5HzcvMVYX3EC3acpcNdZDEbq3GhXYv9Nei+Ser33qrD/PNVSH1ZZSBcPsLr/WK3C
0x49TS8/MCGjWEhoVWoeqlgZcg7PxEGlNaLQ+7Yl9dZs8EoPFqCRmf7q+sm1aq2l
++xyxM7EcwKBgBqkdaWzF0Pntn+upHJUew3Tw6wnIBBp6fb5LUgtoh+zeCJQWUXw
KtZehS3hcYU5r+smes+CqDn7GJq8oXXDJ28VUTF6CN1lMihm4oURHslslIUCfTjy
nwlNlkg4on2IS55bmTXr0wbFGqwMEmgOfoBBDHDI2DcVXJyk8anYLSV5AoGAfOPB
EN7Xf3Q3/iD136JBbJ27DzasaTqvg3dRzrqvpM3b/MxKv3kH4doN8/Lrk0eMnHL3
vZI79FGmUbs8qhT2+3R642EhMGnWOdBxvEvcRGxR7kTIyIwt06dTNkOUf0zFUnzf
9PS2RgKB0D7Ad87eVfqjL5C/U43l+6idozNN9XkCgYBl2eriDL0frjxb+MXocZaC
mMEprkJDs6ZCIPVly3BJ0V975mvsgfieWE2IOxkDfBarMzZ5j1gjpzFXfesIFTks
QcBVisi2ELEpN7I7wuC7vL8VrqlU+GNIP+ga8No63SAJgJod7vKRjuoVgvd1hyGL
rboXGy8lAuBZQ91J77O1dA==
-----END PRIVATE KEY-----
"""

private let wrongCACertificatePEM = """
-----BEGIN CERTIFICATE-----
MIIDDDCCAfSgAwIBAgIUVIRS0sjDpuL6v04JCUKuGe+FJX8wDQYJKoZIhvcNAQEL
BQAwJjEkMCIGA1UEAwwbSXNpcyBzeW50aGV0aWMgdW5yZWxhdGVkIENBMB4XDTI2
MTIwNzA3MDYzM1oXDTQ2MTIwMjA3MDYzM1owJjEkMCIGA1UEAwwbSXNpcyBzeW50
aGV0aWMgdW5yZWxhdGVkIENBMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKC
AQEAs8q5NfjkxYWCpxrTe+z+BQT6RJDM8F3DV+c7EYEaNmadlyFLcKeVsm554W02
sas1Ggsh2MPfDCji46PKjnq5OUocrK+W1REjGRYQQlJqpab70h4yAHn1qWqXZW67
vZ7f9UJlssNFGTxgXl0JNln3j9demS2P2AUYO4nt1xsCctemA6wyQEiJUvTmVeG1
wrVqSVDP/77sGtCllO3rMhv8u9Sf5NgYGg6z2Pvf/07u9P0R8tZmF5B1vlY9JGEf
uWqPMN0NSc7eBBcT+8JnC1InuE5knlxNSvTk3vHe7krDsl0u+pZO1axsYsv7HAIB
0QNU6hDKdxekT/vDThJWrbtWqQIDAQABozIwMDAdBgNVHQ4EFgQUCBzi4ylQ3f6n
otkCPpR/s9zsSVUwDwYDVR0TAQH/BAUwAwEB/zANBgkqhkiG9w0BAQsFAAOCAQEA
hif5EUtEtyT7OP1EiVFFrf8OuJ9xMSCKO1jiYgGXx/Nu2h+oX5XoDjJCMFlVQxIh
VVaT17rZGOJMv6orWYayKrwvJBDRp0FptPC0bTi8pCgmgJe/gjduNfp5KPPTANDg
Ovv6/dcjAIwaRMME0PuIhRNeEHaqkCDhstUu0YM8HY3InH0goEXinPxbUBFw2844
qPQdLvMR2ZKBhVWoqP8sscEYOkrmyCowE2WYwSrQ6iuknxw1u9V2YyO8QR1tW7G1
ihdedEDpLpzT5H8d2rLUC+vrvs4pNgCiEBh2Gdk4YLy6RtSaKADOpAGA9sQd6Z/K
F2kKHbqgno05kYEie91eGA==
-----END CERTIFICATE-----
"""
