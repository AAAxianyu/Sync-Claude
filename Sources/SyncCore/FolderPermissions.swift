import Foundation

extension Engine {
    /// Folder defaults are per Desktop profile and account, shared across its organizations.
    func importFolderDefaults(from sources: [Owner], into targets: [Owner], transaction: Transaction) throws -> Int {
        guard let source = sources.first, let target = targets.first,
              source.profile != target.profile || source.account != target.account else { return 0 }

        let fileName = "claude_desktop_config.json"
        let sourceFile = support.appendingPathComponent(source.profile).appendingPathComponent(fileName)
        let sourceConfig = try readJSON(sourceFile, optional: true)
        let modeKey = "epitaxy-folder-permission-mode-v2."
        guard let sourcePrefs = sourceConfig["preferences"] as? [String: Any],
              let sourceBucket = sourcePrefs["epitaxyPrefs"] as? [String: Any],
              let sourceModes = sourceBucket[modeKey + source.account] as? [String: Any] else { return 0 }

        let additions = sourceModes.filter { folder, value in
            // Elevated folder defaults can take effect at launch without another consent prompt.
            guard let mode = value as? String, mode == "default" || mode == "acceptEdits" else { return false }
            return folder.hasPrefix("/") && !folder.hasPrefix("//") && folder.rangeOfCharacter(from: .controlCharacters) == nil
        }
        guard !additions.isEmpty else { return 0 }

        let profile = support.appendingPathComponent(target.profile)
        let targetFile = profile.appendingPathComponent(fileName)
        var config = sourceFile == targetFile ? sourceConfig : try readJSON(targetFile, optional: true)
        let targetKey = modeKey + target.account
        let empty: [String: Any] = [:]
        guard var preferences = (config["preferences"] ?? empty) as? [String: Any],
              var bucket = (preferences["epitaxyPrefs"] ?? empty) as? [String: Any],
              var modes = (bucket[targetKey] ?? empty) as? [String: Any] else { return 0 }

        if bucket[targetKey] == nil {
            // An absent v2 map can still resolve to the account's legacy map or Electron
            // localStorage. Let Desktop materialize its own choices before adding to it.
            guard bucket["epitaxy-folder-permission-mode." + target.account] == nil else { return 0 }
            let entries = try fm.contentsOfDirectory(atPath: profile.path)
            guard Set(entries).isDisjoint(with: ["Local Storage", "Partitions", "WebStorage", "Storage"]) else { return 0 }
        }

        let originalCount = modes.count
        modes.merge(additions) { existing, _ in existing }
        let imported = modes.count - originalCount
        guard imported > 0 else { return 0 }
        bucket[targetKey] = modes
        preferences["epitaxyPrefs"] = bucket
        config["preferences"] = preferences
        try transaction.write(config, to: targetFile)
        return imported
    }
}
