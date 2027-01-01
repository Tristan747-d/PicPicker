import Foundation

/// V11：基于 ArcFace 512 维人脸嵌入的跨照片人物身份聚类。
///
/// 后端为每张主脸产出归一化嵌入；这里用余弦相似度做完全链接聚类，
/// 把跨照片出现的同一人物归为同一身份，输出与 PeopleGrouper 一致的
/// `personID` 编号（照片数最多的人物永远是 #1）。
///
/// 只在后端可用、且照片带嵌入时生效；无嵌入的记录保留原有人像分组结果。
enum IdentityClusterer {
    struct Identity: Identifiable {
        let id: Int
        /// 该身份的代表嵌入（与成员的均值），用于统计与确认。
        var embedding: [Float]
    }

    struct Outcome {
        /// personID → 该身份在整批里的照片数。
        var photoCountByPerson: [Int: Int] = [:]
        /// personID → 成员数（含多脸记录，每张算一次）。
        var members: [Int: Int] = [:]
        var identities = 0
    }

    /// 相似度阈值；低于此余弦值判定为不同人物。
    static let identityCosThreshold = 0.55

    static func cluster(records: [ImageRecord]) -> (ByPerson: [ObjectIdentifier: Int], Outcome) {
        // 收集有嵌入的记录与索引
        var indices: [Int] = []
        var embeddings: [[Float]] = []
        for (index, record) in records.enumerated() {
            guard let embedding = record.faceEmbedding, embedding.count > 16 else { continue }
            indices.append(index)
            embeddings.append(embedding)
        }
        if embeddings.isEmpty {
            let byPerson: [ObjectIdentifier: Int] = [:]
            return (byPerson, Outcome())
        }

        // 完全链接聚类：某记录并入身份，必须与该身份所有代表都过阈值。
        var parent = Array(0..<indices.count)
        func find(_ start: Int) -> Int {
            var x = start
            while parent[x] != x {
                parent[x] = parent[parent[x]]
                x = parent[x]
            }
            return x
        }
        func union(_ x: Int, _ y: Int) {
            let rx = find(x)
            let ry = find(y)
            if rx != ry { parent[max(rx, ry)] = min(rx, ry) }
        }
        for i in 0..<indices.count {
            for j in (i + 1)..<indices.count {
                guard cos(embeddings[i], embeddings[j]) >= identityCosThreshold else { continue }
                union(i, j)
            }
        }

        // 按成员数排序身份，照片多的排前
        var roots: [Int: [Int]] = [:]
        for i in 0..<indices.count {
            let root = find(i)
            roots[root, default: []].append(i)
        }
        let sortedRoots = roots.values.sorted { $0.count > $1.count }

        var byPerson: [ObjectIdentifier: Int] = [:]
        var outcome = Outcome()
        for (offset, members) in sortedRoots.enumerated() {
            let personID = offset + 1
            outcome.members[personID] = members.count
            var meanEmbedding: [Float] = Array(repeating: 0, count: embeddings[members[0]].count)
            for index in members {
                byPerson[ObjectIdentifier(records[indices[index]])] = personID
                for k in meanEmbedding.indices { meanEmbedding[k] += embeddings[index][k] }
            }
            let n = Double(members.count)
            if n > 0 { for k in meanEmbedding.indices { meanEmbedding[k] /= Float(n) } }
            outcome.identities += 1
        }
        // 照片计数（每张记录算一次）
        for record in records {
            if let person = byPerson[ObjectIdentifier(record)] {
                outcome.photoCountByPerson[person, default: 0] += 1
            }
        }
        return (byPerson, outcome)
    }

    static func cos(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, a.count > 0 else { return 0 }
        var dot = Float(0), na = Float(0), nb = Float(0)
        for i in 0..<a.count {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        let denom = Double(na) * Double(nb)
        guard denom > 1e-9 else { return 0 }
        return Double(dot) / denom
    }
}
