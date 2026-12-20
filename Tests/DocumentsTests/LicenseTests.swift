import Foundation
import Testing

/// The licence of the repository and the places that must say so.
struct LicenseTests {
  @Test func test_theLicenseIsTheUnchangedMITText() throws {
    let text = try Repository.text("LICENSE")

    #expect(
      text.hasPrefix("MIT License\n\nCopyright (c) 2026 DMAgentsCommunicationLine contributors\n"),
      "the header names the licence and the holder")
    #expect(
      text.contains("Permission is hereby granted, free of charge, to any person obtaining a copy"),
      "the grant is the standard one")
    #expect(
      text.contains("THE SOFTWARE IS PROVIDED \"AS IS\", WITHOUT WARRANTY OF ANY KIND"),
      "the warranty disclaimer is the standard one")
  }

  @Test func test_theReadmeEndsItsPagesWithTheLicenseSection() throws {
    let readme = try Repository.text("README.md")
    let sections = readme.components(separatedBy: "\n## ").dropFirst()

    #expect(sections.last?.hasPrefix("License\n") == true, "License is the last section")
    #expect(readme.contains("[LICENSE](LICENSE)"), "and it links the file")
  }

  @Test func test_theReadmeSaysItHasNoTextFromAnotherProject() throws {
    let readme = try Repository.text("README.md")

    #expect(
      readme.contains("contains no text or files from\nanother project"),
      "the scan result is stated next to the licence")
  }
}
