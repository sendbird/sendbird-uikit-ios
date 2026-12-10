//
//  SBUBaseSelectUserViewModel.swift
//  SendbirdUIKit
//
//  Created by Tez Park on 2021/09/29.
//  Copyright © 2021 Sendbird, Inc. All rights reserved.
//

import UIKit
import SendbirdChatSDK

public protocol SBUBaseSelectUserViewModelDelegate: SBUCommonViewModelDelegate {
    /// Called when the user list has been changed.
    func baseSelectedUserViewModel(
        _ viewModel: SBUBaseSelectUserViewModel,
        didChangeUserList users: [SBUUser]?,
        needsToReload: Bool
    )
    
    /// Called when the selected user list has been updated.
    func baseSelectedUserViewModel(
        _ viewModel: SBUBaseSelectUserViewModel,
        didUpdateSelectedUsers selectedUsers: [SBUUser]?
    )
}

public protocol SBUBaseSelectUserViewModelDataSource: AnyObject {
    /// When creating and using a user list directly, overriding this function and return the next user list.
    /// Make this function return the next list each time it is called.
    /// - Returns: next user list
    func nextUserList() -> [SBUUser]?
}

open class SBUBaseSelectUserViewModel: SBUBaseViewModel {
    // MARK: - Constants
    static let limit: UInt = 20
    /// 참여자만 든 페이지를 이어 읽는 최대 횟수. 같은 페이지를 끝없이 주는 dataSource 를 멈추기 위한 값이다.
    /// iPhone main 스레드의 1 MiB 기준으로 예전 최적화 빌드의 약 3,000 재귀 단계, 최대 약 6,000회 읽기보다 넉넉히 둔다.
    static let maxJoinedOnlyPageReads = 10_000
    
    // MARK: - Property (Public)
    public internal(set) var channel: BaseChannel?
    public internal(set) var channelURL: String?
    public internal(set) var channelType: ChannelType = .group
    
    @SBUAtomic public internal(set) var userList: [SBUUser] = []
    @SBUAtomic public internal(set) var selectedUserList: Set<SBUUser> = []
    
    public var userListQuery: ApplicationUserListQuery?
    public var memberListQuery: MemberListQuery?
    public var participantListQuery: ParticipantListQuery?
    
    public internal(set) var inviteListType: ChannelInviteListType = .users

    public private(set) var joinedUserIds: Set<String> = []
    
    // MARK: - Property (Private)
    weak var baseDelegate: SBUBaseSelectUserViewModelDelegate?
    weak var baseDataSource: SBUBaseSelectUserViewModelDataSource?
    
    var baseDelegates = WeakDelegateStorage<SBUBaseSelectUserViewModelDelegate>()
    
    internal var customUserListQuery: ApplicationUserListQuery?
    internal var customMemberListQuery: MemberListQuery?
    internal var customParticipantListQuery: ParticipantListQuery?
    
    @SBUAtomic private(set) var customizedUsers: [SBUUser]?
    internal var useCustomizedUsers = false

    @SBUAtomic private var isLoading = false
    
    // MARK: - Life Cycle
    public init(
        channel: BaseChannel? = nil,
        channelURL: String? = nil,
        channelType: ChannelType = .group,
        users: [SBUUser]? = nil,
        inviteListType: ChannelInviteListType,
        userListQuery: ApplicationUserListQuery? = nil,
        memberListQuery: MemberListQuery? = nil,
        participantListQuery: ParticipantListQuery? = nil,
        delegate: SBUBaseSelectUserViewModelDelegate? = nil,
        dataSource: SBUBaseSelectUserViewModelDataSource? = nil
    ) {
        super.init()
        
        self.baseDelegate = delegate
        self.baseDataSource = dataSource
        
        self.baseDelegates.addDelegate(delegate, type: .uikit)
        
        if let channel = channel {
            self.channel = channel
            self.channelURL = channel.channelURL
        } else if let channelURL = channelURL {
            self.channelURL = channelURL
        }
        
        guard let channelURL = self.channelURL else { return }
        self.initializeAndLoad(
            channelURL: channelURL,
            channelType: channelType,
            users: users,
            inviteListType: inviteListType,
            userListQuery: userListQuery,
            memberListQuery: memberListQuery,
            participantListQuery: participantListQuery
        )
    }
    
