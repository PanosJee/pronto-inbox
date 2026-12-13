import Foundation

public enum TaskCreationTargetKind: String, Codable, Equatable, Hashable, Sendable {
    case git
    case directory
}

public enum TaskCreationIsolation: String, Codable, Equatable, Hashable, Sendable {
    case worktree
    case local
}

public struct TaskCreationProject: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    public let kind: TaskCreationTargetKind

    public init(id: String, name: String, path: String, kind: TaskCreationTargetKind) {
        self.id = id
        self.name = name
        self.path = path
        self.kind = kind
    }
}

public struct TaskCreationFolder: Codable, Equatable, Hashable, Sendable {
    public let name: String
    public let path: String
    public let kind: TaskCreationTargetKind

    public init(name: String, path: String, kind: TaskCreationTargetKind) {
        self.name = name
        self.path = path
        self.kind = kind
    }
}

public struct TaskCreationFolderEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let isGit: Bool

    public init(name: String, path: String, isGit: Bool) {
        self.name = name
        self.path = path
        self.isGit = isGit
    }
}

public struct TaskCreationFoldersResponse: Codable, Equatable, Sendable {
    public let currentPath: String
    public let parentPath: String?
    public let currentIsGit: Bool
    public let folders: [TaskCreationFolderEntry]

    public init(
        currentPath: String,
        parentPath: String? = nil,
        currentIsGit: Bool,
        folders: [TaskCreationFolderEntry]
    ) {
        self.currentPath = currentPath
        self.parentPath = parentPath
        self.currentIsGit = currentIsGit
        self.folders = folders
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
    public let projects: [TaskCreationProject]
    public let models: [TaskCreationModel]
    public let folder: TaskCreationFolder?

    public init(
        projects: [TaskCreationProject],
        models: [TaskCreationModel],
        folder: TaskCreationFolder? = nil
    ) {
        self.projects = projects
        self.models = models
        self.folder = folder
    }
}

public struct CreateTaskRequest: Codable, Equatable, Sendable {
    public let projectId: String?
    public let path: String?
    public let isolation: TaskCreationIsolation?
    public let provider: String
    public let prompt: String
    public let requestId: UUID

    /// Select `provider` from the selected project or folder's model IDs. Reuse `requestId` when retrying the same submission.
    public init(
        projectId: String,
        isolation: TaskCreationIsolation? = nil,
        provider: String,
        prompt: String,
        requestId: UUID
    ) {
        self.projectId = projectId
        self.path = nil
        self.isolation = isolation
        self.provider = provider
        self.prompt = prompt
        self.requestId = requestId
    }

    public init(
        path: String,
        isolation: TaskCreationIsolation? = nil,
        provider: String,
        prompt: String,
        requestId: UUID
    ) {
        self.projectId = nil
        self.path = path
        self.isolation = isolation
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
