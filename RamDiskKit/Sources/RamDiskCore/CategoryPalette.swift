extension UsageCategory {
    /// The bar and the legend use this order. It keeps the colors in spectrum order, with the fixed file system cost last.
    public static let displayOrder: [UsageCategory] = [
        .codex, .antigravity, .openCode, .t3Code, .builds, .caches, .temp, .other, .claudeCode, .system,
    ]

    public var hexColor: UInt32 {
        switch self {
        case .codex: 0x3D8BFF
        case .antigravity: 0x14CFBA
        case .openCode: 0x34D058
        case .t3Code: 0xFF2E93
        case .builds: 0xA862FF
        case .caches: 0x1FD3EE
        case .temp: 0xFFD426
        case .other: 0xA3ACBB
        case .claudeCode: 0xFF8A24
        case .system: 0xFF3B50
        }
    }
}
