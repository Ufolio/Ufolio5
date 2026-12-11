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
registerLibraryTests()
registerForceFieldStatsTests()

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
