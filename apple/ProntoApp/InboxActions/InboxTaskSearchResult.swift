import Foundation
import ProntoModels

struct InboxTaskSearchResult: Identifiable {
    let id: ProntoTaskKey
    let title: String
    let project: String?
    let model: String?
    let host: String

    static func matching(_ query: String, in snapshot: CachedFleetSnapshot?) -> [Self] {
        guard let snapshot else { return [] }
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var seen: Set<ProntoTaskKey> = []
        var matches: [Self] = []

        for feed in snapshot.feeds {
            let host = snapshot.hosts.first { $0.hostId == feed.hostId }
            let hostName = host?.hostname ?? feed.hostId
            for lane in [feed.lanes.waiting, feed.lanes.running, feed.lanes.review, feed.lanes.done] {
                for task in lane {
                    let title = task.title.isEmpty ? task.id : task.title
                    guard terms.allSatisfy({ term in
                        title.localizedStandardContains(term)
                            || task.projectName?.localizedStandardContains(term) == true
                            || task.model?.localizedStandardContains(term) == true
                            || hostName.localizedStandardContains(term)
                            || host?.dnsName.localizedStandardContains(term) == true
                    }) else { continue }

                    let key = ProntoTaskKey(hostId: feed.hostId, taskId: task.id)
                    guard seen.insert(key).inserted else { continue }
                    matches.append(Self(id: key, title: title, project: task.projectName, model: task.model, host: hostName))
                }
            }
        }
        return matches
    }
}
