import Testing
import VaultSpecAccount
@testable import PassCore

/// Waiting for the phone to approve a sign-in: what ends the wait, and what only means "ask again".
@MainActor
struct PhoneApprovalTests {
    @Test func aDroppedConnectionDoesNotEndTheWait() {
        #expect(PassStore.isPassing(APIClient.Failure.offline))
        #expect(PassStore.isPassing(AccountClientError.offline))
        #expect(PassStore.isPassing(APIClient.Failure(status: 503, code: "error", message: "")))
        #expect(PassStore.isPassing(AccountClientError.server(status: 429, code: "too_many_requests", message: "")))
    }

    @Test func aRefusalDoes() {
        #expect(!PassStore.isPassing(AccountClientError.server(status: 401, code: "approval_denied", message: "")))
        #expect(!PassStore.isPassing(AccountClientError.server(status: 410, code: "approval_expired", message: "")))
        #expect(!PassStore.isPassing(APIClient.Failure(status: 401, code: "approval_denied", message: "")))
        #expect(!PassStore.isPassing(PassStore.Failure.wrongPassword))
    }
}
