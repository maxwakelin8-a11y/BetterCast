import Foundation

/// The MCP server: every tool is one of the command line's own commands, asked for as JSON.
enum DictationMCP {
    /// Nothing here records or changes a setting: an agent shouldn't open the microphone by itself.
    private struct Tool {
        let name: String
        let summary: String
        var parameters: [(name: String, type: String, summary: String, isRequired: Bool)] = []
        var isReadOnly = true
        let arguments: @Sendable ([String: JSONValue]) -> [String]
    }

    private static let tools: [Tool] = [
        Tool(
            name: "search_dictations", summary: "Find past dictations that contain every given word.",
            parameters: [
                ("query", "string", "Words to look for", true),
                ("limit", "integer", "How many to return, 20 unless given", false)
            ],
            arguments: { ["search", "--json"] + limit($0) + ["--", text($0, "query")] }),
        Tool(
            name: "recent_dictations", summary: "List the latest dictations, newest first.",
            parameters: [("limit", "integer", "How many to return, 20 unless given", false)],
            arguments: { ["history", "--json"] + limit($0) }),
        Tool(
            name: "read_dictation",
            summary: "Read one dictation in full, with its original transcript and timing.",
            parameters: [("id", "string", "Its ID, or \"latest\"", true)],
            arguments: { ["read", "--json", "--", text($0, "id")] }),
        Tool(
            name: "dictation_stats", summary: "How much the person dictates and how fast.",
            arguments: { _ in ["stats", "--json"] }),
        Tool(
            name: "list_modes", summary: "List the dictation modes and which one is in use.",
            arguments: { _ in ["modes", "--json"] }),
        Tool(
            name: "switch_mode", summary: "Use another dictation mode from now on.",
            parameters: [("mode", "string", "Its name or ID", true)], isReadOnly: false,
            arguments: { ["switch", "--json", "--", text($0, "mode")] }),
        Tool(
            name: "list_vocabulary", summary: "List the words dictation is told to recognise.",
            arguments: { _ in ["vocab", "list", "--json"] }),
        Tool(
            name: "add_vocabulary", summary: "Teach dictation to recognise a name or term.",
            parameters: [("word", "string", "Exactly as it should be written", true)], isReadOnly: false,
            arguments: { ["vocab", "add", "--json", "--", text($0, "word")] }),
        Tool(
            name: "transcribe_file", summary: "Transcribe an audio or video file on this Mac.",
            parameters: [
                ("path", "string", "The file's full path", true),
                ("mode", "string", "The mode to write it up in", false)
            ],
            isReadOnly: false,
            arguments: { values in
                let mode = values["mode"]?.stringValue.map { ["--mode=" + $0] } ?? []
                return ["transcribe", "--json"] + mode + ["--", text(values, "path")]
            })
    ]

    private static func text(_ values: [String: JSONValue], _ name: String) -> String {
        values[name]?.stringValue ?? ""
    }

    private static func limit(_ values: [String: JSONValue]) -> [String] {
        values["limit"]?.doubleValue.map { ["--limit=\(Int(min(max($0, 1), 10_000)))"] } ?? []
    }

    /// Answers one line, or nil where the protocol expects silence.
    static func respond(
        to line: Data, version: String, run: ([String]) -> DictationCommandReply
    ) -> Data? {
        guard case .object(let message)? = JSONValue(data: line) else {
            return failure(id: .null, code: -32_700, "This isn't a JSON-RPC message")
        }
        guard let id = message["id"], id != .null, let method = message["method"]?.stringValue else {
            return nil
        }
        let params = message["params"]?.objectValue ?? [:]
        switch method {
        case "initialize":
            return success(
                id: id,
                [
                    "protocolVersion": params["protocolVersion"]?.stringValue ?? MCPProtocol.version,
                    "capabilities": ["tools": [String: Any]()],
                    "serverInfo": ["name": DictationCommandHelp.name, "version": version]
                ])
        case "ping": return success(id: id, [:])
        case "tools/list": return success(id: id, ["tools": tools.map(describe)])
        case "tools/call":
            guard let tool = tools.first(where: { $0.name == params["name"]?.stringValue }) else {
                return failure(id: id, code: -32_602, "Unknown tool")
            }
            let values = params["arguments"]?.objectValue ?? [:]
            for parameter in tool.parameters where parameter.isRequired {
                guard values[parameter.name]?.stringValue?.isBlank == false else {
                    return failure(id: id, code: -32_602, "\(parameter.name) is required")
                }
            }
            let reply = run(tool.arguments(values))
            return success(
                id: id,
                [
                    "content": [["type": "text", "text": reply.error ?? reply.output]],
                    "isError": reply.error != nil
                ])
        default: return failure(id: id, code: -32_601, "Unknown method \(method)")
        }
    }

    private static func describe(_ tool: Tool) -> [String: Any] {
        var properties: [String: Any] = [:]
        for parameter in tool.parameters {
            properties[parameter.name] = ["type": parameter.type, "description": parameter.summary]
        }
        return [
            "name": tool.name, "description": tool.summary,
            "inputSchema": [
                "type": "object", "properties": properties,
                "required": tool.parameters.filter(\.isRequired).map(\.name)
            ],
            "annotations": ["readOnlyHint": tool.isReadOnly, "openWorldHint": false]
        ]
    }

    private static func success(id: JSONValue, _ result: [String: Any]) -> Data? {
        encode(["jsonrpc": "2.0", "id": id.jsonObject, "result": result])
    }

    private static func failure(id: JSONValue, code: Int, _ message: String) -> Data? {
        encode(
            [
                "jsonrpc": "2.0", "id": id.jsonObject, "error": ["code": code, "message": message]
            ])
    }

    private static func encode(_ object: [String: Any]) -> Data? {
        let data = try? JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return data.map { $0 + Data([0x0A]) }
    }
}
