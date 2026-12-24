import CryptoKit
import Foundation

struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Only the four layouts shipped by download-model.sh. No remote path becomes a local filename.
struct ModelSource: Equatable {
    let target: URL
    let engine: SpeechEngineKind
    let repo: String
    let paths: [String: String]

    init?(_ path: String, engine: SpeechEngineKind, directory: URL = Settings.modelsDirectory) {
        target = URL(fileURLWithPath: path)
        self.engine = engine
        let name = target.lastPathComponent
        guard target.path == directory.appendingPathComponent(name).path,
            target.resolvingSymlinksInPath().path == target.path
        else { return nil }
        switch (engine, name) {
        case (.whisper, "ggml-large-v3-q5_0.bin"), (.whisper, "ggml-large-v3-turbo-q8_0.bin"):
            repo = "ggerganov/whisper.cpp"
            paths = [name: ""]
        case (.parakeet, "parakeet-ultra-coreml"), (.parakeet, "parakeet-tdt-0.6b-v3-coreml"):
            repo = "FluidInference/" + name
            let v3 = name.contains("tdt")
            var files = ["parakeet_vocab.json": "parakeet_vocab.json"]
            for component in ["Preprocessor", "Encoder", "Decoder", "JointDecisionv3"] {
                var parts = ["analytics/coremldata.bin", "coremldata.bin", "weights/weight.bin", "model.mil"]
                if component == "Preprocessor" || (v3 && component != "Encoder") { parts.append("metadata.json") }
                let remote = v3 && component == "Encoder" ? "Encoder_v2" : component
                for part in parts {
                    files[remote + ".mlmodelc/" + part] = component + ".mlmodelc/" + part
                }
            }
            paths = files
        default: return nil
        }
    }

    struct Manifest: Decodable {
        struct File: Decodable {
            struct LFS: Decodable { let sha256: String }
            let rfilename: String
            let size: Int
            let blobId: String
            let lfs: LFS?
        }
        let sha: String
        let siblings: [File]
    }

    struct Asset {
        let url: URL
        let path: String
        let size: Int
        let digest: String
        func location(in root: URL) -> URL { path.isEmpty ? root : root.appendingPathComponent(path) }

        func hash(in root: URL) throws -> String {
            let file = location(in: root)
            guard file.resolvingSymlinksInPath().path == file.path,
                try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            else { throw UpdateError("Файл моделі недоступний або є посиланням.") }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let length = try handle.seekToEnd()
            try handle.seek(toOffset: 0)
            var sha = SHA256()
            // Small files in the Hub use Git blob IDs, large files use LFS SHA-256.
            var git = Insecure.SHA1()
            git.update(data: Data("blob \(length)\0".utf8))
            while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
                try Task.checkCancellation()
                if digest.count == 64 { sha.update(data: data) } else { git.update(data: data) }
            }
            let bytes = digest.count == 64 ? Array(sha.finalize()) : Array(git.finalize())
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
    }

    func assets(_ manifest: Manifest) throws -> [Asset] {
        func valid(_ value: String, _ length: Int) -> Bool {
            value.utf8.count == length && value.allSatisfy { $0.isASCII && $0.isHexDigit }
        }
        let invalid = UpdateError("Опис моделі змінився або неповний. Перевірте сумісність із Holos.")
        guard valid(manifest.sha, 40) else { throw invalid }
        let result: [Asset] = try paths.keys.sorted().map { key in
            let matches = manifest.siblings.filter { $0.rfilename == key }
            guard matches.count == 1, let file = matches.first, let path = paths[key],
                file.size > 0, file.size <= 1_600_000_000,
                let url = URL(string: "https://huggingface.co/\(repo)/resolve/\(manifest.sha)/\(key)")
            else { throw invalid }
            let digest = file.lfs?.sha256 ?? file.blobId
            guard valid(digest, file.lfs == nil ? 40 : 64),
                file.lfs != nil || file.size < 10_000_000
            else { throw invalid }
            return Asset(url: url, path: path, size: file.size, digest: digest)
        }
        guard result.reduce(0, { $0 + $1.size }) <= 2_000_000_000 else { throw invalid }
        return result
    }

    func latest(using session: URLSession) async throws -> [Asset] {
        let url = URL(string: "https://huggingface.co/api/models/\(repo)?blobs=true")!
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError("Hugging Face не повернув опис моделі.")
        }
        return try assets(JSONDecoder().decode(Manifest.self, from: data))
    }

    func download(_ assets: [Asset], to root: URL, using session: URLSession, existing: [String] = []) async throws {
        let manager = FileManager.default
        for (index, asset) in assets.enumerated() {
            try Task.checkCancellation()
            let file = asset.location(in: root)
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if existing.indices.contains(index), existing[index] == asset.digest {
                try manager.copyItem(at: asset.location(in: target), to: file)
            } else {
                let (temporary, response) = try await session.download(from: asset.url)
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                    try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize == asset.size
                else { throw UpdateError("Не вдалося отримати повний файл моделі.") }
                try manager.moveItem(at: temporary, to: file)
            }
            guard try asset.hash(in: root) == asset.digest else { throw UpdateError("Контрольна сума моделі не збігається.") }
        }
    }
}
