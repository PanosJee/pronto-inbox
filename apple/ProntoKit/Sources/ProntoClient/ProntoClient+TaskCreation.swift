import Foundation
import ProntoModels

public extension ProntoClient {
    func taskCreationOptions(workspaceId: String? = nil) async throws -> TaskCreationOptions {
        let query = workspaceId.map { [URLQueryItem(name: "workspaceId", value: $0)] } ?? []
        return try await withTaskCreationErrors { try await get("task-creation", query: query) }
    }

    func createTask(_ request: CreateTaskRequest) async throws -> CreateTaskResult {
        try await withTaskCreationErrors { try await post("tasks", body: request) }
    }

    private func withTaskCreationErrors<Value>(_ operation: () async throws -> Value) async throws -> Value {
        do {
            return try await operation()
        } catch let ProntoClientError.httpError(status, body) where status == 503 {
            switch (try? ProntoJSON.decoder().decode(APIError.self, from: body))?.error {
            case "paseo_unavailable": throw ProntoClientError.paseoSetupRequired
            case "paseo_offline": throw ProntoClientError.paseoOffline
            default: throw ProntoClientError.httpError(status: status, body: body)
            }
        }
    }
}
