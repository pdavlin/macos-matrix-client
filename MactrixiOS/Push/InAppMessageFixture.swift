import Models
import PhotosUI
import SwiftUI

#if DEBUG
    /// Sends sample pushes to the in-app banner of a fixture screen
    /// (MATRIX-298), through the app's rule, for simulator screenshots with
    /// no account. The first one comes 2 seconds after the launch.
    ///
    /// With `<prefix>` the argument of the fixture screen:
    /// - `<prefix>Banner`: a message in a group that is not on screen.
    /// - `<prefix>BannerDM`: with `Banner`, a direct message replaces it
    ///   after 2 more seconds.
    /// - `<prefix>Picker`: the system photo picker is open from the launch
    ///   until 5 seconds later.
    struct InAppMessageFixture: ViewModifier {
        let prefix: String

        @State private var scene = InAppMessageScene()
        @State private var showsPicker = false
        @State private var photos: [PhotosPickerItem] = []

        func body(content: Content) -> some View {
            content
                .photosPicker(isPresented: $showsPicker, selection: $photos)
                .environment(\.inAppMessageScene, scene)
                .onAppear { scene.phase = .active }
                .task { await show() }
                .task { await showPicker() }
        }

        private func isLaunched(_ name: String) -> Bool {
            ProcessInfo.processInfo.arguments.contains(prefix + name)
        }

        private func showPicker() async {
            guard isLaunched("Picker") else { return }
            showsPicker = true
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            showsPicker = false
        }

        private func show() async {
            guard isLaunched("Banner") else { return }
            let center = InAppMessageCenter()
            center.add(scene)
            var messages = [InAppMessage(
                target: NotificationTarget(roomId: "!design", eventId: "$1"),
                chat: ChatListRowModel(id: "!design", title: "Design Team", network: .slack),
                sender: "Ada Lovelace",
                text: "The new icons are in the shared folder. Can you look at the dark ones before the review at three?"
            )]
            if isLaunched("BannerDM") {
                messages.append(InAppMessage(
                    target: NotificationTarget(roomId: "!grace", eventId: "$2"),
                    chat: ChatListRowModel(id: "!grace", title: "Grace Hopper", isDirect: true),
                    sender: "",
                    text: "Lunch?"
                ))
            }
            for message in messages {
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                center.show(message, for: ForegroundPush(target: message.target), document: MergedChatDocument())
            }
        }
    }
#endif
