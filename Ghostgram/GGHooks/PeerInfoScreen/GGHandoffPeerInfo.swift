import GGHooks

func ggHandoffPeerInfo(_ controller: PeerInfoScreenImpl, appeared: Bool) {
    GGHandoffHooks.notify(GGHandoffScreen(
        context: controller.context,
        kind: .info(peerId: controller.peerId, chatLocation: controller.chatLocation, isOwn: controller.isSettings || controller.isMyProfile),
        controller: controller,
        appeared: appeared
    ))
}
