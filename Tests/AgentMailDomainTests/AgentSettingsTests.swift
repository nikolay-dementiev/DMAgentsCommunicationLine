import AgentMailDomain
import Foundation
import Testing

private func document(_ edit: (inout [String: Any]) -> Void = { _ in }) -> Data {
  var doc: [String: Any] = [
    "version": 1, "agent": "a", "family": "fam", "mode": "dual", "state_dir": "/tmp/state",
    "file": [
      "format": "markdown-headers", "arrow": "->", "mailbox": "/tmp/m.md", "role": "ALPHA",
      "seen": "/tmp/ALPHA.seen", "lock": "/tmp/m.lock",
    ],
    "commline": [
      "binary": "/tmp/commline", "store": "/tmp/store", "principal_id": "pid-a",
      "token_file": "/tmp/a.token",
    ],
    "peers": [["name": "b", "role": "BETA", "principal_id": "pid-b", "mode": "commline"]],
  ]
  edit(&doc)
  return (try? JSONSerialization.data(withJSONObject: doc)) ?? Data()
}

private func rejects(_ edit: (inout [String: Any]) -> Void) -> Bool {
  (try? AgentSettings.parse(document(edit))) == nil
}

@Suite struct AgentSettingsTests {
  @Test func validDocumentParsesEveryField() throws {
    let s = try AgentSettings.parse(document())
    #expect(s.agent == "a" && s.family == "fam", "identity")
    #expect(s.mode == .dual, "mode")
    #expect(s.stateDir == "/tmp/state", "state dir")
    #expect(s.file?.role == "ALPHA" && s.file?.lock == "/tmp/m.lock", "file channel")
    #expect(s.commline?.principalID == "pid-a", "commline channel")
    #expect(
      s.peers == [Peer(name: "b", role: "BETA", principalID: "pid-b", mode: .commline)], "peers")
    #expect(s.configuredChannels == [.file, .commline], "both channels are set up")
  }

  @Test func nullChannelBlocksMeanNotSetUp() throws {
    let s = try AgentSettings.parse(document { $0["commline"] = NSNull() })
    #expect(s.commline == nil, "null commline block")
    #expect(s.configuredChannels == [.file], "only the file channel")
  }

  @Test func arrowDefaultsToAsciiAndAcceptsTheUnicodeArrow() throws {
    let ascii = try AgentSettings.parse(
      document { doc in
        var f = doc["file"] as? [String: Any] ?? [:]
        f.removeValue(forKey: "arrow")
        doc["file"] = f
      })
    #expect(ascii.file?.arrow == "->", "default arrow")
    let uni = try AgentSettings.parse(
      document { doc in
        var f = doc["file"] as? [String: Any] ?? [:]
        f["arrow"] = "→"
        doc["file"] = f
      })
    #expect(uni.file?.arrow == "→", "unicode arrow kept")
  }

  @Test func unknownExtraFieldsAreIgnored() throws {
    let s = try AgentSettings.parse(document { $0["future"] = ["x": 1] })
    #expect(s.agent == "a", "extra top-level field does not matter")
  }

  @Test func peerWithoutModeOrIdentitiesIsAccepted() throws {
    let s = try AgentSettings.parse(
      document { $0["peers"] = [["name": "c", "role": NSNull()]] })
    #expect(s.peers == [Peer(name: "c", role: nil, principalID: nil, mode: nil)], "peer parsed")
  }

  @Test func aPeerWithAnUnknownModeRejectsTheDocumentSoItIsReportedAndNotRoutedToFile() {
    #expect(
      rejects { $0["peers"] = [["name": "c", "mode": "comline"]] }, "a mistyped peer mode")
  }

  @Test func faultsRejectTheWholeDocument() {
    #expect(rejects { $0["version"] = 2 }, "version 2")
    #expect(rejects { $0.removeValue(forKey: "version") }, "no version")
    #expect(rejects { $0["mode"] = "Dual" }, "unknown mode")
    #expect(rejects { $0["mode"] = 3 }, "wrong type for mode")
    #expect(rejects { $0["state_dir"] = "relative/dir" }, "relative state dir")
    #expect(rejects { $0.removeValue(forKey: "agent") }, "missing agent")
    #expect(rejects { $0["family"] = "" }, "empty family")
    #expect(rejects { $0["peers"] = "x" }, "peers not an array")
    #expect(
      rejects { $0["peers"] = [["name": "b"], ["name": "b"]] }, "duplicate peer names")
  }

  @Test func faultsInAChannelBlockRejectTheDocument() {
    for key in ["format", "mailbox", "role", "seen", "lock"] {
      #expect(
        rejects { doc in
          var f = doc["file"] as? [String: Any] ?? [:]
          f.removeValue(forKey: key)
          doc["file"] = f
        }, "file.\(key) missing")
    }
    for key in ["binary", "store", "principal_id", "token_file"] {
      #expect(
        rejects { doc in
          var c = doc["commline"] as? [String: Any] ?? [:]
          c.removeValue(forKey: key)
          doc["commline"] = c
        }, "commline.\(key) missing")
    }
    #expect(
      rejects { doc in
        var f = doc["file"] as? [String: Any] ?? [:]
        f["mailbox"] = "relative.md"
        doc["file"] = f
      }, "relative mailbox path")
    #expect(
      rejects { doc in
        var f = doc["file"] as? [String: Any] ?? [:]
        f["format"] = "plain"
        doc["file"] = f
      }, "unknown mailbox format")
    #expect(
      rejects { doc in
        var f = doc["file"] as? [String: Any] ?? [:]
        f["arrow"] = "=>"
        doc["file"] = f
      }, "unknown arrow")
  }

  @Test func notJSONIsRejected() {
    #expect((try? AgentSettings.parse(Data("nope".utf8))) == nil, "garbage")
    #expect((try? AgentSettings.parse(Data("[1]".utf8))) == nil, "not an object")
    #expect((try? AgentSettings.parse(Data())) == nil, "empty")
  }

  @Test func aPeerFamilyIsReadAndAMissingOneStaysEmpty() throws {
    let settings = try AgentSettings.parse(
      document {
        $0["peers"] = [["name": "b", "family": "other", "mode": "commline"], ["name": "c"]]
      })
    #expect(settings.peers.map(\.family) == ["other", nil], "the family of a peer, or none")
  }

  @Test func theSameNameInTwoFamiliesIsTwoPeers() throws {
    let settings = try AgentSettings.parse(
      document {
        $0["peers"] = [
          ["name": "b", "family": "fam"], ["name": "b", "family": "other", "mode": "commline"],
        ]
      })
    #expect(settings.peers.count == 2, "two peers that share a name and not a family")
  }

  @Test func aRepeatedFamilyAndNameIsRefused() {
    #expect(
      rejects {
        $0["peers"] = [
          ["name": "b", "family": "other", "mode": "commline"],
          ["name": "b", "family": "other", "mode": "commline"],
        ]
      },
      "one peer written twice")
    #expect(
      rejects { $0["peers"] = [["name": "b", "family": 5]] }, "a family that is not text")
    #expect(rejects { $0["peers"] = [["name": "b", "family": ""]] }, "an empty family")
  }

  @Test func aPeerOfAnotherFamilyMustBeReachedThroughCommline() {
    #expect(
      rejects { $0["peers"] = [["name": "c", "family": "other", "mode": "file"]] },
      "another family shares no mailbox file")
    #expect(
      rejects { $0["peers"] = [["name": "c", "family": "other", "mode": "dual"]] },
      "dual would write a file copy")
    #expect(
      rejects { $0["peers"] = [["name": "c", "family": "other"]] },
      "a missing mode defaults to the file")
    #expect(
      !rejects { $0["peers"] = [["name": "c", "family": "other", "mode": "commline"]] },
      "commline is the one way")
    #expect(
      !rejects { $0["peers"] = [["name": "c", "family": "fam", "mode": "file"]] },
      "a peer of the own family may still use the file")
  }

  @Test func aPeerOfAnotherFamilyKeepsNoRoleAndIsForeign() throws {
    let settings = try AgentSettings.parse(
      document {
        $0["peers"] = [
          ["name": "c", "family": "other", "mode": "commline", "role": "BETA"],
          ["name": "d", "family": "fam", "role": "GAMMA"], ["name": "e", "role": "DELTA"],
        ]
      })
    #expect(
      settings.peers.map(\.role) == [nil, "GAMMA", "DELTA"], "only the own family has a role")
    #expect(settings.peers.map(settings.isForeign) == [true, false, false], "foreign or not")
  }
}