    func initializeAndLoad(
        channelURL: String,
        channelType: ChannelType = .group,
        users: [SBUUser]? = nil,
        inviteListType: ChannelInviteListType,
        userListQuery: ApplicationUserListQuery? = nil,
        memberListQuery: MemberListQuery? = nil,
        participantListQuery: ParticipantListQuery? = nil
    ) {
        self.channelURL = channelURL
        self.channelType = channelType
        
        self.inviteListType = inviteListType
        
        if let userListQuery { self.userListQuery = userListQuery }
        if let memberListQuery { self.memberListQuery = memberListQuery }
        if let participantListQuery { self.participantListQuery = participantListQuery }
        
        if let users { self.customizedUsers = users }
        self.useCustomizedUsers = (users?.count ?? 0) > 0

        self.loadChannel(channelURL: channelURL, type: channelType)
    }
    
    // MARK: - Channel related
    public func loadChannel(channelURL: String, type: ChannelType) {
        self.baseDelegates.forEach { $0.shouldUpdateLoadingState(true) }
        
        SendbirdUI.connectIfNeeded { [weak self] _, error in
            guard let self = self else { return }
            
            if let error = error {
                self.baseDelegates.forEach { $0.shouldUpdateLoadingState(false) }
                self.baseDelegates.forEach { $0.didReceiveError(error, isBlocker: false) }
            } else {
                let completionHandler: ((BaseChannel?, SBError?) -> Void) = { [weak self] channel, error in
                    guard let self = self else { return }
                    
                    if let error = error {
                        self.baseDelegates.forEach { $0.shouldUpdateLoadingState(false) }
                        self.baseDelegates.forEach { $0.didReceiveError(error, isBlocker: false) }
                    } else if let channel = channel {
                        self.channel = channel
                        self.loadNextUserList(reset: true, users: self.customizedUsers)
                    }
                }
                
                switch type {
                case .group:
                    GroupChannel.getChannel(url: channelURL, completionHandler: completionHandler)
                case .open:
                    OpenChannel.getChannel(url: channelURL, completionHandler: completionHandler)
                default:
                    break
                }
            }
        }
    }
    
    // MARK: - Prepare datas
    func prepareDatas() {
        guard self.inviteListType == .users else { return }
        guard let channel = self.channel as? GroupChannel else { return }
        
        prepareJoinedUserIds(channel.members)
    }
    
    func prepareJoinedUserIds(_ members: [User]) {
        let joinedMemberList = members.sbu_convertUserList()
        if joinedMemberList.count > 0 {
            self.joinedUserIds = Set(joinedMemberList.sbu_getUserIds())
        }
    }
    
    // MARK: - List handling
    
    /// Load user list.
    ///
    /// If want using your custom user list, filled `users` with your custom user list.
    ///
    /// - Parameters:
    ///   - reset: `true` is reset user list and load new list
    ///   - users: customized `SBUUser` array for add to user list
    public func loadNextUserList(reset: Bool, users: [SBUUser]? = nil) {
        if self.isLoading { return }
        self.isLoading = true
        
        if reset {
            self.userListQuery = nil
            self.memberListQuery = nil
            self.participantListQuery = nil
            self.userList = []
            
            self.prepareDatas()
            
            Log.info("[Request] User List")
        } else {
            Log.info("[Request] Next user List")
        }

        if let users = users {
            // Customized user list
            Log.info("\(users.count) customized users have been added.")
            
            self.isLoading = false
            self.appendUsersWithFiltering(users: users)
        } else if !self.useCustomizedUsers {
            switch self.inviteListType {
            case .users:
                self.loadNextApplicationUserList()
            case .operators:
                if self.channelType == .group {
                    self.loadNextChannelMemberList()
                } else if self.channelType == .open {
                    self.loadNextChannelParticipantList()
                }
            default:
                break
            }
        } else {
            // 커스텀 목록에서 users 가 없으면 목록 끝이다. 로딩 상태를 풀어 뒤의 reset 과 다음 목록 요청을 막지 않는다.
            self.isLoading = false
        }
    }
    
    /// This function loads application user list.
    ///
    /// If you want to call a list of users, use the `loadNextUserList(reset:users:)` function.
    /// - Warning: Use this function only when you need to call `ApplicationUserList` alone.
    private func loadNextApplicationUserList() {
        if self.userListQuery == nil {
            if self.customUserListQuery != nil {
                self.userListQuery = self.customUserListQuery
            } else {
                let params = ApplicationUserListQueryParams()
                params.limit = SBUBaseSelectUserViewModel.limit
                self.userListQuery = SendbirdChat.createApplicationUserListQuery(params: params)
            }
        }
        
        guard self.userListQuery?.hasNext == true else {
            self.isLoading = false
            self.baseDelegates.forEach { $0.shouldUpdateLoadingState(false) }
            Log.info("All users have been loaded.")
            return
        }
        
        self.userListQuery?.loadNextPage(completionHandler: { [weak self] users, error in
            guard let self = self else { return }
            defer {
                self.isLoading = false
                self.baseDelegates.forEach { $0.shouldUpdateLoadingState(false) }
            }
            
            if let error = error {
                self.baseDelegates.forEach { $0.didReceiveError(error, isBlocker: false) }
                return
            }
            guard let users = users?.sbu_convertUserList() else { return }
            Log.info("[Response] \(users.count) users")
            guard !users.isEmpty else { return }
            
            self.appendUsersWithFiltering(users: users)
        })
    }
    
