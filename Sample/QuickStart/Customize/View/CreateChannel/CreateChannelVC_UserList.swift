//
//  CreateChannelVC_UserList.swift
//  SendbirdUIKit-Sample
//
//  Created by Tez Park on 2020/07/07.
//  Copyright © 2020 SendBird, Inc. All rights reserved.
//

import UIKit
import SendbirdChatSDK

/// -------------------------------------------------------------------
/// This section is related to using the custom user list. (Overriding)
/// -------------------------------------------------------------------
class CreateChannelVC_UserList: SBUCreateChannelViewController {
    public var dummyUserList: [SBUUser] = []
    public var dummyUserListPage = 0
    
    /// When creating and using a user list directly, overriding this function and return the next user list.
    open override func createChannelViewModel(
        _ viewModel: SBUCreateChannelViewModel,
        nextUserListForChannelType channelType: ChannelCreationType) -> [SBUUser]?
    {
        let startIdx = dummyUserListPage*10
        let endIdx = (dummyUserListPage+1)*10
        
        var userList: [SBUUser] = []
        guard dummyUserList.count >= endIdx, dummyUserList.count != 0 else { return nil }
        
        for i in startIdx..<endIdx {
            userList += [dummyUserList[i]]
        }
        dummyUserListPage += 1
            
        return userList
    }
}

/// -------------------------------------------------------------------
/// This section is related to using the custom user list. (Function call)
/// -------------------------------------------------------------------
extension CreateChannelVC_UserList {
    func loadCustomUserList() {
        // If you use a list of users who have internally generated relationship data,
        // you can use it as follows:
        // Case: 1st list call
        let users: [SBUUser] = [] // Include a list of users you have created here.
        self.viewModel?.loadNextUserList(reset: true, users: users)
    }
    
    func loadNextCustomUserList() {
        // If you use a list of users who have internally generated relationship data,
        // you can use it as follows:
        // Case: next list call
        let users: [SBUUser] = [] // Include a list of users you have created here.
        self.viewModel?.loadNextUserList(reset: false, users: users)
    }

    func customCreateChannelAction() {
        // The createChannel(userIds:) function allows you to use user list objects that you manage yourself.
        let users: [SBUUser] = [] // Include a list of users you have created here.
        let userIds = users.sbu_getUserIds()
        self.viewModel?.createChannel(userIds: userIds)
    }
}


/// This function gets dummy users for testing.
extension CreateChannelVC_UserList {
    public func loadDummyUsers(completionHandler: @escaping () -> Void) {
        // The sample uses its own test users, so it doesn't need the application's user list.
        // In production, get the users that a user can chat with from your own server.
        self.dummyUserList = SampleUsers.selectable
        completionHandler()
    }
}
