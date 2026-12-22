import Foundation
import Testing
@testable import KiriKit

@Suite("Remote locations")
struct RemoteLocationTests {
    @Test("host:/path is on a host, and only with a path from / or ~", arguments: [
        ("myhost:/etc/hosts", "myhost", "/etc/hosts"),
        ("erik@my-host:~/site", "erik@my-host", "~/site"),
        ("host:~", "host", "~"),
        ("host:/", "host", "/"),
        // (Where ".." leads only the host knows: "c" can be a link.)
        ("host:/a//b/./c/../d/", "host", "/a/b/c/../d"),
        ("host:/../..", "host", "/../.."),
        ("host:~/../x", "host", "~/../x"),
        ("a@[fe80::1]:/x", "a@fe80::1", "/x"),
        ("[::1]:/x", "::1", "/x"),
        ("host:/a:b", "host", "/a:b"),
    ])
    func parses(text: String, host: String, path: String) throws {
        let location = try #require(RemoteLocation(text))
        #expect(location.host == host)
        #expect(location.path == path)
        #expect(RemoteLocation(location.description) == location)
        #expect(RemoteLocation(url: location.url) == location)
    }

    @Test("Files, lines, web addresses and options are not on a host", arguments: [
        "notes.md:12", "notes.md:12:4", "https://example.com/a", "file:///etc", "/etc/hosts", "a/b:/c", "host:file", "host:",
        ":/x", "-oProxyCommand=x:/y", "me@-x:/y", "a b:/c", "$(x):/c", "a;b:/c", "a@b@c:/d", "@host:/x", "[host]:/x", "host:~erik/x",
    ])
    func refuses(text: String) { #expect(RemoteLocation(text) == nil) }

    @Test func urls() throws {
        for path in ["/", "/a b/ü%20#?.txt", "~", "~/ö & co", "/a;b=c"] {
            for host in ["my_host", "me@h.example.com", "fe80::1%en0".replacingOccurrences(of: "%en0", with: "")] {
                let location = try #require(RemoteLocation(host: host, path: path))
                #expect(RemoteLocation(url: location.url) == location)
                #expect(!location.url.isFileURL)
            }
        }
        let folder = try #require(RemoteLocation("h:/srv/www"))
        #expect(folder.url.appendingPathComponent("a b.txt") == folder.child("a b.txt")?.url)
        #expect(folder.url.appendingPathComponent("x").deletingLastPathComponent().path == "/srv/www")
        #expect(RemoteLocation(url: URL(fileURLWithPath: "/etc")) == nil)
        #expect(RemoteLocation(url: try #require(URL(string: "kiri-remote://zz/etc"))) == nil)
    }

    @Test func namesAndParents() throws {
        let file = try #require(RemoteLocation("me@web:/srv/site/index.html"))
        #expect(file.name == "index.html")
        #expect(file.hostName == "web")
        #expect(file.parent.path == "/srv/site")
        #expect(RemoteLocation("web:/a")?.parent.path == "/")
        #expect(RemoteLocation("web:/")?.parent.path == "/")
        #expect(RemoteLocation("web:/")?.name == "web")
        #expect(RemoteLocation("web:~/a")?.parent.path == "~")
        #expect(RemoteLocation("web:/")?.child("etc")?.path == "/etc")
    }

    @Test func quoting() {
        #expect(ShellQuote.quote("a b") == "'a b'")
        #expect(ShellQuote.quote("it's; rm -rf $HOME `x`") == "'it'\\''s; rm -rf $HOME `x`'")
    }
}

@Suite("Hosts of an ssh configuration")
struct SSHConfigHostsTests {
    @Test func names() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-config-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("conf.d"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try """
        # Host commented
        Include conf.d/*
        Host web db1  # the servers
          HostName 10.0.0.1
        host=mail
        Host = "quoted name" plain
        Host *.example.com !not one?
        HOST web last
        Host -oProxyCommand=evil
        Include config
        """.write(to: folder.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        try "Host b-extra\n".write(to: folder.appendingPathComponent("conf.d/2"), atomically: true, encoding: .utf8)
        try "Host a-extra\r\n  User me\r\n".write(to: folder.appendingPathComponent("conf.d/1"), atomically: true, encoding: .utf8)
        // (It includes itself, which ends.)
        #expect(SSHConfigHosts.names(in: folder.appendingPathComponent("config"))
            == ["a-extra", "b-extra", "web", "db1", "mail", "plain", "last"])
        #expect(SSHConfigHosts.names(in: folder.appendingPathComponent("none")).isEmpty)
    }
}

@Suite("Questions of ssh")
struct SSHPromptTests {
    @Test func hostKey() {
        let prompt = SSHPrompt("""
        The authenticity of host 'h (10.0.0.1)' can't be established.
        ED25519 key fingerprint is SHA256:J4mLFGa5g5LH1gGtwCsEQAttMnBkyEaxKZ3H/OhMT8Y.
        This key is not known by any other names.
        Are you sure you want to continue connecting (yes/no/[fingerprint])? 
        """)
        #expect(prompt.kind == .hostKey(fingerprint: "SHA256:J4mLFGa5g5LH1gGtwCsEQAttMnBkyEaxKZ3H/OhMT8Y"))
        #expect(!prompt.canBeRemembered && !prompt.isSecret)
    }

