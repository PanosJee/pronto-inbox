import Foundation
import ProntoModels
import Testing

private func fixture(_ name: String) throws -> Data {
    let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // ProntoModelsTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // ProntoKit
        .deletingLastPathComponent() // apple
        .deletingLastPathComponent()
    return try Data(contentsOf: repository.appending(path: "contracts/fixtures").appending(path: name))
}

private func decodeFixture<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
    try ProntoJSON.decoder().decode(type, from: fixture(name))
}

@Test func healthFixture() throws {
    let health = try decodeFixture(Health.self, "health.json")
    #expect(health.hostId == "host-mac-mini")
    #expect(health.tailnetDnsName == "mac-mini.example.ts.net")
    #expect(health.paseoVersion == "0.19.1")
}

@Test(arguments: ["version", "ok"])
func healthRejectsNonV1OrUnhealthyBridge(field: String) throws {
    var object = try #require(JSONSerialization.jsonObject(with: fixture("health.json")) as? [String: Any])
    if field == "version" {
        object[field] = 2
    } else {
        object[field] = false
    }
    let data = try JSONSerialization.data(withJSONObject: object)
    #expect(throws: DecodingError.self) {
        try ProntoJSON.decoder().decode(Health.self, from: data)
    }
}

@Test func hostsFixture() throws {
    let hosts = try decodeFixture(Hosts.self, "hosts.json")
    #expect(hosts.selfHost.baseUrl.absoluteString == "https://mac-mini.example.ts.net:6789")
    #expect(hosts.selfHost.bridgeReachable)
    let offline = try #require(hosts.discoveredHosts.first)
    #expect(offline.hostId == "host-laptop")
    #expect(!offline.online)
    #expect(offline.paseoVersion == nil)
}

@Test func feedFixture() throws {
    let feed = try decodeFixture(Feed.self, "feed.json")
    let task = try #require(feed.lanes.waiting.first)
    let permission = try #require(feed.pendingPermissions.first)
    #expect(task.id == "task-42")
    #expect(task.status == .waitingPermission)
    #expect(task.topPermission == permission)
    #expect(permission.requestedAt == feed.generatedAt)
    #expect(permission.diff?.contains("+Next step") == true)
}

@Test func taskDetailFixtureEncodesAsFlatObject() throws {
    var detail = try decodeFixture(TaskDetail.self, "task-detail.json")
    #expect(detail.hostId == "host-mac-mini")
    #expect(detail.summary.planSummary?.label == "Review edit")
    #expect(detail.properties.linkedPrUrl?.path == "/demo/pull/42")
    #expect(detail.usage.cachedTokens == 900)
    #expect(detail.activity.lastMessageAt?.timeIntervalSince(detail.activity.createdAt) == 120)
    #expect(detail.workSummary.files.first?.path == "notes.txt")
    #expect(detail.subtasks.first?.parentId == detail.id)
    #expect(detail.timeline.map(\.kind) == [.user, .tool, .assistant])

    detail.summary.topPermission = nil
    let encoded = try ProntoJSON.encoder().encode(detail)
    let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect(object["id"] as? String == "task-42")
    #expect(object["title"] as? String == "Update notes")
    #expect(object["summary"] == nil)
    #expect(object["topPermission"] == nil)
    #expect(try ProntoJSON.decoder().decode(TaskDetail.self, from: encoded) == detail)
}

@Test func cachedFleetFixture() throws {
    let fleet = try decodeFixture(CachedFleetSnapshot.self, "cached-fleet.json")
    #expect(fleet.version == 1)
    #expect(fleet.hosts.map(\.hostId) == ["host-mac-mini", "host-laptop"])
    let feed = try #require(fleet.feeds.first)
    #expect(feed.hostId == "host-mac-mini")
    #expect(feed.pendingPermissions.first?.agentId == "task-42")
}

@Test func cachedTaskFixture() throws {
    let cached = try decodeFixture(CachedTaskDetail.self, "cached-task.json")
    let detail = try decodeFixture(TaskDetail.self, "task-detail.json")
    #expect(cached.version == 1)
    #expect(cached.detail == detail)
    #expect(cached.detail.firstPrompt == "Update the project notes.")
    #expect(cached.detail.lastReply == "I drafted the notes update.")
}

