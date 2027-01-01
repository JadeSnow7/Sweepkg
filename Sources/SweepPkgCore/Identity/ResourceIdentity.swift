import Foundation

/// Stable display keys for a host scan. The caller supplies the observed absolute path.
/// A key never identifies an inode, proves freshness or grants permission to mutate it.
public enum ResourceIdentity {
    public static func path(_ absolutePath: String) -> String {
        key("path", [absolutePath])
    }

    static func foldedChildren(of parent: String) -> String {
        key("fold", [parent])
    }

    static func group(project: String?, worktree: String?, category: String, source: String) -> String {
        key("group", [project, worktree, category, source])
    }

    private static func key(_ role: String, _ fields: [String?]) -> String {
        // Length prefixes keep delimiters, nil and empty components distinct while preserving raw UTF-8.
        let payload = fields.map { field in
            field.map { "\($0.utf8.count):\($0)" } ?? "-:"
        }.joined()
        return "host:\(role):" + SHA256Hasher.hexPrefix(payload, byteCount: 16)
    }
}
