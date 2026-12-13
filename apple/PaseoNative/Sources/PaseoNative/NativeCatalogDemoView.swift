import SwiftUI
import JSONRenderCore
import JSONRenderSwiftUI
import JSONRenderCatalog

/// Small demo of json-render's built-in native catalog
/// (`NativeCatalog.registry()`: Card, Metric, Badge, Progress, … with SF
/// Symbols and named system-color tints). Kept separate from the main
/// dashboard because combining the native catalog with our custom
/// components in one registry is not documented in the Swift README —
/// verify in Xcode whether `NativeCatalog.registry` accepts
/// `extraComponents`/`actions` like `BuiltInComponents.registry` does.
struct NativeCatalogDemoView: View {
    private static let demoSpecJSON = """
    {
      "root": "card",
      "state": {},
      "elements": {
        "card": {
          "type": "Card",
          "props": {
            "title": "Native catalog demo",
            "description": "Rendered by JSONRenderCatalog, not our custom catalog",
            "icon": "sparkles",
            "tint": "purple"
          },
          "children": ["metric", "badge", "progress"]
        },
        "metric": {
          "type": "Metric",
          "props": {
            "label": "Sessions waiting for approval",
            "value": "1",
            "detail": "add-export-csv (agy)",
            "trend": "neutral",
            "icon": "hand.raised.fill",
            "tint": "orange"
          }
        },
        "badge": {
          "type": "Badge",
          "props": { "text": "sample data", "variant": "warning" }
        },
        "progress": {
          "type": "Progress",
          "props": { "value": 0.72, "max": 1.0, "label": "fix-auth-refresh", "tint": "blue" }
        }
      }
    }
    """

    var body: some View {
        ScrollView {
            if let spec = Spec.decodePartial(Self.demoSpecJSON) {
                JSONRenderView(spec: spec, registry: NativeCatalog.registry())
                    .padding(16)
            } else {
                Text("Demo spec failed to decode.")
                    .padding(40)
            }
        }
    }
}
