/// Which of a hub's addresses to use. The Mac app and the iPhone app compile this file.
public enum RoutePick {
    /// The fastest answer from the expected node. With no node known yet, the first address's answer decides,
    /// else the fastest's: an address that answers as another node is never used.
    public static func pick(_ answers: [(address: String, node: String, seconds: Double)], first: String,
                            expected: String?) -> (address: String, node: String)? {
        let want = expected ?? answers.first { $0.address == first }?.node ?? answers.min { $0.seconds < $1.seconds }?.node
        guard let best = answers.filter({ $0.node == want }).min(by: { $0.seconds < $1.seconds }) else { return nil }
        return (best.address, best.node)
    }
}
