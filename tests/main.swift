import Foundation

registerSmokeTests()
registerTabListTests()
registerAddressInputTests()
registerSupportTests()

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
