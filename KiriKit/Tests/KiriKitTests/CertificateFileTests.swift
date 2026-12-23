import Foundation
import Testing
@testable import KiriKit

/// Certificates and a provisioning profile made for these tests with
/// openssl. (Their keys are in no file.)
@Suite struct CertificateFileTests {
    private static let rsa = """
    MIIDHTCCAgWgAwIBAgIJANOp9Y2d8dsoMA0GCSqGSIb3DQEBCwUAMDQxEzARBgNVBAMMCkhvbmV5IFRlc3QxEDAOBgNVBAoMB0hpdmUgQUIxCzAJBgNVBAYTAlNFMB4XDTI2MTIyMzA5
    MjcwM1oXDTM2MTIyMDA5MjcwM1owNDETMBEGA1UEAwwKSG9uZXkgVGVzdDEQMA4GA1UECgwHSGl2ZSBBQjELMAkGA1UEBhMCU0UwggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIB
    AQC8yFjMyZMbi+X+q1JwPJy/k/CeHJan8o1DqiNb4zYFUsHVMSYpZ5rNGLyEgSFFKc6LKzEiEVFBf7o2xIqNVzGU3GeCmX9o7AGy8V4GAa62Pz4X2w/VqlNUzrz8znMpZgI6fm3dk0Xn
    kReqrNUPiQyTPaoZx1xSS27ZYXCaGtPjIBVnyQBu+PsPTk45mN4D5ctIcyWFB2mvgemDE6f3x1VvKXSRb28RNz2e/bFN+0aatp8UNAnSzC9JSKvmPgZPVP28BTZlKDFssC6O+lqFim0O
    fsjlK7qWAhRKvwp7a4CX336yqCY37xPFoCfJb/pSl5kHWYFx5A03s74j1ronKojDAgMBAAGjMjAwMB0GA1UdEQQWMBSCDGhpdmUuZXhhbXBsZYcECgAAATAPBgNVHRMBAf8EBTADAQH/
    MA0GCSqGSIb3DQEBCwUAA4IBAQAVOgngNCMYH/UlToabe671qxfYnAOzx+WLc3/BNJY6c52NZuHsojOBtKez2h80wS93AxoPZJ6ryg7TthkPXpreMfpxZqxbjBxkOFP26Cu+ss5GjyUy
    ergcQSs36jeE3DzanyjYeCio+O8zFDaYNqLYKmq87Ce0wFSoziDADpAxocF0kta5VlsNmZ2m+46vxiueYEWHMmUynzF8vY+diujTYpu7NuYtirAPM5BUa1CbFniEHU/UM7eP7F7ePU9v
    A2kZB1rJ3RV3LRK22i9etulgojlbWHJ8vZrvco3OwdJ5eliRdTCUygJFoPFECu3z0du6J+g46UovlCXxOQpSiFsT
    """
    private static let profile = """
    MIAGCSqGSIb3DQEHAqCAMIACAQExDTALBglghkgBZQMEAgEwgAYJKoZIhvcNAQcBoIAkgASCBb48P3htbCB2ZXJzaW9uPSIxLjAiIGVuY29kaW5nPSJVVEYtOCI/Pgo8IURPQ1RZUEUg
    cGxpc3QgUFVCTElDICItLy9BcHBsZS8vRFREIFBMSVNUIDEuMC8vRU4iICJodHRwOi8vd3d3LmFwcGxlLmNvbS9EVERzL1Byb3BlcnR5TGlzdC0xLjAuZHRkIj4KPHBsaXN0IHZlcnNp
    b249IjEuMCI+CjxkaWN0PgoJPGtleT5DcmVhdGlvbkRhdGU8L2tleT4KCTxkYXRlPjIwMjYtMDEtMDJUMDA6MDA6MDBaPC9kYXRlPgoJPGtleT5EZXZlbG9wZXJDZXJ0aWZpY2F0ZXM8
    L2tleT4KCTxhcnJheT4KCQk8ZGF0YT4KCQlNSUlCTkRDQjJnSUpBS2RlaU9KVTFkYTlNQW9HQ0NxR1NNNDlCQU1DTUNJeEVUQVBCZ05WQkFvTUNGTnQKCQl3NlZzWVc1a01RMHdDd1lE
    VlFRTERBUkNaV1Z6TUI0WERUSTJNVEl5TXpBNU1qWXpNRm9YRFRJM01ERXkKCQlNakE1TWpZek1Gb3dJakVSTUE4R0ExVUVDZ3dJVTIzRHBXeGhibVF4RFRBTEJnTlZCQXNNQkVKbFpY
    TXcKCQlXVEFUQmdjcWhrak9QUUlCQmdncWhrak9QUU1CQndOQ0FBU00wUjBYRUxFUHhzVklpbXg0MmJGRk9WQlMKCQlsdDZheU5XdDIzMHcxbmtIVnEvTWhsUzJzWlBHaG5vTEpFd2pU
    RWI4OEpsMjZWOUVNZkczSys1L1FMTnIKCQlNQW9HQ0NxR1NNNDlCQU1DQTBrQU1FWUNJUUNFRUNIbXpIU29VNFU2WmZUZ0NocnJ2VitGL3hWR1lJT3oKCQlrdXdrUGRJU2t3SWhBS0Vh
    bldiTDhZUHJtUm96Nmd2VTdKeGFRcm52M0dlcVVoc0tWS2UyNTNYTwoJCTwvZGF0YT4KCTwvYXJyYXk+Cgk8a2V5PkVudGl0bGVtZW50czwva2V5PgoJPGRpY3Q+CgkJPGtleT5jb20u
    YXBwbGUuYXBwbGljYXRpb24taWRlbnRpZmllcjwva2V5PgoJCTxzdHJpbmc+QUJDREUxMjM0NS5jb20uZXhhbXBsZS5oaXZlPC9zdHJpbmc+CgkJPGtleT5jb20uYXBwbGUuc2VjdXJp
    dHkuYXBwLXNhbmRib3g8L2tleT4KCQk8dHJ1ZS8+CgkJPGtleT5rZXljaGFpbi1hY2Nlc3MtZ3JvdXBzPC9rZXk+CgkJPGFycmF5PgoJCQk8c3RyaW5nPkFCQ0RFMTIzNDUuKjwvc3Ry
    aW5nPgoJCTwvYXJyYXk+Cgk8L2RpY3Q+Cgk8a2V5PkV4cGlyYXRpb25EYXRlPC9rZXk+Cgk8ZGF0ZT4yMDI3LTAxLTAyVDAwOjAwOjAwWjwvZGF0ZT4KCTxrZXk+TmFtZTwva2V5PgoJ
    PHN0cmluZz5IaXZlIERldmVsb3BtZW50PC9zdHJpbmc+Cgk8a2V5PlBsYXRmb3JtPC9rZXk+Cgk8YXJyYXk+CgkJPHN0cmluZz5PU1g8L3N0cmluZz4KCTwvYXJyYXk+Cgk8a2V5PlBy
    b3Zpc2lvbmVkRGV2aWNlczwva2V5PgoJPGFycmF5PgoJCTxzdHJpbmc+YTwvc3RyaW5nPgoJCTxzdHJpbmc+Yjwvc3RyaW5nPgoJPC9hcnJheT4KCTxrZXk+VGVhbUlkZW50aWZpZXI8
    L2tleT4KCTxhcnJheT4KCQk8c3RyaW5nPkFCQ0RFMTIzNDU8L3N0cmluZz4KCTwvYXJyYXk+Cgk8a2V5PlRlYW1OYW1lPC9rZXk+Cgk8c3RyaW5nPkhpdmUgQUI8L3N0cmluZz4KCTxr
    ZXk+VVVJRDwva2V5PgoJPHN0cmluZz4wMDAwLTE8L3N0cmluZz4KPC9kaWN0Pgo8L3BsaXN0PgoAAAAAAACgggMhMIIDHTCCAgWgAwIBAgIJANOp9Y2d8dsoMA0GCSqGSIb3DQEBCwUA
    MDQxEzARBgNVBAMMCkhvbmV5IFRlc3QxEDAOBgNVBAoMB0hpdmUgQUIxCzAJBgNVBAYTAlNFMB4XDTI2MTIyMzA5MjcwM1oXDTM2MTIyMDA5MjcwM1owNDETMBEGA1UEAwwKSG9uZXkg
    VGVzdDEQMA4GA1UECgwHSGl2ZSBBQjELMAkGA1UEBhMCU0UwggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQC8yFjMyZMbi+X+q1JwPJy/k/CeHJan8o1DqiNb4zYFUsHVMSYp
    Z5rNGLyEgSFFKc6LKzEiEVFBf7o2xIqNVzGU3GeCmX9o7AGy8V4GAa62Pz4X2w/VqlNUzrz8znMpZgI6fm3dk0XnkReqrNUPiQyTPaoZx1xSS27ZYXCaGtPjIBVnyQBu+PsPTk45mN4D
    5ctIcyWFB2mvgemDE6f3x1VvKXSRb28RNz2e/bFN+0aatp8UNAnSzC9JSKvmPgZPVP28BTZlKDFssC6O+lqFim0OfsjlK7qWAhRKvwp7a4CX336yqCY37xPFoCfJb/pSl5kHWYFx5A03
    s74j1ronKojDAgMBAAGjMjAwMB0GA1UdEQQWMBSCDGhpdmUuZXhhbXBsZYcECgAAATAPBgNVHRMBAf8EBTADAQH/MA0GCSqGSIb3DQEBCwUAA4IBAQAVOgngNCMYH/UlToabe671qxfY
    nAOzx+WLc3/BNJY6c52NZuHsojOBtKez2h80wS93AxoPZJ6ryg7TthkPXpreMfpxZqxbjBxkOFP26Cu+ss5GjyUyergcQSs36jeE3DzanyjYeCio+O8zFDaYNqLYKmq87Ce0wFSoziDA
    DpAxocF0kta5VlsNmZ2m+46vxiueYEWHMmUynzF8vY+diujTYpu7NuYtirAPM5BUa1CbFniEHU/UM7eP7F7ePU9vA2kZB1rJ3RV3LRK22i9etulgojlbWHJ8vZrvco3OwdJ5eliRdTCU
    ygJFoPFECu3z0du6J+g46UovlCXxOQpSiFsTMYICZzCCAmMCAQEwQTA0MRMwEQYDVQQDDApIb25leSBUZXN0MRAwDgYDVQQKDAdIaXZlIEFCMQswCQYDVQQGEwJTRQIJANOp9Y2d8dso
    MAsGCWCGSAFlAwQCAaCB+jAYBgkqhkiG9w0BCQMxCwYJKoZIhvcNAQcBMBwGCSqGSIb3DQEJBTEPFw0yNjEyMjMwOTI3MDRaMC8GCSqGSIb3DQEJBDEiBCCVJwoE07MkurkbStUurt1p
    hccOoJsCUJl2Y6+jPoAxrzCBjgYJKoZIhvcNAQkPMYGAMH4wCwYJYIZIAWUDBAEqMAgGBiqFAwICCTAIBgYqhQMCAhUwCwYJYIZIAWUDBAEWMAsGCWCGSAFlAwQBAjAKBggqhkiG9w0D
    BzAOBggqhkiG9w0DAgICAIAwDQYIKoZIhvcNAwICAUAwBwYFKw4DAgcwDQYIKoZIhvcNAwICASgwDQYJKoZIhvcNAQEBBQAEggEAWNF1VXOTn9tJaVbhXe8y4+gfHXN9sJ3BtOo9ZpM2
    1OKSQ94GgWSvWGABXqTUNJ+bvK4FRcNRhnYkdCCuUeS5HmT+kJegXN4lW+uUBYUHbRElB8yzrWInMyUIIogP0V1AV0+gl0G332e8Mntb557ZW/Lwez5HTMkWE2Y+uk4axwIjAhhff0Zx
    +cdQplcvuUEYlQdRmglvbLv7abWyxp7p7vSn9LX3Dut9QvIODeQ+QoICMV13EtnvVgx8kM0E6Y7uKt73xJRt1mw8qllZyhAkShUFUV+jzolEoaycUCMX0sxldK024/Kjcg19f558LDss
    ylqtifcG663PB3FnZ5ZoOQAAAAAAAA==
    """

