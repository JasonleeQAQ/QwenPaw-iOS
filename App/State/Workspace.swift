import Foundation
import Observation

@MainActor @Observable
final class Workspace {
    let api: APIClient
    init(api: APIClient) { self.api = api }
    func shutdown() {}
}
