import Foundation

public extension AnalyticsEvent {
    /// The ingest API's `name` of each case: lowercase dot words.
    enum Name: String, CaseIterable, Sendable {
        case appLaunch = "app.launch"
        case appForeground = "app.foreground"
        case appBackground = "app.background"
        case syncState = "sync.state"
        case roomOpen = "room.open"
        case roomClose = "room.close"
        case messageSend = "message.send"
        case messageSendFailed = "message.send_failed"
        case messageEditOwn = "message.edit_own"
        case messageRedactOwn = "message.redact_own"
        case timelineBackPaginate = "timeline.back_paginate"
        case readMark = "read.mark"
        case searchRun = "search.run"
        case searchOpenResult = "search.open_result"
        case commandInvoke = "command.invoke"
        case notificationOpen = "notification.open"
        case notificationAction = "notification.action"
        case error = "app.error"
        case feedbackSent = "feedback.sent"
        case linkPreviewFetch = "link_preview.fetch"
    }

    var name: Name {
        switch self {
        case .appLaunch: .appLaunch
        case .appForeground: .appForeground
        case .appBackground: .appBackground
        case .syncState: .syncState
        case .roomOpen: .roomOpen
        case .roomClose: .roomClose
        case .messageSend: .messageSend
        case .messageSendFailed: .messageSendFailed
        case .messageEditOwn: .messageEditOwn
        case .messageRedactOwn: .messageRedactOwn
        case .timelineBackPaginate: .timelineBackPaginate
        case .readMark: .readMark
        case .searchRun: .searchRun
        case .searchOpenResult: .searchOpenResult
        case .commandInvoke: .commandInvoke
        case .notificationOpen: .notificationOpen
        case .notificationAction: .notificationAction
        case .error: .error
        case .feedbackSent: .feedbackSent
        case .linkPreviewFetch: .linkPreviewFetch
        }
    }

    /// The ingest API's `props`: a flat object of scalar values. A prop
    /// with no value is left out, so a batch never has a JSON null.
    var props: [String: AnalyticsValue] {
        allProps.filter { $0.value != .null }
    }

    private var allProps: [String: AnalyticsValue] {
        switch self {
        case let .appLaunch(cold, msToChatList):
            ["cold": .bool(cold), "ms_to_chat_list": .int(msToChatList)]
        case let .appForeground(backgroundMs):
            ["background_ms": .int(backgroundMs)]
        case let .appBackground(activeMs):
            ["active_ms": .int(activeMs)]
        case let .syncState(state, previous, msInPrevious):
            ["state": .raw(state), "previous": .raw(previous), "ms_in_previous": .int(msInPrevious)]
        case let .roomOpen(roomID, visitID, source, network, unread, mentions, msToFirstRows):
            [
                "room_id": .string(roomID.rawValue),
                "visit_id": .string(visitID.uuidString.lowercased()),
                "source": .raw(source),
                "network": .string(network?.rawValue ?? "matrix"),
                "unread": .int(unread),
                "mentions": .int(mentions),
                "ms_to_first_rows": .int(msToFirstRows),
            ]
        case let .roomClose(roomID, visitID, dwellMs, sent, backPages):
            [
                "room_id": .string(roomID.rawValue),
                "visit_id": .string(visitID.uuidString.lowercased()),
                "dwell_ms": .int(dwellMs),
                "sent": .int(sent),
                "back_pages": .int(backPages),
            ]
        case let .messageSend(roomID, kind, length, msToAck):
            ["room_id": .string(roomID.rawValue), "kind": .raw(kind), "length": .int(length), "ms_to_ack": .int(msToAck)]
        case let .messageSendFailed(roomID, kind, reason):
            ["room_id": .string(roomID.rawValue), "kind": .raw(kind), "reason": .string(reason.rawValue)]
        case let .messageEditOwn(roomID, seconds), let .messageRedactOwn(roomID, seconds):
            ["room_id": .string(roomID.rawValue), "seconds_since_send": .int(seconds)]
        case let .timelineBackPaginate(roomID, ms, result):
            ["room_id": .string(roomID.rawValue), "ms": .int(ms), "result": .raw(result)]
        case let .readMark(roomID, action, source):
            ["room_id": .string(roomID.rawValue), "action": .raw(action), "source": .raw(source)]
        default:
            otherProps
        }
    }

    /// The props of the cases after `readMark`, apart so that each switch
    /// stays small.
    private var otherProps: [String: AnalyticsValue] {
        switch self {
        case let .searchRun(surface, queryLength, results, ms):
            ["surface": .raw(surface), "query_length": .int(queryLength), "results": .int(results), "ms": .int(ms)]
        case let .searchOpenResult(index):
            ["index": .int(index)]
        case let .commandInvoke(command, via):
            ["command": .raw(command), "via": .raw(via)]
        case let .notificationOpen(roomID, kind):
            ["room_id": .string(roomID.rawValue), "kind": .raw(kind)]
        case let .notificationAction(action):
            ["action": .raw(action)]
        case let .error(area, code):
            ["area": .raw(area), "code": .string(code.rawValue)]
        case let .feedbackSent(hasScreenshot, length):
            ["has_screenshot": .bool(hasScreenshot), "length": .int(length)]
        case let .linkPreviewFetch(result):
            ["result": .raw(result)]
        default:
            [:]
        }
    }
}