    private func data(_ text: String) throws -> Data { try #require(Data(base64Encoded: text, options: .ignoreUnknownCharacters)) }

    @Test func readsACertificate() throws {
        let certificate = try #require(Certificate(try data(Self.rsa)))
        #expect(certificate.name == "Honey Test" && certificate.issuerName == "Honey Test" && certificate.isSelfSigned)
        #expect(certificate.subject.map(\.name) == ["Name", "Organization", "Country"])
        #expect(certificate.key == "RSA, 2048 bits" && certificate.signature == "SHA-256 with RSA" && certificate.isAuthority)
        #expect(certificate.serial == "D3:A9:F5:8D:9D:F1:DB:28")
        #expect(certificate.names == ["hive.example", "10.0.0.1"])
        let starts = try #require(certificate.starts), expires = try #require(certificate.expires)
        #expect(expires.timeIntervalSince(starts) == 3650 * 86400)
    }

    @Test func readsAProfile() throws {
        let data = try data(Self.profile)
        let profile = try #require(ProvisioningProfile(data))
        #expect(profile.name == "Hive Development" && profile.team == "Hive AB (ABCDE12345)" && profile.devices == 2)
        #expect(profile.appID == "ABCDE12345.com.example.hive" && profile.platforms == ["OSX"])
        #expect(profile.entitlements.map(\.value) == ["ABCDE12345.com.example.hive", "Yes", "ABCDE12345.*"])
        #expect(profile.certificates.first?.name == "Småland" && profile.certificates.first?.key == "Elliptic curve, P-256")
        #expect(Certificate(data) == nil)
    }

    /// The same as one value that ends with two zeros.
    @Test func readsValuesOfUnknownLength() {
        let values = DERValue.all(in: [0x30, 0x80, 0x24, 0x80, 0x04, 1, 7, 0x04, 1, 8, 0, 0, 0, 0, 0x05, 0])
        #expect(values.map(\.tag) == [0x30, 0x05])
        #expect(values.first?.children.first?.children.map { Array($0.bytes) } == [[7], [8]])
    }

    @Test func survivesDamage() throws {
        for data in [try data(Self.rsa), try data(Self.profile)] {
            for i in stride(from: 0, to: data.count, by: 7) {
                var broken = data
                broken[i] ^= 0xFF
                _ = Certificate(broken)
                _ = ProvisioningProfile(broken)
                _ = Certificate(data.prefix(i))
            }
        }
        #expect(Certificate(Data()) == nil && ProvisioningProfile(Data([0x30, 0x80])) == nil)
    }
}
