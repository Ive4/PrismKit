// SPDX-License-Identifier: MIT

import Darwin
import Foundation

/// 单个分区的连续内存竞技场（CoW）。
/// 路径、文件名/小写/拼音字节与 Item 元数据全部紧凑存放在连续数组中，
/// 通过开放寻址哈希表按路径 UTF-8 字节直接索引，内存中不保留任何 `String` 键。
struct PartitionArena: Sequence {
    struct FolderSlot {
        var pathStart: UInt32
        var pathLen: UInt32
        var bytesStart: UInt32
        var bytesLen: UInt32
        var itemsStart: UInt32
        var itemsLen: UInt32
        var fileCount: UInt32
        var namePairs: UInt64
        var directoryFingerprint: Int
        var hasPronunciations: Bool
        var alive: Bool
    }

    struct MutationResult {
        let topologyChanged: Bool
        let fileCountDelta: Int
    }

    private static let emptyHashSlot: Int32 = -1
    private static let tombstoneHashSlot: Int32 = -2
    /// 负载因子上限 13/20 = 0.65，保证开放寻址探测链短且至少保留 35% 空槽。
    private static let maxLoadNumerator = 13
    private static let maxLoadDenominator = 20
    /// 死亡字节超过总字节 25% 且绝对值超过 64 KB 时自动压实分区。
    static let compactionMinDeadBytes = 64 * 1024

