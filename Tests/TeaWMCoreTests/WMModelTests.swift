import Testing
import TeaWMCore

@Suite struct WMModelTests {
    @Test func placeholderModelHasNineWorkspaces() {
        #expect(WMModel.workspaceCount == 9)
        #expect(WMModel() == WMModel())
    }
}
