import CryptoKit
import Foundation
import Testing
@testable import BittyKit

@Suite struct PushTests {
    // RFC 8291, appendix A: the server's test pins its seal to the same example
    let uaPrivate = "q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94"
    let uaPublic = "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"
    let authSecret = "BTBZMqHH6r4Tts7J_aSIgg"
    let sealed = "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27ml"
        + "mlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPT"
        + "pK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN"

    var keys: PushKeys {
        PushKeys(
            privateKey: try! P256.KeyAgreement.PrivateKey(rawRepresentation: unbase64URL(uaPrivate)!),
            auth: unbase64URL(authSecret)!
        )
    }

    @Test func aPushSealedAsTheRFCsExampleOpens() throws {
        #expect(keys.p256dh == uaPublic)
        let opened = try #require(keys.open(unbase64URL(sealed)!))
        #expect(String(decoding: opened, as: UTF8.self) == "When I grow up, I want to be a watermelon")
    }

    @Test func aPushForOtherKeysOrTamperedWithDoesntOpen() {
        #expect(PushKeys().open(unbase64URL(sealed)!) == nil)
        var tampered = unbase64URL(sealed)!
        tampered[tampered.count - 1] ^= 1
        #expect(keys.open(tampered) == nil)
        #expect(keys.open(Data([1, 2, 3])) == nil)
    }

    @Test func theKeysAreKeptAndComeBackTheSame() throws {
        let made = PushKeys()
        let back = try #require(PushKeys(kept: made.kept))
        #expect(back.p256dh == made.p256dh)
        #expect(back.authText == made.authText)
        #expect(PushKeys(kept: Data(count: 10)) == nil)
    }

    @Test func whatAPushSaysIsReadAndWhatsPastOrUnknownIsDropped() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func parse(_ text: String) -> (id: String, pushed: Pushed)? { Pushed.parse(Data(text.utf8), now: now) }
        let message = parse(#"{"msg": "a1", "exp": 1800000100, "kind": "message", "title": "", "text": "Done."}"#)
        #expect(message?.id == "a1")
        #expect(message?.pushed == .message(title: "Bitty", text: "Done."))
        let item = parse(##"{"msg": "a2", "exp": 1800000100, "kind": "chamber", "id": 3, "ref": "r", "title": "#3"}"##)
        #expect(item?.pushed == .item(id: 3, ref: "r", title: "#3", text: ""))
        #expect(parse(#"{"msg": "a3", "exp": 1800000100, "kind": "chamber", "cleared": true}"#)?.pushed == .listed)
        #expect(parse(#"{"msg": "a4", "exp": 1800000100, "kind": "settings"}"#)?.pushed == .settings)
        #expect(parse(#"{"msg": "a5", "exp": 1799999999, "kind": "settings"}"#) == nil)
        #expect(parse(#"{"msg": "a6", "exp": 1800000100, "kind": "something new"}"#) == nil)
        #expect(Pushed.remember(["a1"], id: "a1") == nil)
        #expect(Pushed.remember(Array(repeating: "x", count: 100), id: "a2")?.count == 100)
    }

    @Test func theMessagesKeptForTheWatchAreReadAsTheirPushes() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let kept = try Pushed.kept(Data(#"{"messages": [{"msg": "m1", "exp": 1800000100, "kind": "message", "title": "Bitty", "text": "One."}]}"#.utf8), now: now)
        #expect(kept.map(\.id) == ["m1"])
        #expect(kept.first?.pushed == .message(title: "Bitty", text: "One."))
    }

    @Test func aRegistrationGivesTheTokenInHexWithTheAppAndKeys() {
        let registration = PushRegistration(token: Data([0xab, 0x01]), environment: .sandbox, topic: "com.example.bitty", keys: keys)
        #expect(registration.token == "ab01")
        #expect(registration.p256dh == uaPublic)
        #expect(registration.auth == authSecret)
    }
}
