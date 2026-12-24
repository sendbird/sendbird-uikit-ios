//
//  SampleUsers.swift
//  QuickStart
//

import Foundation
import SendbirdChatSDK

/// The test users that the sample offers when you create a channel or invite members.
///
/// The sample does not request the application's user list, so **Allow retrieving user list** can stay off
/// in the Sendbird Dashboard. In production, get the users that a user can chat with from your own server.
enum SampleUsers {
    /// Replace them with the user IDs of test users in your own application. Never put an access token here.
    static let userIds = ["sample-alice", "sample-bob"]

    /// The test users without the current user.
    static var selectable: [SBUUser] {
        userIds
            .filter { $0 != SBUGlobals.currentUser?.userId }
            .map { SBUUser(userId: $0, nickname: $0) }
    }

    /// Makes every screen that creates a channel or invites members show the test users. Call it once, before showing a screen.
    static func useInUserSelection() {
        SBUViewModelSet.CreateGroupChannelViewModel = SampleCreateChannelViewModel.self
        SBUViewModelSet.InviteUserViewModel = SampleInviteUserViewModel.self
    }
}

private class SampleCreateChannelViewModel: SBUCreateChannelViewModel {
    required init(
        channelType: ChannelCreationType = .group,
        users: [SBUUser]? = nil,
        delegate: SBUCreateChannelViewModelDelegate? = nil,
        dataSource: SBUCreateChannelViewModelDataSource? = nil
    ) {
        super.init(
            channelType: channelType,
            users: users ?? SampleUsers.selectable,
            delegate: delegate,
            dataSource: dataSource
        )
    }
}

private class SampleInviteUserViewModel: SBUInviteUserViewModel {
    required init(
        channel: BaseChannel? = nil,
        channelURL: String? = nil,
        channelType: ChannelType = .group,
        users: [SBUUser]? = nil,
        userListQuery: ApplicationUserListQuery? = nil,
        memberListQuery: MemberListQuery? = nil,
        delegate: SBUInviteUserViewModelDelegate? = nil,
        dataSource: SBUInviteUserViewModelDataSource? = nil
    ) {
        super.init(
            channel: channel,
            channelURL: channelURL,
            channelType: channelType,
            users: users ?? SampleUsers.selectable,
            userListQuery: userListQuery,
            memberListQuery: memberListQuery,
            delegate: delegate,
            dataSource: dataSource
        )
    }
}