    fileprivate final class Storage {
        struct LookupResult {
            let slotIndex: Int?
            let hashSlotIndex: Int
        }

        var pathBytes: [UInt8] = []
        var entryBytes: [UInt8] = []
        var items: [FolderEntries.Item] = []
        var slots: [FolderSlot] = []
        /// 存储 `slots` 下标；`-1` 表示空槽，`-2` 表示墓碑。
        var hashSlots: [Int32] = []
        var liveCount = 0
        var tombstoneCount = 0
        var totalFileCount = 0
        var deadPathBytes = 0
        var deadEntryBytes = 0
        var deadItemCount = 0

        var deadSlabBytes: Int {
            deadPathBytes + deadEntryBytes + deadItemCount * MemoryLayout<FolderEntries.Item>.stride
        }

        var totalSlabBytes: Int {
            pathBytes.count + entryBytes.count + items.count * MemoryLayout<FolderEntries.Item>.stride
        }

        var shouldCompact: Bool {
            let dead = deadSlabBytes
            guard dead > PartitionArena.compactionMinDeadBytes else { return false }
            let total = totalSlabBytes
            return total > 0 && dead * 4 > total
        }

        func clone() -> Storage {
            let copy = Storage()
            copy.pathBytes = pathBytes
            copy.entryBytes = entryBytes
            copy.items = items
            copy.slots = slots
            copy.hashSlots = hashSlots
            copy.liveCount = liveCount
            copy.tombstoneCount = tombstoneCount
            copy.totalFileCount = totalFileCount
            copy.deadPathBytes = deadPathBytes
            copy.deadEntryBytes = deadEntryBytes
            copy.deadItemCount = deadItemCount
            return copy
        }

        @inline(__always)
        private func pathEquals(slotIndex: Int, bytes: UnsafeBufferPointer<UInt8>) -> Bool {
            let slot = slots[slotIndex]
            guard Int(slot.pathLen) == bytes.count else { return false }
            guard !bytes.isEmpty else { return true }
            let start = Int(slot.pathStart)
            return pathBytes.withUnsafeBufferPointer { slab in
                guard let src = slab.baseAddress, let dst = bytes.baseAddress else { return false }
                return memcmp(src + start, dst, bytes.count) == 0
            }
        }

        func lookup(_ keyBytes: UnsafeBufferPointer<UInt8>, hash: UInt64) -> LookupResult? {
            guard !hashSlots.isEmpty else { return nil }
            let mask = hashSlots.count - 1
            var index = Int(truncatingIfNeeded: hash) & mask
            var firstTombstone: Int?
            while true {
                let entry = hashSlots[index]
                if entry == PartitionArena.emptyHashSlot {
                    return LookupResult(slotIndex: nil, hashSlotIndex: firstTombstone ?? index)
                }
                if entry == PartitionArena.tombstoneHashSlot {
                    if firstTombstone == nil { firstTombstone = index }
                } else if pathEquals(slotIndex: Int(entry), bytes: keyBytes) {
                    return LookupResult(slotIndex: Int(entry), hashSlotIndex: index)
                }
                index = (index + 1) & mask
            }
        }

        @discardableResult
        func ensureCapacityForInsert() -> Bool {
            if hashSlots.isEmpty {
                rehash(to: 16)
                return true
            }
            if (liveCount + tombstoneCount + 1) * PartitionArena.maxLoadDenominator
                > hashSlots.count * PartitionArena.maxLoadNumerator {
                if (liveCount + 1) * 2 > hashSlots.count {
                    rehash(to: hashSlots.count << 1)
                } else {
                    rehash(to: hashSlots.count)
                }
                return true
            }
            return false
        }

        func rehash(to newCapacity: Int) {
            guard newCapacity > 0 else {
                hashSlots = []
                tombstoneCount = 0
                return
            }
            var table = Array(repeating: PartitionArena.emptyHashSlot, count: newCapacity)
            let mask = newCapacity - 1
            pathBytes.withUnsafeBufferPointer { pathSlab in
                for slotIndex in slots.indices where slots[slotIndex].alive {
                    let slot = slots[slotIndex]
                    let slice = UnsafeBufferPointer(
                        rebasing: pathSlab[Int(slot.pathStart) ..< Int(slot.pathStart + slot.pathLen)]
                    )
                    let hash = PartitionArena.hashUTF8(slice)
                    var index = Int(truncatingIfNeeded: hash) & mask
                    while table[index] != PartitionArena.emptyHashSlot {
                        index = (index + 1) & mask
                    }
                    table[index] = Int32(slotIndex)
                }
            }
            hashSlots = table
            tombstoneCount = 0
        }

        func compact() {
            if liveCount == 0 {
                pathBytes = []
                entryBytes = []
                items = []
                slots = []
                hashSlots = []
                tombstoneCount = 0
                totalFileCount = 0
                deadPathBytes = 0
                deadEntryBytes = 0
                deadItemCount = 0
                return
            }
            var livePathCount = 0
            var liveEntryCount = 0
            var liveItemCount = 0
            for slot in slots where slot.alive {
                livePathCount += Int(slot.pathLen)
                liveEntryCount += Int(slot.bytesLen)
                liveItemCount += Int(slot.itemsLen)
            }
            var newPathBytes: [UInt8] = []
            var newEntryBytes: [UInt8] = []
            var newItems: [FolderEntries.Item] = []
            var newSlots: [FolderSlot] = []
            newPathBytes.reserveCapacity(livePathCount)
            newEntryBytes.reserveCapacity(liveEntryCount)
            newItems.reserveCapacity(liveItemCount)
            newSlots.reserveCapacity(liveCount)

            pathBytes.withUnsafeBufferPointer { pathSlab in
                entryBytes.withUnsafeBufferPointer { entrySlab in
                    items.withUnsafeBufferPointer { itemSlab in
                        for slot in slots where slot.alive {
                            let newPathStart = UInt32(newPathBytes.count)
                            let newBytesStart = UInt32(newEntryBytes.count)
                            let newItemsStart = UInt32(newItems.count)
                            newPathBytes.append(contentsOf: pathSlab[Int(slot.pathStart) ..< Int(slot.pathStart + slot.pathLen)])
                            newEntryBytes.append(contentsOf: entrySlab[Int(slot.bytesStart) ..< Int(slot.bytesStart + slot.bytesLen)])
                            newItems.append(contentsOf: itemSlab[Int(slot.itemsStart) ..< Int(slot.itemsStart + slot.itemsLen)])
                            newSlots.append(FolderSlot(
                                pathStart: newPathStart,
                                pathLen: slot.pathLen,
                                bytesStart: newBytesStart,
                                bytesLen: slot.bytesLen,
                                itemsStart: newItemsStart,
                                itemsLen: slot.itemsLen,
                                fileCount: slot.fileCount,
                                namePairs: slot.namePairs,
                                directoryFingerprint: slot.directoryFingerprint,
                                hasPronunciations: slot.hasPronunciations,
                                alive: true
                            ))
                        }
                    }
                }
            }
            pathBytes = newPathBytes
            entryBytes = newEntryBytes
            items = newItems
            slots = newSlots
            deadPathBytes = 0
            deadEntryBytes = 0
            deadItemCount = 0
            rehash(to: PartitionArena.tableSize(forLiveCount: newSlots.count))
        }

        func decodePath(at slotIndex: Int) -> String {
            let slot = slots[slotIndex]
            let start = Int(slot.pathStart)
            return pathBytes.withUnsafeBufferPointer { slab in
                String(decoding: slab[start ..< start + Int(slot.pathLen)], as: UTF8.self)
            }
        }

        func materialize(slotIndex: Int) -> FolderEntries {
            let slot = slots[slotIndex]
            let bytesRange = Int(slot.bytesStart) ..< Int(slot.bytesStart + slot.bytesLen)
            let itemsRange = Int(slot.itemsStart) ..< Int(slot.itemsStart + slot.itemsLen)
            let bytesCopy = entryBytes.withUnsafeBufferPointer { slab in
                Array(UnsafeBufferPointer(rebasing: slab[bytesRange]))
            }
            let itemsCopy = items.withUnsafeBufferPointer { slab in
                Array(UnsafeBufferPointer(rebasing: slab[itemsRange]))
            }
            return FolderEntries(
                bytes: bytesCopy,
                items: itemsCopy,
                count: Int(slot.fileCount),
                namePairs: slot.namePairs,
                hasPronunciations: slot.hasPronunciations,
                directoryFingerprint: slot.directoryFingerprint
            )
        }
    }

