import Testing

@testable import NodexCore

/// The import must save the address, port and user that OpenSSH would use, or say that it cannot.
struct SSHConfigImportPolicyTests {
    private func host(_ alias: String, in raw: String) throws -> SSHConfigHostCandidate {
        try #require(SSHConfigImportPolicy.parse(raw).first(where: { $0.alias == alias }))
    }

    @Test(arguments: [
        "Port=2222\nHostName=192.0.2.5\nUser=deploy",
        "Port = 2222\nHostName = 192.0.2.5\nUser = deploy",
        "port\t2222\nHOSTNAME \"192.0.2.5\"\nUser 'deploy' # on call",
        "Port= \"2222\"\r\nHostName =192.0.2.5\r\nUser deploy\r\n",
    ])
    func everySpellingOfASettingIsRead(_ settings: String) throws {
        let web = try host("web", in: "Host=web\n" + settings)
        #expect(web.hostname == "192.0.2.5")
        #expect(web.port == 2222)
        #expect(web.username == "deploy")
        #expect(web.issue == nil)
    }

    @Test func aHostLineWithAnEqualsSignStartsItsOwnBlock() throws {
        let raw = "Host web\nHostName 192.0.2.5\nHost=db\nHostName 192.0.2.6\nPort 2200"
        #expect(try host("web", in: raw).port == 22)
        #expect(try host("web", in: raw).hostname == "192.0.2.5")
        #expect(try host("db", in: raw).hostname == "192.0.2.6")
    }

    @Test func quotesAndCommentsFollowTheWordRules() throws {
        let web = try host("web", in: "Host web # main\nUser CORP\\ops\nIdentityFile \"~/.ssh/my keys/a#b\"")
        #expect(web.username == "CORP\\ops")
        #expect(web.identityFile == "~/.ssh/my keys/a#b")
        #expect(SSHConfigImportPolicy.parse("Host web # main").count == 1)
    }

    @Test(arguments: ["Port 99999", "Port 0", "Port ssh2", "Port", "Port = = 22", "HostName \"192.0.2.5", "HostName %r.example.com", "User \"\""])
    func anUnreadableValueStopsTheImportInsteadOfFallingBack(_ setting: String) throws {
        let raw = "Host web\n\(setting)\nHost *\nUser ops"
        let web = try host("web", in: raw)
        #expect(web.issue == .unreadableSetting)
        #expect(web.previewText.hasPrefix("Cannot be added"))
        let plan = SSHConfigImportPolicy.plan(candidates: [web], saved: [], isDemoMode: false)
        #expect(plan.additions.isEmpty)
    }

    @Test func theFirstValueWinsAndMatchBlocksStayOut() throws {
        let raw = """
        Host web
          User deploy
          User second
        Match host web
          HostName 192.0.2.66
          Port 2200
        Match all
          User root
          Port 2222
        """
        let contents = SSHConfigImportPolicy.read(raw)
        #expect(contents.hosts.count == 1)
        #expect(contents.hosts.first?.username == "deploy")
        #expect(contents.hosts.first?.hostname == "web")
        #expect(contents.hosts.first?.port == 2222)
        #expect(contents.ignoredMatchBlocks == 1)
        #expect(contents.notice == "1 Match block was not applied.")
        #expect(SSHConfigImportPolicy.read("Include conf.d/*\nHost web").notice == "Include files were not read.")
        #expect(SSHConfigImportPolicy.read("Host web").notice == nil)
    }

    @Test func blocksForOneAliasBecomeOneHost() {
        let hosts = SSHConfigImportPolicy.parse("Host web db\nUser ops\nHost web\nHostName 192.0.2.5\nPort 2222")
        #expect(hosts.map(\.alias) == ["web", "db"])
        #expect(hosts.first?.hostname == "192.0.2.5")
        #expect(hosts.first?.username == "ops")
        #expect(hosts.last?.port == 22)
    }

    @Test func sharedSettingsReachTheHostsTheyMatch() throws {
        let raw = """
        IdentityFile ~/.ssh/shared
        Host web
          HostName %h.example.com
        Host db
          User postgres
        Host w?b *.internal !db
          Port 2222
        Host *
          User ops
          Port 2200
        """
        let web = try host("web", in: raw)
        #expect(web.hostname == "web.example.com")
        #expect(web.username == "ops")
        #expect(web.port == 2222)
        #expect(web.identityFile == "~/.ssh/shared")
        #expect(web.previewText == "ops@web.example.com:2222 \u{00B7} key file ~/.ssh/shared not imported")
        let db = try host("db", in: raw)
        #expect(db.username == "postgres")
        #expect(db.port == 2200)
    }

    @Test func aHostWithoutAUserNameIsNamedAndNotAdded() throws {
        let web = try host("web", in: "Host web\nHostName 192.0.2.5")
        #expect(web.issue == .missingUser)
        #expect(web.previewText.contains("Add a User line"))
    }

    @Test func aHostBehindAProxyIsNotAddedUnlessTheProxyIsOff() throws {
        let raw = """
        Host near
          ProxyJump none
        Host far
          ProxyCommand ssh -W %h:%p gate
        Host *
          User ops
          ProxyJump gate.example.com
        """
        #expect(try host("near", in: raw).issue == nil)
        #expect(try host("far", in: raw).usesProxyCommand)
        #expect(try host("far", in: raw).issue == .needsProxy)
        let other = try host("other", in: raw + "\nHost other")
        #expect(other.previewText == "Cannot be added: it needs ProxyJump gate.example.com, which Nodex does not support.")
    }

    @Test func theSummarySaysWhatWasLeftOut() {
        let raw = "Host a\nIdentityFile ~/.ssh/a\nLocalForward 8080 localhost:80\nHost b\nProxyJump gate\nHost *\nUser ops"
        let plan = SSHConfigImportPolicy.plan(candidates: SSHConfigImportPolicy.parse(raw), saved: [], isDemoMode: false)
        #expect(plan.additions.map(\.candidate.alias) == ["a"])
        let message = plan.summary.message
        #expect(message.contains("rejected 1 (1 behind a jump host or proxy, which Nodex does not support)."))
        #expect(message.contains("Add a password or key"))
        #expect(message.contains("Key files were not imported for 1 host."))
        #expect(message.contains("Local forwards were not imported for 1 host."))
    }
}
