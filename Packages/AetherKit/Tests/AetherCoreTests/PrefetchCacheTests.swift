import Testing
@testable import AetherCore

@Suite struct PrefetchCacheTests {
    @Test func storesAndReturnsValues() {
        var cache = PrefetchCache<Int, String>(capacity: 4)
        cache.insert("a", for: 1)
        #expect(cache.get(1) == "a")
        #expect(cache.get(2) == nil)
    }

    @Test func evictsTheLeastRecentlyUsedBeyondCapacity() {
        var cache = PrefetchCache<Int, String>(capacity: 4)
        for k in 1...5 { cache.insert("v\(k)", for: k) }
        #expect(cache.get(1) == nil)
        #expect(cache.get(5) == "v5")
        #expect(cache.count == 4)
    }

    @Test func getRefreshesRecency() {
        var cache = PrefetchCache<Int, String>(capacity: 4)
        for k in 1...4 { cache.insert("v\(k)", for: k) }
        _ = cache.get(1)
        cache.insert("v5", for: 5)
        #expect(cache.get(1) == "v1")
        #expect(cache.get(2) == nil)
    }

    @Test func reinsertingReplacesAndRefreshes() {
        var cache = PrefetchCache<Int, String>(capacity: 2)
        cache.insert("a", for: 1)
        cache.insert("b", for: 2)
        cache.insert("a2", for: 1)
        cache.insert("c", for: 3)
        #expect(cache.get(1) == "a2")
        #expect(cache.get(2) == nil)
    }

    @Test func removeDropsAnEntry() {
        var cache = PrefetchCache<Int, String>(capacity: 4)
        cache.insert("a", for: 1)
        cache.remove(1)
        #expect(cache.get(1) == nil)
        #expect(cache.count == 0)
    }
}