    @Test("Only passwords and passphrases may be remembered", arguments: [
        ("Enter passphrase for key '/Users/me/.ssh/id_ed25519': ", SSHPrompt.Kind.passphrase(key: "/Users/me/.ssh/id_ed25519"), true),
        ("me@host's password: ", .password(account: "me@host"), true),
        ("(me@host) Password: ", .password(account: "me@host"), true),
        ("(me@host) Password for me@host:", .password(account: "me@host"), true),
        ("(me@host) Verification code: ", .code, false),
        ("(me@host) Password + one-time code: ", .code, false),
        ("(me@host) One-time password (OATH) for `me': ", .code, false),
        ("(me@host) Duo two-factor login for me\n\nPasscode or option (1-2): ", .code, false),
        ("Enter PIN for ED25519-SK key /Users/me/.ssh/id_sk: ", .code, false),
        ("(me@host) Enter passphrase for key '/Users/me/.ssh/id_ed25519': ", .code, false),
        ("(me@host) Are you sure (yes/no)? ", .code, false),
    ])
    func kinds(text: String, kind: SSHPrompt.Kind, remembered: Bool) {
        let prompt = SSHPrompt(text)
        #expect(prompt.kind == kind)
        #expect(prompt.canBeRemembered == remembered)
        #expect(prompt.isSecret)
    }

    @Test func noticeAndCleaning() {
        #expect(SSHPrompt("Confirm user presence for key ED25519-SK", hint: "none").kind == .notice)
        #expect(SSHPrompt.cleaned("a\u{1B}[31mb\u{07}\nc\r\n") == "a[31mb\nc")
        #expect(SSHPrompt.cleaned(String(repeating: "x", count: 10_000)).count == SSHPrompt.limit)
    }

    @Test func failures() {
        let changed = "@@@\n@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @\n@@@\nOffending key in x:1"
        #expect(SSHFailure(ChannelEnd(status: 255, message: changed)) == .hostKeyChanged(changed))
        #expect(SSHFailure(ChannelEnd(status: 1, message: "subsystem request failed on channel 0")) == .noSFTP)
        #expect(SSHFailure(ChannelEnd(status: 255, message: "ssh: connect to host h port 22: Connection refused\r\n"))
            == .other("ssh: connect to host h port 22: Connection refused"))
    }

    @Test("Options of Kiri come after those of a test and before the host")
    func arguments() {
        let command = SSHCommand(options: ["-F", "x"], environment: [:], controlFolder: URL(fileURLWithPath: "/tmp/k"))
        let sftp = command.arguments(for: .sftp, on: "me@h")
        #expect(sftp.prefix(2) == ["-F", "x"])
        #expect(sftp.suffix(4) == ["-s", "--", "me@h", "sftp"])
        #expect(command.arguments(for: .command("sh"), on: "h").suffix(3) == ["--", "h", "sh"])
        // A socket's path, with what ssh adds to it, has to fit in 104 bytes.
        let folder = "/private/var/folders/xx/yyyyyyyyyyyyyyyyyyyyyyyyyyyyyy/T/kiri-ssh"
        let long = SSHCommand(environment: [:], controlFolder: URL(fileURLWithPath: folder))
        #expect(long.controlPath(for: String(repeating: "h", count: 200)).utf8.count + 17 < 104)
        #expect(long.controlPath(for: "a") != long.controlPath(for: "b"))
    }
}
