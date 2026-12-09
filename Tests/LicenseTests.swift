import XCTest

final class LicenseTests: XCTestCase {
    private func service(_ t: MockTransport) -> DodoLicenseService {
        DodoLicenseService(macName: "Test Mac", transport: t, base: "https://dodo.test")
    }

    func testActivateStoresInstanceAndSendsMacName() async throws {
        let t = MockTransport { _ in (#"{"id":"lki_1","name":"Test Mac"}"#, 201) }
        let state = await service(t).activate(key: "  PRO-AAAA bbbb \n")
        XCTAssertEqual(state, .activated(key: "PRO-AAAAbbbb", macs: [LicensedMac(id: "lki_1", name: "Test Mac", isThisMac: true)]))
        XCTAssertEqual(t.urls, ["https://dodo.test/licenses/activate"])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(t.bodyString(0).utf8)) as? [String: String])
        XCTAssertEqual(body, ["license_key": "PRO-AAAAbbbb", "name": "Test Mac"])
    }

    func testActivateErrors() async {
        let wrong = await service(MockTransport { _ in ("{}", 404) }).activate(key: "x1234567")
        XCTAssertEqual(wrong, .wrongKey(key: "x1234567"))
        let inactive = await service(MockTransport { _ in ("{}", 403) }).activate(key: "x1234567")
        XCTAssertEqual(inactive, .wrongKey(key: "x1234567"))
        let full = await service(MockTransport { _ in ("{}", 422) }).activate(key: "x1234567")
        XCTAssertEqual(full, .tooManyMacs(key: "x1234567", macs: []))
        let down = await service(MockTransport { _ in ("oops", 500) }).activate(key: "x1234567")
        XCTAssertEqual(down, .offline(key: "x1234567"))
        let empty = await service(MockTransport { _ in ("{}", 201) }).activate(key: "x1234567")
        XCTAssertEqual(empty, .offline(key: "x1234567"))
    }

    func testNoNetworkIsOffline() async {
        struct Down: HTTPTransport { func send(_ r: URLRequest) async throws -> (Data, Int) { throw URLError(.notConnectedToInternet) } }
        let svc = DodoLicenseService(macName: "M", transport: Down(), base: "https://dodo.test")
        let activated = await svc.activate(key: "x1234567")
        XCTAssertEqual(activated, .offline(key: "x1234567"))
        let check = await svc.validate(key: "x1234567", instanceID: "lki_1")
        XCTAssertEqual(check, .unreachable)
    }

    func testValidateAnswers() async throws {
        let ok = MockTransport { _ in (#"{"valid":true}"#, 200) }
        let a = await service(ok).validate(key: "k1234567", instanceID: "lki_1")
        XCTAssertEqual(a, .valid)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(ok.bodyString(0).utf8)) as? [String: String])
        XCTAssertEqual(body["license_key_instance_id"], "lki_1")
        let revoked = await service(MockTransport { _ in (#"{"valid":false}"#, 200) }).validate(key: "k1234567", instanceID: "i")
        XCTAssertEqual(revoked, .invalid)
        let gone = await service(MockTransport { _ in ("{}", 404) }).validate(key: "k1234567", instanceID: "i")
        XCTAssertEqual(gone, .invalid)
        let err = await service(MockTransport { _ in ("{}", 503) }).validate(key: "k1234567", instanceID: "i")
        XCTAssertEqual(err, .unreachable)
    }

    func testReleaseCallsDeactivate() async {
        let t = MockTransport { _ in ("", 204) }
        let freed = await service(t).release(key: "k1234567", instanceID: "lki_1")
        XCTAssertTrue(freed)
        let stuck = await service(MockTransport { _ in ("", 500) }).release(key: "k1234567", instanceID: "lki_1")
        XCTAssertFalse(stuck)
        XCTAssertEqual(t.urls, ["https://dodo.test/licenses/deactivate"])
    }

    func testRecheckSchedule() {
        let now = Date(timeIntervalSince1970: 10_000_000)
        let day: TimeInterval = 86_400
        XCTAssertTrue(LicenseRecheck.isDue(lastValid: nil, now: now))
        XCTAssertFalse(LicenseRecheck.isDue(lastValid: now.addingTimeInterval(-23 * 3600), now: now))
        XCTAssertTrue(LicenseRecheck.isDue(lastValid: now.addingTimeInterval(-day), now: now))
        XCTAssertEqual(LicenseRecheck.outcome(.valid, lastValid: nil, now: now), .confirmed)
        XCTAssertEqual(LicenseRecheck.outcome(.invalid, lastValid: now, now: now), .revoked)
        XCTAssertEqual(LicenseRecheck.outcome(.unreachable, lastValid: now.addingTimeInterval(-13 * day), now: now), .offlineKeep)
        XCTAssertEqual(LicenseRecheck.outcome(.unreachable, lastValid: now.addingTimeInterval(-15 * day), now: now), .offlineExpired)
        XCTAssertEqual(LicenseRecheck.outcome(.unreachable, lastValid: nil, now: now), .offlineExpired)
        XCTAssertEqual(LicenseRecheck.outcome(.unreachable, lastValid: now.addingTimeInterval(day), now: now), .offlineKeep)
    }

    func testDebugTestKeyNeverTouchesNetwork() async {
        let t = MockTransport { _ in ("{}", 500) }
        let state = await service(t).activate(key: FakeLicenseService.goodKey)
        XCTAssertEqual(state.isActivated, FakeLicenseService.testKeysAllowed)
        XCTAssertTrue(t.requests.isEmpty || !FakeLicenseService.testKeysAllowed)
    }
}