    struct Iterator: IteratorProtocol {
        private let storage: Storage
        private var slotIndex = 0

        fileprivate init(storage: Storage) {
            self.storage = storage
        }

        mutating func next() -> (key: String, value: FolderEntries)? {
            while slotIndex < storage.slots.count {
                let index = slotIndex
                slotIndex += 1
                if storage.slots[index].alive {
                    return (storage.decodePath(at: index), storage.materialize(slotIndex: index))
                }
            }
            return nil
        }
    }

    private var storage = Storage()

    var liveFolderCount: Int { storage.liveCount }
    var count: Int { storage.liveCount }
    var isEmpty: Bool { storage.liveCount == 0 }
    var totalFileCount: Int { storage.totalFileCount }
    var deadSlabBytes: Int { storage.deadSlabBytes }
    var totalSlabBytes: Int { storage.totalSlabBytes }
    var hashTableCapacity: Int { storage.hashSlots.count }
    var tombstoneCount: Int { storage.tombstoneCount }

    @inline(__always)
    static func hashUTF8(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in bytes {
            h ^= UInt64(b)
            h &*= 0x100000001b3
        }
        // Murmur3 64-bit finalizer：让高位分区与低位探测槽各自均匀分散。
        h ^= h >> 33
        h &*= 0xff51afd7ed558ccd
        h ^= h >> 33
        h &*= 0xc4ceb9fe1a85ec53
        h ^= h >> 33
        return h
    }

    @inline(__always)
    static func hashUTF8(_ path: String) -> UInt64 {
        var copy = path
        return copy.withUTF8 { hashUTF8($0) }
    }

    @inline(__always)
    static func partitionIndex(forHash hash: UInt64, partitionCount: Int) -> Int {
        // 使用高位选择分区，低位保留给分区内哈希表，避免同分区键聚集在同一组同余槽位。
        let shift = 64 - partitionCount.trailingZeroBitCount
        return Int(hash >> shift)
    }

    private static func tableSize(forLiveCount count: Int) -> Int {
        guard count > 0 else { return 0 }
        var size = 16
        while (count + 1) * maxLoadDenominator > size * maxLoadNumerator {
            size <<= 1
        }
        return size
    }

    private mutating func ensureUnique() {
        if !isKnownUniquelyReferenced(&storage) {
            storage = storage.clone()
        }
    }

    subscript(path: String) -> FolderEntries? {
        get {
            var copy = path
            return copy.withUTF8 { get($0, hash: Self.hashUTF8($0)) }
        }
        set {
            _ = set(path, to: newValue, hash: Self.hashUTF8(path))
        }
    }

    func get(_ pathBytes: UnsafeBufferPointer<UInt8>, hash: UInt64) -> FolderEntries? {
        guard let slotIndex = storage.lookup(pathBytes, hash: hash)?.slotIndex else { return nil }
        return storage.materialize(slotIndex: slotIndex)
    }

