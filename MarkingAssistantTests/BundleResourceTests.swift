import XCTest
@testable import MarkingAssistant

/// The policy documents are read from the bundle. A missing resource does not
/// crash — the Settings row quietly says "not available in this build" — which
/// is exactly the kind of silent compliance failure a test should catch.
final class BundleResourceTests: XCTestCase {
    func testPolicyDocumentsAreBundled() {
        for name in ["PrivacyPolicy", "TermsOfUse", "HowMarkingWorks"] {
            XCTAssertNotNil(
                Bundle.main.url(forResource: name, withExtension: "md"),
                name + ".md must ship in the app bundle"
            )
        }
    }
}
