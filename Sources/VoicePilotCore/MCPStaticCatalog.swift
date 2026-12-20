import Foundation

/// Static MCP initialize + tools/list payloads (offline-safe before GUI bridge is up).
public enum MCPStaticCatalog {
    public static let protocolVersion = "2024-11-05"
    public static let serverName = "voicepilot"
    public static let serverVersion = "3.0.0"

    public static func initializeResult() -> JSONValue {
        .object([
            "protocolVersion": .string(protocolVersion),
            "capabilities": .object(["tools": .object([:])]),
            "serverInfo": .object([
                "name": .string(serverName),
                "version": .string(serverVersion),
            ]),
        ])
    }

    public static func toolsListResult() -> JSONValue {
        .object(["tools": .array(toolDescriptors)])
    }

    public static let toolDescriptors: [JSONValue] = [
        tool("get_status", "Frontmost app, window title, permissions, kill-switch state"),
        tool("get_ax_tree", "Compact indexed Accessibility tree JSON for the frontmost app"),
        tool("get_screen", "Alias for Matrix world-model screen frame (KEYFRAME/DELTA)"),
        tool(
            "get_screen_dsl",
            "Matrix world model frame (KEYFRAME/DELTA + entity tables). Args: mode, representation_mode, detail_level, planner_tier, inspect_entity_id, include_ocr_fallback"
        ),
        tool("perform_action", "Execute a VoicePilot action through the executor and safety gates"),
        tool("capture_window", "Adaptive window JPEG or zoom crop for vision"),
        tool("zoom_inspect", "Micro-crop in normalized 0-999 coords (x1,y1,x2,y2)"),
        tool("annotate", "Screen overlay pointer/circle/box/callout at box999 or entity id"),
        tool("clear_annotations", "Remove on-screen overlay annotations"),
        tool("reset_agent_memory", "Reset local planner memory notes"),
        tool("get_logs", "Tail of the secret-scrubbed debug log (~/Library/Logs/VoicePilot/voicepilot.log). Args: lines (default 200)"),
    ]

    public static func responseForMethod(_ method: String, id: JSONValue?) -> JSONRPCResponse? {
        switch method {
        case "initialize":
            return JSONRPCResponse(id: id, result: initializeResult())
        case "tools/list":
            return JSONRPCResponse(id: id, result: toolsListResult())
        default:
            return nil
        }
    }

    private static func tool(_ name: String, _ description: String) -> JSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": .object([
                "type": .string("object"),
                "properties": .object([:]),
            ]),
        ])
    }
}