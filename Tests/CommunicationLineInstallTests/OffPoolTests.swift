import Testing

struct OffPoolTests {
  /// On a thread that lost the task of the test, a failed expectation is recorded for no test,
  /// and the test that started the work reads as passed.
  @Test func test_whatTheWorkRecords_belongsToTheTestThatStartedIt() async {
    let name = await offPool { Test.current?.name }

    #expect(name != nil, "the work knows which test runs it")
  }
}