@Test func allSSEFixtureRecords() throws {
    let decoder = ProntoJSON.decoder()
    let lines = try fixture("sse-events.ndjson").split(separator: 0x0A)
    let events = try lines.map { try decoder.decode(ProntoSSEEvent.self, from: Data($0)) }
    try #require(events.map(\.id) == [1, 2, 3, 4, 5, 6, 7])
    guard case .heartbeat(let heartbeat) = events[0].payload,
          case .turnStarted(let started) = events[1].payload,
          case .permissionRequested(let requested) = events[2].payload,
          case .feedPatch(let feed) = events[3].payload,
          case .permissionResolved(let resolved) = events[4].payload,
          case .turnFinished(let finished) = events[5].payload,
          case .hostChanged(let host) = events[6].payload else {
        Issue.record("Each SSE name must decode to its v1 payload case.")
        return
    }
    #expect(heartbeat.serverTime == feed.generatedAt)
    #expect(resolved.permissionId == requested.id)
    #expect(started.taskId == finished.taskId)
    #expect(finished.outcome == .completed)
    #expect(finished.turnEndedAt.timeIntervalSince(started.turnStartedAt) == 60)
    #expect(events[6].hostId == "host-laptop")
    #expect(!host.bridgeReachable)
}

@Test func deviceRegistrationFixture() throws {
    let registration = try decodeFixture(DeviceRegistration.self, "do-device-register.json")
    #expect(registration.environment == .sandbox)
    #expect(registration.bundleId == "app.pronto.client")
    #expect(registration.activityTokens?["host-mac-mini/task-42"] == String(repeating: "ef", count: 32))
}

@Test func pushHostEventFixture() throws {
    let event = try decodeFixture(PushHostEvent.self, "do-host-event.json")
    #expect(event.eventType == .permissionRequested)
    #expect(event.phase == .waitingPermission)
    #expect(event.permissionSummary == PushPermissionSummary(id: "permission-1", kind: .diff))
    #expect(event.staleAfterSeconds == 300)
    #expect(event.turnStartedAt == event.sentAt)
    #expect(event.model == nil)
    #expect(event.branch == nil)
    #expect(event.planCompleted == nil)
    #expect(event.planTotal == nil)
    #expect(event.planLabel == nil)
    #expect(event.linesAdded == nil)
    #expect(event.linesRemoved == nil)
    #expect(event.activeSubtasks == nil)

    var object = try #require(JSONSerialization.jsonObject(with: fixture("do-host-event.json")) as? [String: Any])
    object["model"] = "sonnet-4.5"
    object["branch"] = "release/beta"
    object["planCompleted"] = 2
    object["planTotal"] = 3
    object["planLabel"] = "Confirm upload"
    object["linesAdded"] = 248
    object["linesRemoved"] = 61
    object["activeSubtasks"] = 2
    let enriched = try ProntoJSON.decoder().decode(PushHostEvent.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(enriched.model == "sonnet-4.5")
    #expect(enriched.branch == "release/beta")
    #expect(enriched.planCompleted == 2)
    #expect(enriched.planTotal == 3)
    #expect(enriched.planLabel == "Confirm upload")
    #expect(enriched.linesAdded == 248)
    #expect(enriched.linesRemoved == 61)
    #expect(enriched.activeSubtasks == 2)
}

@Test func activityFixtureDecodesWithDefaultFoundationSettings() throws {
    let data = try fixture("activity-state.json")
    #if os(iOS) && !targetEnvironment(macCatalyst)
    var state = try JSONDecoder().decode(ProntoActivityAttributes.ContentState.self, from: data)
    #else
    var state = try JSONDecoder().decode(ActivityContentState.self, from: data)
    #endif
    #expect(state.phase == .waitingPermission)
    #expect(state.lastSeenAt == "2026-12-04T10:00:00.000Z")
    #expect(state.permissionSummary?.id == "permission-1")
    state.phase = .running
    state.permissionSummary = nil
    let encoded = try JSONEncoder().encode(state)
    let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect(object["turnStartedAt"] as? String == "2026-12-04T10:00:00.000Z")
    #expect(object["permissionSummary"] == nil)
    #expect(state.model == nil)
    #expect(state.planTotal == nil)
    #expect(state.activeSubtasks == nil)

    let enriched = Data("""
    {
      "hostName": "studio-qa",
      "title": "Ship release",
      "projectName": "Relay Mobile",
      "phase": "running",
      "lastSeenAt": "2026-12-04T10:00:00.000Z",
      "model": "sonnet-4.5",
      "branch": "release/beta",
      "planCompleted": 2,
      "planTotal": 3,
      "planLabel": "Confirm upload",
      "linesAdded": 248,
      "linesRemoved": 61,
      "activeSubtasks": 2
    }
    """.utf8)
    let decoded = try JSONDecoder().decode(ActivityContentState.self, from: enriched)
    #expect(decoded.model == "sonnet-4.5")
    #expect(decoded.branch == "release/beta")
    #expect(decoded.planCompleted == 2)
    #expect(decoded.planTotal == 3)
    #expect(decoded.planLabel == "Confirm upload")
    #expect(decoded.linesAdded == 248)
    #expect(decoded.linesRemoved == 61)
    #expect(decoded.activeSubtasks == 2)
}

@Test(arguments: ["1970-01-01T00:00:01Z", "1970-01-01T00:00:01.123456Z"])
func wireDatesAcceptWholeAndFractionalSeconds(timestamp: String) throws {
    let decoder = ProntoJSON.decoder()
    let date = try decoder.decode(Date.self, from: Data("\"\(timestamp)\"".utf8))
    let expected = timestamp.contains(".") ? 1.123456 : 1
    #expect(abs(date.timeIntervalSince1970 - expected) < 0.000001)
    let encoded = try ProntoJSON.encoder().encode(date)
    let text = try decoder.decode(String.self, from: encoded)
    #expect(text.hasSuffix("Z"))
    let restored = try decoder.decode(Date.self, from: encoded)
    #expect(abs(restored.timeIntervalSince(date)) < 0.001)
}

@Test func mutationRequestsUseV1DiscriminantsAndOmitAbsentFields() throws {
    let encoder = ProntoJSON.encoder()
    let denied = try encoder.encode(PermissionResponse(agentId: "task-42", behavior: .deny, message: "Not now"))
    #expect(try JSONSerialization.jsonObject(with: denied) as? [String: String] == [
        "agentId": "task-42", "behavior": "deny", "message": "Not now"
    ])
    let allowed = try encoder.encode(PermissionResponse(agentId: "task-42", behavior: .allow, answers: ["question-1": ["Yes"]]))
    let allowance = try #require(JSONSerialization.jsonObject(with: allowed) as? [String: Any])
    #expect(allowance["answers"] as? [String: [String]] == ["question-1": ["Yes"]])
    #expect(allowance["message"] == nil)
    #expect(try JSONSerialization.jsonObject(with: encoder.encode(TaskAction.markRead)) as? [String: String] == ["action": "mark_read"])
    #expect(try JSONSerialization.jsonObject(with: encoder.encode(TaskAction.reply(text: "Continue"))) as? [String: String] == [
        "action": "reply", "text": "Continue"
    ])
}

