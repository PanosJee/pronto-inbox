            Section("Live json-render Surface") {
                NavigationLink {
                    ProntoJsonRenderSurfaceView(baseURL: host.baseUrl, hostTitle: host.hostname)
                } label: {
                    Label("Open Live Surface", systemImage: "rectangle.3.group")
                }

                LabeledContent("Muse / Browser URL") {
                    Text("\(host.baseUrl.absoluteString)/ui?readonly=1")
                        .font(.caption.monospaced())
                        .foregroundStyle(RelayColors.inkSecondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .listRowBackground(RelayColors.surface)