    private func appendUsersWithFiltering(users: [SBUUser]) {
        defer {
            self.isLoading = false
            self.baseDelegates.forEach { $0.shouldUpdateLoadingState(false) }
        }
        
        // Super,Broadcast channel does not contain all information in joined members.
        if let channel = channel as? GroupChannel,
           (channel.isBroadcast || channel.isSuper) {
            self.userList += users
            self.baseDelegates.forEach { $0.baseSelectedUserViewModel(
                self,
                didChangeUserList: self.userList,
                needsToReload: true
            ) }
            return
        }

        guard !self.joinedUserIds.isEmpty else {
            self.userList += users
            self.baseDelegates.forEach { $0.baseSelectedUserViewModel(
                self,
                didChangeUserList: self.userList,
                needsToReload: true
            ) }
            return
        }
        
        var filteredUsers = users.filter { joinedUserIds.contains($0.userId) == false }
        if filteredUsers.isEmpty, self.useCustomizedUsers {
            // 다음 목록을 재귀로 받으면 이미 참여한 사용자만 계속 주는 dataSource 에서 스택이 넘친다. 여기서 이어 읽는다.
            // dataSource 는 부를 때마다 다음 목록을 주므로 한 번씩만 읽는다. 목록 끝은 nil 이나 빈 배열이다.
            var reads = 0
            while filteredUsers.isEmpty,
                  let nextUsers = self.baseDataSource?.nextUserList(), !nextUsers.isEmpty {
                reads += 1
                filteredUsers = nextUsers.filter { joinedUserIds.contains($0.userId) == false }
                // 참여자만 든 페이지를 끝없이 주는 dataSource 는 고정 상한에서 멈춘다. 목록 끝과 구분해 남긴다.
                if filteredUsers.isEmpty, reads >= Self.maxJoinedOnlyPageReads {
                    Log.warning("Stopped reading next user lists after \(reads) pages of joined users only.")
                    break
                }
            }
        }
        
        if filteredUsers.isEmpty {
            guard !self.useCustomizedUsers else { return }
            // FIXME: member list 다음 목록을 제대로 못가져옴. 우선 loading 상태 해제가 되야하고, 해제가되면, 리스트 받아오는게 이미 가져온 목록이 있어도 limit 만큼 가져와야함
            self.loadNextUserList(reset: false, users: nil)
        } else {
            self.userList += filteredUsers
            self.baseDelegates.forEach { $0.baseSelectedUserViewModel(
                self,
                didChangeUserList: self.userList,
                needsToReload: true
            ) }
        }
    }
    
    /// This function loads channel member list.
    ///
    /// If you want to call a list of users, use the `loadNextUserList(reset:users:)` function.
    /// - Warning: Use this function only when you need to call `MemberList` alone.
    private func loadNextChannelMemberList() {
        if self.memberListQuery == nil {
            if self.customMemberListQuery != nil {
                self.memberListQuery = self.customMemberListQuery
            } else {
                if let channel = self.channel as? GroupChannel {
                    let params = MemberListQueryParams()
                    params.limit = SBUBaseSelectUserViewModel.limit
                    params.operatorFilter = .nonOperator
                    self.memberListQuery = channel.createMemberListQuery(params: params)
                } else {
                    let error = SBError(domain: "Cannot create the memberListQuery.", code: -1, userInfo: nil)
                    self.baseDelegates.forEach { $0.shouldUpdateLoadingState(false) }
                    self.baseDelegates.forEach { $0.didReceiveError(error) }
                    return
                }
            }
        }
        
        guard self.memberListQuery?.hasNext == true else {
            self.isLoading = false
            self.baseDelegates.forEach { $0.shouldUpdateLoadingState(false) }
            Log.info("All members have been loaded.")
            return
        }
        
        self.memberListQuery?.loadNextPage(completionHandler: { [weak self] members, error in
            guard let self = self else { return }
            defer {
                self.isLoading = false
                self.baseDelegates.forEach { $0.shouldUpdateLoadingState(false) }
            }
            
            if let error = error {
                self.baseDelegates.forEach { $0.didReceiveError(error, isBlocker: false) }
                return
            }
        
            guard let members = members?.sbu_convertUserList() else { return }
            Log.info("[Response] \(members.count) members")
            guard !members.isEmpty else { return }
            
            self.userList += members
            self.baseDelegates.forEach { $0.baseSelectedUserViewModel(
                self,
                didChangeUserList: self.userList,
                needsToReload: true
            ) }
        })
    }
    
