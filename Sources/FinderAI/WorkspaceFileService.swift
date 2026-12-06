import FinderAICore
import Foundation

struct WorkspaceFileService {
    var fileManager: FileManager = .default

    func createFolder(in directory: URL) throws -> URL {
        let base = "新規フォルダ"
        var candidate = directory.appendingPathComponent(base, isDirectory: true)
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base) \(suffix)", isDirectory: true)
            suffix += 1
        }
        try fileManager.createDirectory(at: candidate, withIntermediateDirectories: false)
        return candidate.standardizedFileURL
    }

    func rename(_ source: URL, to proposedName: String) throws -> URL {
        guard let name = WorkspaceNameValidator.validated(proposedName) else {
            throw WorkspaceFileOperationError.invalidName
        }
        let destination = source.deletingLastPathComponent()
            .appendingPathComponent(name, isDirectory: source.hasDirectoryPath)
            .standardizedFileURL
        guard destination != source.standardizedFileURL else { return destination }
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw WorkspaceFileOperationError.destinationExists(destination.lastPathComponent)
        }
        try fileManager.moveItem(at: source, to: destination)
        return destination
    }

    /// Returns each source paired with where it landed, so callers can register an
    /// exact inverse instead of recomputing destinations and risking drift.
    @discardableResult
    func transfer(_ sources: [URL], to directory: URL, copy: Bool) throws -> [(source: URL, destination: URL)] {
        let directory = directory.standardizedFileURL
        var destinationIsDirectory: ObjCBool = false
        guard fileManager.fileExists(
            atPath: directory.path,
            isDirectory: &destinationIsDirectory
        ), destinationIsDirectory.boolValue else {
            throw WorkspaceFileOperationError.destinationNotDirectory
        }

        var plannedDestinations = Set<URL>()
        let operations = try sources.map { source -> (URL, URL) in
            let source = source.standardizedFileURL
            var sourceIsDirectory: ObjCBool = false
            guard fileManager.fileExists(
                atPath: source.path,
                isDirectory: &sourceIsDirectory
            ) else {
                throw WorkspaceFileOperationError.sourceMissing(source.lastPathComponent)
            }
            var destination = directory.appendingPathComponent(
                source.lastPathComponent,
                isDirectory: sourceIsDirectory.boolValue
            ).standardizedFileURL
            if copy, source == destination {
                destination = availableDuplicateDestination(
                    for: source,
                    isDirectory: sourceIsDirectory.boolValue,
                    reserved: plannedDestinations
                )
            }
            guard source != destination else {
                throw WorkspaceFileOperationError.sameDirectory
            }
            if sourceIsDirectory.boolValue,
               Self.isDescendant(directory, of: source) {
                throw WorkspaceFileOperationError.folderIntoItself
            }
            guard plannedDestinations.insert(destination).inserted else {
                throw WorkspaceFileOperationError.duplicateDestination(
                    destination.lastPathComponent
                )
            }
            guard !fileManager.fileExists(atPath: destination.path) else {
                throw WorkspaceFileOperationError.destinationExists(destination.lastPathComponent)
            }
            return (source, destination)
        }

        for (source, destination) in operations {
            if copy {
                try fileManager.copyItem(at: source, to: destination)
            } else {
                try fileManager.moveItem(at: source, to: destination)
            }
        }
        return operations.map { (source: $0.0, destination: $0.1) }
    }

    private func availableDuplicateDestination(
        for source: URL,
        isDirectory: Bool,
        reserved: Set<URL>
    ) -> URL {
        let directory = source.deletingLastPathComponent()
        let ext = isDirectory ? "" : source.pathExtension
        let stem = ext.isEmpty
            ? source.lastPathComponent
            : source.deletingPathExtension().lastPathComponent

        func candidate(_ suffix: String) -> URL {
            let name = ext.isEmpty ? "\(stem)\(suffix)" : "\(stem)\(suffix).\(ext)"
            return directory.appendingPathComponent(name, isDirectory: isDirectory)
                .standardizedFileURL
        }

        var destination = candidate(" のコピー")
        var index = 2
        while fileManager.fileExists(atPath: destination.path) || reserved.contains(destination) {
            destination = candidate(" のコピー \(index)")
            index += 1
        }
        return destination
    }

    private static func isDescendant(_ candidate: URL, of ancestor: URL) -> Bool {
        let candidateComponents = candidate
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .pathComponents
        let ancestorComponents = ancestor
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .pathComponents
        guard candidateComponents.count > ancestorComponents.count else { return false }
        return Array(candidateComponents.prefix(ancestorComponents.count)) == ancestorComponents
    }

    func moveToTrash(_ urls: [URL]) throws {
        for url in urls {
            var resultingURL: NSURL?
            try fileManager.trashItem(at: url, resultingItemURL: &resultingURL)
        }
    }

    /// Copies alongside the original as "name のコピー", matching Finder's naming
    /// and its habit of numbering rather than overwriting.
    @discardableResult
    func duplicate(_ source: URL) throws -> URL {
        let source = source.standardizedFileURL
        let directory = source.deletingLastPathComponent()
        let ext = source.pathExtension
        let stem = source.deletingPathExtension().lastPathComponent

        func candidate(_ suffix: String) -> URL {
            let name = ext.isEmpty ? "\(stem)\(suffix)" : "\(stem)\(suffix).\(ext)"
            return directory.appendingPathComponent(name, isDirectory: source.hasDirectoryPath)
        }

        var destination = candidate(" のコピー")
        var index = 2
        while fileManager.fileExists(atPath: destination.path) {
            destination = candidate(" のコピー \(index)")
            index += 1
        }
        try fileManager.copyItem(at: source, to: destination)
        return destination.standardizedFileURL
    }

    /// A real macOS alias, not a symlink: an alias survives the original being
    /// moved or renamed, which is the whole reason to make one.
    @discardableResult
    func makeAlias(for source: URL) throws -> URL {
        let source = source.standardizedFileURL
        let directory = source.deletingLastPathComponent()
        let stem = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension

        func candidate(_ suffix: String) -> URL {
            let name = ext.isEmpty ? "\(stem)\(suffix)" : "\(stem)\(suffix).\(ext)"
            return directory.appendingPathComponent(name)
        }

        var destination = candidate(" のエイリアス")
        var index = 2
        while fileManager.fileExists(atPath: destination.path) {
            destination = candidate(" のエイリアス \(index)")
            index += 1
        }

        let bookmark = try source.bookmarkData(
            options: .suitableForBookmarkFile,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        try URL.writeBookmarkData(bookmark, to: destination)
        return destination.standardizedFileURL
    }

    /// Reads and writes Finder's tags, which live on the file itself, so tagging
    /// here shows up in Finder and vice versa.
    func tags(of url: URL) -> [String] {
        (url as NSURL).removeCachedResourceValue(forKey: .tagNamesKey)
        return (try? url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
    }

    /// Goes through `NSURL`: `URLResourceValues.tagNames` only gained a setter in
    /// macOS 26, and this app supports 15.
    func setTags(_ tags: [String], on url: URL) throws {
        try (url as NSURL).setResourceValue(
            tags.isEmpty ? nil : tags as NSArray,
            forKey: .tagNamesKey
        )
    }

    /// フォルダや項目に付いている Finder カラータグの色を読む。
    ///
    /// `NSURL` は取得した `resourceValues` をインスタンス内にキャッシュするため、
    /// 別経路で色を変更した直後に同じ `URL` で読み直すと古い値が返る。キャッシュを外してから読む。
    func folderColor(of url: URL) -> WorkspaceFolderColor? {
        (url as NSURL).removeCachedResourceValue(forKey: .labelNumberKey)
        let number = (try? url.resourceValues(forKeys: [.labelNumberKey]))?.labelNumber
        return WorkspaceFolderColor(labelNumber: number)
    }

    /// フォルダ（または項目）に Finder 連動の色を設定／解除する。
    ///
    /// ユーザーが付けていた独自タグは保持し、標準カラータグだけを差し替える。
    /// `tagNamesKey` と `labelNumberKey` の両方を更新するため、macOS 標準 Finder の
    /// フォルダ色表示とも即座に同期する。
    func setFolderColor(
        _ color: WorkspaceFolderColor?,
        on url: URL,
        localizedFileLabels: [String] = []
    ) throws {
        let existing = tags(of: url)
        let localizedName: String? = color.flatMap { c in
            localizedFileLabels.indices.contains(c.labelNumber) ? localizedFileLabels[c.labelNumber] : nil
        }
        let extraRemovable = Set(localizedFileLabels.dropFirst())
        let updated = WorkspaceFolderColor.updatingTagEntries(
            existingTags: existing,
            to: color,
            localizedTagName: localizedName,
            extraStandardTagNames: extraRemovable
        )
        try setTags(updated, on: url)
        try (url as NSURL).setResourceValue(
            NSNumber(value: color?.labelNumber ?? 0),
            forKey: .labelNumberKey
        )
    }
}

enum WorkspaceFileOperationError: LocalizedError, Equatable {
    case invalidName
    case sourceMissing(String)
    case destinationNotDirectory
    case destinationExists(String)
    case duplicateDestination(String)
    case sameDirectory
    case folderIntoItself

    var errorDescription: String? {
        switch self {
        case .invalidName:
            "名前を入力してください。スラッシュとコロンは使用できません。"
        case .sourceMissing(let name):
            "“\(name)”が見つかりません。表示を再読み込みしてください。"
        case .destinationNotDirectory:
            "移動先のフォルダが見つかりません。"
        case .destinationExists(let name):
            "“\(name)”は移動先にすでに存在します。上書きは行いません。"
        case .duplicateDestination(let name):
            "“\(name)”という同名項目が複数選ばれています。処理は行いません。"
        case .sameDirectory:
            "同じフォルダ内へは移動・コピーできません。"
        case .folderIntoItself:
            "フォルダをそのフォルダ自身の内側へ移動できません。"
        }
    }
}
