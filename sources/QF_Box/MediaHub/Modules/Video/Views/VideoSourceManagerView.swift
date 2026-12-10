import GRDB
import SwiftUI

struct VideoSourceManagerView: View {
    @State private var sources: [VideoSourceConfig] = []
    @State private var showingEditor = false
    @State private var editingSource: VideoSourceConfig?

    var body: some View {
        List {
            if sources.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("尚未配置影视源", systemImage: "tray")
                            .font(.headline)
                            .foregroundColor(.primary)
                        Text("点击右上角 + 添加苹果 CMS v10 JSON 接口地址或自定义 JS 扩展脚本。")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 6)
                }
            } else {
                Section {
                    ForEach(sources) { source in
                        HStack(spacing: 12) {
                            Button {
                                editingSource = source
                                showingEditor = true
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Text(source.name)
                                            .font(.body)
                                            .foregroundColor(.primary)
                                        Text(source.type == "js_script" ? "JS 扩展" : "CMS JSON")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color(.secondarySystemFill), in: Capsule())
                                    }

                                    Text(source.type == "js_script" ? "自定义 JavaScriptCore 脚本" : source.content)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.borderless)

                            Toggle("", isOn: Binding(
                                get: { source.isEnabled },
                                set: { newValue in
                                    toggleSource(source, enabled: newValue)
                                }
                            ))
                            .labelsHidden()
                        }
                    }
                    .onDelete(perform: deleteSources)
                    .onMove(perform: moveSources)
                } header: {
                    Text("已配置源 (\(sources.count))")
                } footer: {
                    Text("启用多个源后，在影视首页搜索时将并发请求并在 5 秒内超时熔断。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("片源管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 12) {
                    if !sources.isEmpty {
                        EditButton()
                    }
                    Button {
                        editingSource = nil
                        showingEditor = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
        .sheet(isPresented: $showingEditor) {
            VideoSourceEditorSheet(
                existing: editingSource,
                nextSortOrder: (sources.map(\.sortOrder).max() ?? -1) + 1
            ) { savedSource in
                saveSource(savedSource)
            }
        }
        .onAppear {
            loadSources()
        }
    }

    private func loadSources() {
        Task {
            let fetched = (try? await DatabaseManager.shared.read { db in
                try VideoSourceConfig
                    .order(VideoSourceConfig.Columns.sortOrder.asc)
                    .fetchAll(db)
            }) ?? []
            sources = fetched
        }
    }

    private func saveSource(_ source: VideoSourceConfig) {
        Task {
            try? await DatabaseManager.shared.write { db in
                try source.save(db)
            }
            loadSources()
        }
    }

    private func toggleSource(_ source: VideoSourceConfig, enabled: Bool) {
        var updated = source
        updated.isEnabled = enabled
        saveSource(updated)
    }

    private func deleteSources(at offsets: IndexSet) {
        let targets = offsets.map { sources[$0] }
        sources.remove(atOffsets: offsets)
        Task {
            try? await DatabaseManager.shared.write { db in
                for item in targets {
                    try VideoSourceConfig.deleteOne(db, key: item.id)
                }
            }
        }
    }

    private func moveSources(from sourceIndices: IndexSet, to destination: Int) {
        var reordered = sources
        reordered.move(fromOffsets: sourceIndices, toOffset: destination)
        for index in reordered.indices {
            reordered[index].sortOrder = index
        }
        sources = reordered
        let updatedSources = reordered
        Task {
            try? await DatabaseManager.shared.write { db in
                for item in updatedSources {
                    try item.save(db)
                }
            }
        }
    }
}

private struct VideoSourceEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let existing: VideoSourceConfig?
    let nextSortOrder: Int
    let onSave: (VideoSourceConfig) -> Void

    @State private var name: String = ""
    @State private var type: String = "cms_json"
    @State private var content: String = ""

    private static let jsTemplate = """
    // 标准 4 个导出函数，可用 httpGet(url, headers) / httpPost(url, body, headers)
    function getCategories() {
      return JSON.stringify([
        { "id": "1", "name": "电影" },
        { "id": "2", "name": "剧集" }
      ]);
    }

    function getVideoList(categoryId, page) {
      return JSON.stringify([]);
    }

    function search(keyword, page) {
      return JSON.stringify([]);
    }

    function getVideoDetail(vodId) {
      return JSON.stringify({
        "vodId": String(vodId),
        "title": "",
        "cover": "",
        "desc": "",
        "playSources": []
      });
    }
    """

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("源名称（例如：示例资源站）", text: $name)
                    Picker("源类型", selection: $type) {
                        Text("苹果 CMS (JSON/XML)").tag("cms_json")
                        Text("JS 扩展脚本").tag("js_script")
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("基本信息")
                }

                if type == "cms_json" {
                    Section {
                        TextField("https://example.com/api.php/provide/vod/", text: $content)
                            .keyboardType(.URL)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                    } header: {
                        Text("CMS API 根地址")
                    } footer: {
                        Text("同时兼容标准苹果 CMS JSON 与 XML (<rss version=\"5.1\">) 采集接口。")
                    }
                } else {
                    Section {
                        Button("填入标准 JS 模板") {
                            content = Self.jsTemplate
                        }
                        TextEditor(text: $content)
                            .font(.system(.caption, design: .monospaced))
                            .frame(minHeight: 240)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                    } header: {
                        Text("JS 脚本源码")
                    } footer: {
                        Text("需实现 getCategories、getVideoList、search、getVideoDetail 四个函数并返回 JSON 字符串。")
                    }
                }
            }
            .navigationTitle(existing == nil ? "新增影视源" : "编辑影视源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let config = VideoSourceConfig(
                            id: existing?.id ?? UUID().uuidString,
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                            type: type,
                            content: content.trimmingCharacters(in: .whitespacesAndNewlines),
                            isEnabled: existing?.isEnabled ?? true,
                            sortOrder: existing?.sortOrder ?? nextSortOrder
                        )
                        onSave(config)
                        dismiss()
                    }
                    .disabled(
                        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
            .onAppear {
                if let existing {
                    name = existing.name
                    type = existing.type
                    content = existing.content
                }
            }
        }
    }
}