@Test func pendingPermissionClassifiesBinaryYesNoAndRejectsMultipleAnswers() {
    let now = Date(timeIntervalSince1970: 1_796_000_000)

    let diff = PendingPermission(
        id: "p-diff", agentId: "t-1", hostId: "h-1", requestedAt: now, kind: .diff, summary: "Apply edit"
    )
    #expect(diff.binaryMode == .directApproval)
    #expect(!diff.hasMultipleAnswers)
    #expect(diff.binaryMode?.response(agentId: "t-1", approve: true) == PermissionResponse(agentId: "t-1", behavior: .allow))
    #expect(diff.binaryMode?.response(agentId: "t-1", approve: false) == PermissionResponse(agentId: "t-1", behavior: .deny))

    let yesNo = PendingPermission(
        id: "p-yn", agentId: "t-2", hostId: "h-1", requestedAt: now, kind: .question, summary: "Deploy beta?",
        questions: [Question(id: "q1", prompt: "Deploy beta?", options: ["No, skip", "Yes, deploy"], multiple: false)]
    )
    #expect(yesNo.binaryMode == .binaryQuestion(questionId: "q1", positiveOption: "Yes, deploy", negativeOption: "No, skip"))
    #expect(!yesNo.hasMultipleAnswers)
    #expect(yesNo.binaryMode?.positiveLabel == "Yes, deploy")
    #expect(yesNo.binaryMode?.negativeLabel == "No, skip")
    #expect(yesNo.binaryMode?.response(agentId: "t-2", approve: true) == PermissionResponse(agentId: "t-2", behavior: .allow, answers: ["q1": ["Yes, deploy"]]))
    #expect(yesNo.binaryMode?.response(agentId: "t-2", approve: false) == PermissionResponse(agentId: "t-2", behavior: .allow, answers: ["q1": ["No, skip"]]))

    let multiSelect = PendingPermission(
        id: "p-multi", agentId: "t-3", hostId: "h-1", requestedAt: now, kind: .question, summary: "Targets",
        questions: [Question(id: "q1", prompt: "Targets", options: ["Yes", "No"], multiple: true)]
    )
    #expect(multiSelect.binaryMode == nil)
    #expect(multiSelect.hasMultipleAnswers)

    let multiQuestion = PendingPermission(
        id: "p-q2", agentId: "t-4", hostId: "h-1", requestedAt: now, kind: .question, summary: "Two steps",
        questions: [
            Question(id: "q1", prompt: "First?", options: ["Yes", "No"], multiple: false),
            Question(id: "q2", prompt: "Second?", options: ["Yes", "No"], multiple: false),
        ]
    )
    #expect(multiQuestion.binaryMode == nil)
    #expect(multiQuestion.hasMultipleAnswers)

    let threeOptions = PendingPermission(
        id: "p-three", agentId: "t-5", hostId: "h-1", requestedAt: now, kind: .question, summary: "Pick one",
        questions: [Question(id: "q1", prompt: "Pick", options: ["Yes", "No", "Maybe"], multiple: false)]
    )
    #expect(threeOptions.binaryMode == nil)

    let nonBinaryTwo = PendingPermission(
        id: "p-env", agentId: "t-6", hostId: "h-1", requestedAt: now, kind: .question, summary: "Environment",
        questions: [Question(id: "q1", prompt: "Where?", options: ["Staging", "Production"], multiple: false)]
    )
    #expect(nonBinaryTwo.binaryMode == nil)

    let freeText = PendingPermission(
        id: "p-free", agentId: "t-7", hostId: "h-1", requestedAt: now, kind: .question, summary: "Notes",
        questions: [Question(id: "q1", prompt: "Enter tag", options: [], multiple: false)]
    )
    #expect(freeText.binaryMode == nil)
}

