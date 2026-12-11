import AgentMailDomain
import Testing

@Suite struct ChannelIDTests {
  @Test func rawValuesAreTheNamesUsedInDocuments() {
    #expect(ChannelID.file.rawValue == "file", "file channel is named file in every document")
    #expect(
      ChannelID.commline.rawValue == "commline", "commline channel is named commline in documents")
    #expect(ChannelID.allCases.count == 2, "only two channels exist in version 1")
  }
}
