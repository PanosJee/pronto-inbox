import AppIntents
import ProntoIntents

struct PaseoProntoAppIntentsPackage: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] {
        [ProntoIntentsPackage.self]
    }
}