@Test func timelineEntryDecodesWithAndWithoutImages() throws {
    let decoder = ProntoJSON.decoder()
    let bareJSON = #"{"id":"e-1","at":"2026-12-04T10:00:00Z","kind":"assistant","text":"Done."}"#
    let bare = try decoder.decode(TimelineEntry.self, from: Data(bareJSON.utf8))
    #expect(bare.images == nil)

    let withImagesJSON = """
    {"id":"e-2","at":"2026-12-04T10:00:00Z","kind":"assistant","text":"Screenshot ready",\
    "images":[{"id":"img-1","mediaPath":"/v1/tasks/task-1/media/img-1","mimeType":"image/png","alt":"Duo shot","filename":"duo.png"}]}
    """
    let withImages = try decoder.decode(TimelineEntry.self, from: Data(withImagesJSON.utf8))
    let image = try #require(withImages.images?.first)
    #expect(image.id == "img-1")
    #expect(image.mediaPath == "/v1/tasks/task-1/media/img-1")
    #expect(image.mimeType == "image/png")
    #expect(image.alt == "Duo shot")
    #expect(image.filename == "duo.png")
}

@Test func taskSummaryDecodesOptionalDiffLineCounts() throws {
    let decoder = ProntoJSON.decoder()
    let baseJSON = """
    {"id":"t-1","hostId":"h-1","lane":"running","status":"running","failed":false,"title":"Fix nav",\
    "subtaskCounts":{"running":0,"waiting":0,"failed":0,"done":0},"isSubagentReadOnly":false,"unread":true}
    """
    let bare = try decoder.decode(TaskSummary.self, from: Data(baseJSON.utf8))
    #expect(bare.linesAdded == nil)
    #expect(bare.linesRemoved == nil)

    let withStatsJSON = """
    {"id":"t-2","hostId":"h-1","lane":"running","status":"running","failed":false,"title":"Checkout",\
    "linesAdded":248,"linesRemoved":61,\
    "subtaskCounts":{"running":0,"waiting":0,"failed":0,"done":0},"isSubagentReadOnly":false,"unread":false}
    """
    let withStats = try decoder.decode(TaskSummary.self, from: Data(withStatsJSON.utf8))
    #expect(withStats.linesAdded == 248)
    #expect(withStats.linesRemoved == 61)
}

@Test func taskDetailDecodesOptionalSessionSummary() throws {
    let decoder = ProntoJSON.decoder()
    let baseData = try fixture("task-detail.json")
    var object = try #require(JSONSerialization.jsonObject(with: baseData) as? [String: Any])
    object["sessionSummary"] = [
        "status": "ready",
        "headline": "Notes updated and awaiting approval",
        "bullets": ["Added updated project notes", "Waiting for diff review"],
        "nextStep": "Approve diff",
        "source": "local_model",
        "provider": "local-llama",
        "model": "qwen-4b",
        "generatedAt": "2026-12-04T10:02:00.000Z",
        "fingerprint": "fp-1",
    ]
    let encoded = try JSONSerialization.data(withJSONObject: object)
    let detail = try decoder.decode(TaskDetail.self, from: encoded)
    let summary = try #require(detail.sessionSummary)
    #expect(summary.status == .ready)
    #expect(summary.headline == "Notes updated and awaiting approval")
    #expect(summary.bullets == ["Added updated project notes", "Waiting for diff review"])
    #expect(summary.nextStep == "Approve diff")
    #expect(summary.source == .localModel)
    #expect(summary.provider == "local-llama")
    #expect(summary.model == "qwen-4b")
    #expect(summary.fingerprint == "fp-1")
}
