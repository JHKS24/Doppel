import AndroidRelayCore
import Foundation

enum ProductPolicyLoadState: Equatable { case missing, loaded, invalid }
struct ProductPolicySnapshotCache {
    private(set) var state: ProductPolicyLoadState = .missing
    private var encoded: Data?
    private var decoded: ProductPolicy?
    private let decode: (Data) throws -> ProductPolicy

    init(
        decode: @escaping (Data) throws -> ProductPolicy = {
            try JSONDecoder().decode(ProductPolicy.self, from: $0)
        }
    ) {
        self.decode = decode
    }

    mutating func policy(from data: Data?) -> ProductPolicy? {
        guard data != encoded else { return decoded }
        encoded = data
        guard let data else {
            state = .missing
            decoded = nil
            return nil
        }
        do {
            decoded = try decode(data)
            state = .loaded
        } catch {
            decoded = nil
            state = .invalid
        }
        return decoded
    }
}
