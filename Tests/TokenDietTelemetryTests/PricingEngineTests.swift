import Foundation
import TokenDietCore
import XCTest
@testable import TokenDietTelemetry

final class PricingEngineTests: XCTestCase {
    private let engine = PricingEngine(now: { Date(timeIntervalSince1970: 1_798_000_000) })

    func testMatching() {
        let opus = ModelPrice(input: 4, output: 20, cacheRead: 0.2)
        for id in ["claude-opus-5-6", "cc/claude-opus-5-6", "anthropic/claude-opus-5-6-20261101",
                   "claude-opus-5-6[1m]", "openrouter/anthropic/claude-opus-5-6"] {
            XCTAssertEqual(engine.price(for: id), opus, id)
        }
        XCTAssertEqual(engine.price(for: "claude-haiku-4-5-20251001")?.input, 1)
        XCTAssertEqual(engine.price(for: "cx/gpt-5-2025-08-07")?.input, 1.25)
        XCTAssertEqual(engine.price(for: "gpt-5-mini")?.input, 0.25)
        XCTAssertEqual(engine.price(for: "models/gemini-3-flash-preview")?.output, 3)
        XCTAssertEqual(engine.price(for: "claude-opus-5")?.input, 5)
        for id in ["", "/", "gpt-5-turbo", "gpt-50", "claude-opus-5-9", "claude-opus", "o3-pro", "gemini-3-pro"] {
            XCTAssertNil(engine.price(for: id), id)
        }
        for id in ["claude-opus-4-6", "claude-sonnet-4-6", "claude-sonnet-5-6", "claude-haiku-5-5", "gpt-5-codex",
                   "o3", "o4-mini", "gemini-2.5-pro", "gemini-2.5-flash", "gemini-3-flash"] {
            XCTAssertNotNil(engine.price(for: id), id)
        }
    }

    func testScheduledGeminiPriceChange() {
        let after = PricingEngine(now: { Date(timeIntervalSince1970: 1_798_790_400) })
        XCTAssertEqual(engine.price(for: "gemini-2.5-pro")?.input, 0.75)
        XCTAssertEqual(after.price(for: "gemini-3.8-flash")?.input, 1.5)
    }

    func testSavingsFollowCacheMix() {
        let model = "claude-opus-5-6"  // input 4, cache read 0.2
        func saved(_ usage: TokenUsage) -> Double { engine.savedUSD(model: model, savedTokens: 1_000_000, usage: usage) }
        XCTAssertEqual(saved(TokenUsage()), 4, accuracy: 1e-12)
        XCTAssertEqual(saved(TokenUsage(input: 100, output: 999)), 4, accuracy: 1e-12)
        XCTAssertEqual(saved(TokenUsage(cacheRead: 100)), 0.2, accuracy: 1e-12)
        XCTAssertEqual(saved(TokenUsage(input: 10, cacheRead: 80, cacheWrite: 10)), 0.96, accuracy: 1e-12)
        XCTAssertEqual(engine.savedUSD(model: "mystery", savedTokens: 500, usage: TokenUsage()), 0)
        XCTAssertEqual(engine.savedUSD(model: model, savedTokens: -5, usage: TokenUsage()), 0)
    }
}
