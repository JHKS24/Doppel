import Foundation

public struct ProductNotificationDetail: Codable, Sendable {
    public let id: String
    public let body: String
    public let png: Data
    public let imageStatus: V2ImageStatus?
    public init(id: String, body: String, png: Data, imageStatus: V2ImageStatus? = nil) {
        self.id = id
        self.body = body
        self.png = png
        self.imageStatus = imageStatus
    }
}