    mutating func set(_ path: String, to entries: FolderEntries?, hash: UInt64) -> MutationResult {
        var copy = path
        return copy.withUTF8 { pathBytes in
            guard let entries else {
                guard let lookup = storage.lookup(pathBytes, hash: hash), let slotIndex = lookup.slotIndex else {
                    return MutationResult(topologyChanged: false, fileCountDelta: 0)
                }
                ensureUnique()
                let old = storage.slots[slotIndex]
                storage.slots[slotIndex].alive = false
                storage.hashSlots[lookup.hashSlotIndex] = Self.tombstoneHashSlot
                storage.liveCount -= 1
                storage.tombstoneCount += 1
                storage.totalFileCount -= Int(old.fileCount)
                storage.deadPathBytes += Int(old.pathLen)
                storage.deadEntryBytes += Int(old.bytesLen)
                storage.deadItemCount += Int(old.itemsLen)
                if storage.shouldCompact {
                    storage.compact()
                }
                return MutationResult(topologyChanged: true, fileCountDelta: -Int(old.fileCount))
            }

            ensureUnique()
            let insertAt: Int
            if let existing = storage.lookup(pathBytes, hash: hash) {
                if let slotIndex = existing.slotIndex {
                    let old = storage.slots[slotIndex]
                    let fileCountDelta = entries.count - Int(old.fileCount)
                    storage.deadEntryBytes += Int(old.bytesLen)
                    storage.deadItemCount += Int(old.itemsLen)
                    storage.totalFileCount += fileCountDelta
                    let newBytesStart = UInt32(storage.entryBytes.count)
                    let newItemsStart = UInt32(storage.items.count)
                    storage.entryBytes.append(contentsOf: entries.bytes)
                    storage.items.append(contentsOf: entries.items)
                    storage.slots[slotIndex] = FolderSlot(
                        pathStart: old.pathStart,
                        pathLen: old.pathLen,
                        bytesStart: newBytesStart,
                        bytesLen: UInt32(entries.bytes.count),
                        itemsStart: newItemsStart,
                        itemsLen: UInt32(entries.items.count),
                        fileCount: UInt32(entries.count),
                        namePairs: entries.namePairs,
                        directoryFingerprint: entries.directoryFingerprint,
                        hasPronunciations: entries.hasPronunciations,
                        alive: true
                    )
                    if storage.shouldCompact {
                        storage.compact()
                    }
                    return MutationResult(topologyChanged: false, fileCountDelta: fileCountDelta)
                }
                if storage.ensureCapacityForInsert() {
                    insertAt = storage.lookup(pathBytes, hash: hash)!.hashSlotIndex
                } else {
                    insertAt = existing.hashSlotIndex
                }
            } else {
                _ = storage.ensureCapacityForInsert()
                insertAt = storage.lookup(pathBytes, hash: hash)!.hashSlotIndex
            }

            let pathStart = UInt32(storage.pathBytes.count)
            let bytesStart = UInt32(storage.entryBytes.count)
            let itemsStart = UInt32(storage.items.count)
            storage.pathBytes.append(contentsOf: pathBytes)
            storage.entryBytes.append(contentsOf: entries.bytes)
            storage.items.append(contentsOf: entries.items)
            let slotIndex = storage.slots.count
            storage.slots.append(FolderSlot(
                pathStart: pathStart,
                pathLen: UInt32(pathBytes.count),
                bytesStart: bytesStart,
                bytesLen: UInt32(entries.bytes.count),
                itemsStart: itemsStart,
                itemsLen: UInt32(entries.items.count),
                fileCount: UInt32(entries.count),
                namePairs: entries.namePairs,
                directoryFingerprint: entries.directoryFingerprint,
                hasPronunciations: entries.hasPronunciations,
                alive: true
            ))
            if storage.hashSlots[insertAt] == Self.tombstoneHashSlot {
                storage.tombstoneCount -= 1
            }
            storage.hashSlots[insertAt] = Int32(slotIndex)
            storage.liveCount += 1
            storage.totalFileCount += entries.count
            return MutationResult(topologyChanged: true, fileCountDelta: entries.count)
        }
    }

    @discardableResult
    mutating func compactIfNeeded() -> Bool {
        guard storage.shouldCompact else { return false }
        ensureUnique()
        storage.compact()
        return true
    }

    mutating func compact() {
        ensureUnique()
        storage.compact()
    }

    /// 零拷贝遍历存活目录路径字节。返回 `true` 表示完整遍历，`false` 表示回调提前中止。
    @discardableResult
    func forEachLivePath(_ body: (_ offset: Int, _ pathBytes: UnsafeBufferPointer<UInt8>) -> Bool) -> Bool {
        guard storage.liveCount > 0 else { return true }
        let slots = storage.slots
        return storage.pathBytes.withUnsafeBufferPointer { pathSlab in
            var offset = 0
            for slot in slots where slot.alive {
                let pathSlice = UnsafeBufferPointer(
                    rebasing: pathSlab[Int(slot.pathStart) ..< Int(slot.pathStart + slot.pathLen)]
                )
                if !body(offset, pathSlice) { return false }
                offset += 1
            }
            return true
        }
    }

