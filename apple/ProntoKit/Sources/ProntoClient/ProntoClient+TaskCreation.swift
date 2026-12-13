import Foundation
import ProntoModels

public enum TaskCreationTarget: Hashable, Sendable {
    case project(id: String)
    case folder(path: String)
}

public extension ProntoClient {
    func taskCreationOptions(target: TaskCreationTarget? = nil) async throws -> TaskCreationOptions {
        let query: [URLQueryItem] = switch target {
        case .project(let id): [URLQueryItem(name: "projectId", value: id)]
        case .folder(let path): [URLQueryItem(name: "path", value: path)]
        case nil: []
        }
        return try await withTaskCreationErrors { try await get("task-creation", query: query) }
    }

    func taskCreationFolders(path: String? = nil) async throws -> TaskCreationFoldersResponse {
        let query = path.map { [URLQueryItem(name: "path", value: $0)] } ?? []
        return try await withTaskCreationErrors { try await get("task-creation/folders", query: query) }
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