    /// This function loads channel participant list.
    ///
    /// If you want to call a list of users, use the `loadNextUserList(reset:users:)` function.
    /// - Warning: Use this function only when you need to call `MemberList` alone.
    private func loadNextChannelParticipantList() {
        if self.participantListQuery == nil {
            if self.customParticipantListQuery != nil {
                self.participantListQuery = self.customParticipantListQuery
            } else {
                if let channel = self.channel as? OpenChannel {
                    let params = ParticipantListQueryParams()
                    params.limit = SBUBaseSelectUserViewModel.limit
                    self.participantListQuery = channel.createParticipantListQuery(params: params)
                } else {
                    let error = SBError(domain: "Cannot create the participantListQuery.", code: -1, userInfo: nil)
                    self.baseDelegates.forEach { $0.shouldUpdateLoadingState(false) }
                    self.baseDelegates.forEach { $0.didReceiveError(error) }
                    return
                }
            }
        }
        
        guard self.participantListQuery?.hasNext == true else {
            self.isLoading = false
            self.baseDelegates.forEach { $0.shouldUpdateLoadingState(false) }
            Log.info("All participants have been loaded.")
            return
        }
        
        self.participantListQuery?.loadNextPage(completionHandler: { [weak self, weak channel] users, error in
            guard let self = self, let channel = channel else { return }
            defer {
                self.isLoading = false
                self.baseDelegates.forEach { $0.shouldUpdateLoadingState(false) }
            }
            
            if let error = error {
                self.baseDelegates.forEach { $0.didReceiveError(error, isBlocker: false) }
                return
            }
        
            guard let users = users?.sbu_convertUserList() else { return }
            Log.info("[Response] \(users.count) participants")
            guard !users.isEmpty else { return }
            
            self.userList += users.sbu_updateOperatorStatus(channel: channel)
            self.baseDelegates.forEach { $0.baseSelectedUserViewModel(
                self,
                didChangeUserList: self.userList,
                needsToReload: true
            ) }
        })
    }
    
    /// This function pre-loads user list.
    ///
    /// When a part of the Tableview is displayed, then this function is load the next user list.
    ///
    /// - Parameter indexPath: TableView's indexpath
    public func preLoadNextUserList(indexPath: IndexPath) {
        var queryCheck = false
        switch self.inviteListType {
        case .users:
            queryCheck = (self.userListQuery?.hasNext == true && self.userListQuery != nil)
        case .operators:
            if self.channelType == .group {
                queryCheck = (self.memberListQuery?.hasNext == true && self.memberListQuery != nil)
            } else if self.channelType == .open {
                queryCheck = (self.participantListQuery?.hasNext == true && self.participantListQuery != nil)
            }
        default:
            break
        }
        
        if self.userList.count > 0,
            (self.useCustomizedUsers || queryCheck),
            indexPath.row == (self.userList.count - Int(SBUBaseSelectUserViewModel.limit)/2),
            !self.isLoading {
            let nextUserList = self.baseDataSource?.nextUserList()
            self.loadNextUserList(
                reset: false,
                users: self.useCustomizedUsers ? nextUserList : nil
            )
        }
    }
        
    /// This function resets the user list.
    public func resetUserList() {
        self.loadNextUserList(reset: true, users: self.customizedUsers)
    }
    
    // MARK: - Select user
    
    /// This function selects or deselects user.
    /// - Parameter user: `SBUUser` object
    public func selectUser(user: SBUUser) {
        if let index = self.selectedUserList.firstIndex(where: { $0.userId == user.userId }) {
            self.selectedUserList.remove(at: index)
        } else {
            self.selectedUserList.insert(user)
        }
        
        Log.info("Selected user: \(user)")
        
        self.baseDelegates.forEach { $0.baseSelectedUserViewModel(
            self,
            didUpdateSelectedUsers: Array(self.selectedUserList)
        ) }
    }
}