    /// 零拷贝遍历存活目录的全部连续字节切片，避免非命中目录产生任何 `FolderEntries` 或 `String` 分配。
    @discardableResult
    func forEachLiveFolder(
        _ body: (
            _ offset: Int,
            _ pathBytes: UnsafeBufferPointer<UInt8>,
            _ entryBytes: UnsafeBufferPointer<UInt8>,
            _ items: UnsafeBufferPointer<FolderEntries.Item>,
            _ fileCount: Int,
            _ namePairs: UInt64,
            _ hasPronunciations: Bool
        ) -> Bool
    ) -> Bool {
        guard storage.liveCount > 0 else { return true }
        let slots = storage.slots
        return storage.pathBytes.withUnsafeBufferPointer { pathSlab in
            storage.entryBytes.withUnsafeBufferPointer { entrySlab in
                storage.items.withUnsafeBufferPointer { itemSlab in
                    var offset = 0
                    for slot in slots where slot.alive {
                        let pathSlice = UnsafeBufferPointer(
                            rebasing: pathSlab[Int(slot.pathStart) ..< Int(slot.pathStart + slot.pathLen)]
                        )
                        let entrySlice = UnsafeBufferPointer(
                            rebasing: entrySlab[Int(slot.bytesStart) ..< Int(slot.bytesStart + slot.bytesLen)]
                        )
                        let itemSlice = UnsafeBufferPointer(
                            rebasing: itemSlab[Int(slot.itemsStart) ..< Int(slot.itemsStart + slot.itemsLen)]
                        )
                        if !body(
                            offset,
                            pathSlice,
                            entrySlice,
                            itemSlice,
                            Int(slot.fileCount),
                            slot.namePairs,
                            slot.hasPronunciations
                        ) {
                            return false
                        }
                        offset += 1
                    }
                    return true
                }
            }
        }
    }

    func makeIterator() -> Iterator {
        Iterator(storage: storage)
    }
}

/// 发布给查询的值快照。更新一个目录只需复制它所在的分区，各分区也可以独立匹配。
struct IndexedFolders: Sequence {
    typealias Partition = PartitionArena
    // 分区数是 2 的幂，插入和查找使用同一哈希的高位。
    private static let partitionCount = 16
    private(set) var partitions = (0..<partitionCount).map { _ in PartitionArena() }
    let directorySetID = UUID()
    private(set) var pathRevisions = Array(repeating: UInt64(0), count: partitionCount)
    private(set) var fileCount = 0

    var liveFolderCount: Int { partitions.reduce(0) { $0 + $1.liveFolderCount } }
    var deadSlabBytes: Int { partitions.reduce(0) { $0 + $1.deadSlabBytes } }
    var totalSlabBytes: Int { partitions.reduce(0) { $0 + $1.totalSlabBytes } }

    init(_ folders: [String: FolderEntries] = [:]) { merge(folders) }

    subscript(path: String) -> FolderEntries? {
        get {
            var copy = path
            return copy.withUTF8 { bytes in
                let hash = PartitionArena.hashUTF8(bytes)
                let part = PartitionArena.partitionIndex(forHash: hash, partitionCount: partitions.count)
                return partitions[part].get(bytes, hash: hash)
            }
        }
        set {
            let hash = PartitionArena.hashUTF8(path)
            let part = PartitionArena.partitionIndex(forHash: hash, partitionCount: partitions.count)
            let delta = partitions[part].set(path, to: newValue, hash: hash)
            if delta.topologyChanged { pathRevisions[part] &+= 1 }
            fileCount += delta.fileCountDelta
        }
    }

    mutating func merge(_ folders: [String: FolderEntries]) {
        for (path, entries) in folders { self[path] = entries }
    }

    /// 零拷贝筛选路径，避免迭代时物化 `FolderEntries` 或在删除循环中触发整分区 CoW 复制。
    func paths(where predicate: (UnsafeBufferPointer<UInt8>) -> Bool) -> [String] {
        var result: [String] = []
        for partition in partitions {
            partition.forEachLivePath { _, pathBytes in
                if predicate(pathBytes) {
                    result.append(String(decoding: pathBytes, as: UTF8.self))
                }
                return true
            }
        }
        return result
    }

    func makeIterator() -> FlattenSequence<[PartitionArena]>.Iterator {
        partitions.joined().makeIterator()
    }
}
