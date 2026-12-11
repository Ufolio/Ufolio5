import Foundation

registerSmokeTests()
registerTabListTests()
registerAddressInputTests()
registerSupportTests()
registerBlockerTests()
registerTabSleepTests()
registerFeatureTests()
registerHeadStartTests()
registerAddressExtraTests()
registerLivePackTests()
registerSyncTests()
registerPrivacyReportTests()

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
