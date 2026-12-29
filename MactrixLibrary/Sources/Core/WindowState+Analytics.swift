import Models

/// MATRIX-330: the window's part of `room.open` and `room.close`.
public extension WindowState {
    /// Says how the user asked for `selection`, for a path that sets the
    /// selection without `open(_:from:)`.
    func noteOpenSource(_ source: AnalyticsEvent.RoomOpenSource, for selection: ChatSelection?) {
        analyticsOpen = (selection, source)
    }

    /// How the user asked for `selection`, once. `window` in a single-room
    /// window and `other` in a main window when the window does not know.
    func takeOpenSource(for selection: ChatSelection?) -> AnalyticsEvent.RoomOpenSource {
        defer { analyticsOpen = nil }
        guard let analyticsOpen, analyticsOpen.selection == selection else { return isSingleRoomWindow ? .window : .other }
        return analyticsOpen.source
    }
}

extension WindowState {
    /// The room that goes away ends its visit.
    func endAnalyticsVisit(entering newValue: SelectedScreen) {
        if case let .joinedRoom(old) = selectedScreen, newValue.joinedTimeline !== old {
            old.endVisit()
        }
    }
}
