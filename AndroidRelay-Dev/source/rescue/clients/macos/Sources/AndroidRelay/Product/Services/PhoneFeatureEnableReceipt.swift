import AndroidRelayCore

enum PhoneFeatureSetupError: Error {
  case statusUnavailable(failedFeatures: Set<ProductFeature>)
}
import Foundation

struct PhoneFeatureEnableReceipt: Codable, Equatable, Sendable {
  enum Outcome: String, Codable, Sendable { case enabled, alreadyEnabled }
  let feature: ProductFeature
  let enabled: Bool
  let outcome: Outcome
}
