import Foundation
import MatrixRustSDK

// MARK: - Session verification requests

public extension MatrixClient {
    func declineVerificationRequest(request: SessionVerificationRequestDetails) async throws {
        // One controller for both calls: a sign-out sets `client` to nil.
        let controller = try await client.getSessionVerificationController()
        try await controller.acknowledgeVerificationRequest(
            senderId: request.senderProfile.userId, flowId: request.flowId
        )
        try await controller.cancelVerification()
    }

    func acceptVerificationRequest(request: SessionVerificationRequestDetails) async throws {
        // One controller for both calls: a sign-out sets `client` to nil.
        let controller = try await client.getSessionVerificationController()
        try await controller.acknowledgeVerificationRequest(
            senderId: request.senderProfile.userId, flowId: request.flowId
        )
        try await controller.acceptVerificationRequest()
    }

    func requestDeviceVerification() async throws {
        try await client.getSessionVerificationController().requestDeviceVerification()
    }
}
