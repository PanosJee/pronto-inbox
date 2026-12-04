import Foundation

public struct TaskCreationWorkspace: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let projectName: String?

    public init(id: String, name: String, projectName: String? = nil) {
        self.id = id
        self.name = name
        self.projectName = projectName
    }
}

public struct TaskCreationModel: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String

    public init(id: String, label: String) {
        self.id = id
        self.label = label
    }
}

public struct TaskCreationOptions: Codable, Equatable, Sendable {
    public let workspaces: [TaskCreationWorkspace]
    public let models: [TaskCreationModel]

    public init(workspaces: [TaskCreationWorkspace], models: [TaskCreationModel]) {
        self.workspaces = workspaces
        self.models = models
    }
}

public struct CreateTaskRequest: Codable, Equatable, Sendable {
    public let workspaceId: String
    public let provider: String
    public let prompt: String
    public let requestId: UUID

    /// Select `provider` from the workspace's model IDs. Reuse `requestId` when retrying the same submission.
    public init(workspaceId: String, provider: String, prompt: String, requestId: UUID) {
        self.workspaceId = workspaceId
        self.provider = provider
        self.prompt = prompt
        self.requestId = requestId
    }
}

public struct CreateTaskResult: Codable, Equatable, Sendable {
    public let taskId: String

    public init(taskId: String) {
        self.taskId = taskId
    }
}
