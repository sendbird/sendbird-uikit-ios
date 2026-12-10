//
//  SBUUserListViewModel.swift
//  SendbirdUIKit
//
//  Created by Hoon Sung on 2021/03/15.
//  Copyright © 2021 Sendbird, Inc. All rights reserved.
//

import Foundation
import SendbirdChatSDK

public protocol SBUUserListViewModelDelegate: SBUCommonViewModelDelegate {
    /// Called when the users has been changed
    func userListViewModel(
        _ viewModel: SBUUserListViewModel,
        didChangeUsers users: [SBUUser],
        needsToReload: Bool
    )
    
    /// Called when the channel has been changed.
    func userListViewModel(
        _ viewModel: SBUUserListViewModel,
        didChangeChannel channel: BaseChannel?,
        withContext context: MessageContext
    )
    
    /// Called when the user list should dismiss
    /// - Parameters:
    ///   - viewModel: `SBUUserListViewModel` object
    ///   - channel: channel object. If you want to move to the channel view, put the channel object or empty the channel object to go to the channel list.
    func userListViewModel(
        _ viewModel: SBUUserListViewModel,
        shouldDismissForUserList channel: BaseChannel?
    )
}

public protocol SBUUserListViewModelDataSource: AnyObject {
    /// Asks to data source to return the next user list for the channel. When create and use the user list directly, override this function.
    /// - Important: If you want to use this function, please set the `SBUUserListViewModelDataSource` in your class.
    /// - Returns: The next user list.
    func userListViewModel(
        _ viewModel: SBUUserListViewModel,
        nextUserListForChannel channel: BaseChannel?
    ) -> [SBUUser]?
}

open class SBUUserListViewModel: NSObject {
    // MARK: - Constants
    static let limit: UInt = 20
    
    // MARK: - Property (Public)
    public weak var delegate: SBUUserListViewModelDelegate?
    public weak var dataSource: SBUUserListViewModelDataSource?

    // MARK: SwiftUI (Internal)
    var delegates = WeakDelegateStorage<SBUUserListViewModelDelegate>()
    
    public private(set) var channel: BaseChannel?
    public internal(set) var channelURL: String?
    public private(set) var channelType: ChannelType = .group
    
    @SBUAtomic public private(set) var userList: [SBUUser] = []
    
    public var memberListQuery: MemberListQuery? // Group
    public var operatorListQuery: OperatorListQuery? // Group/Open
    public var mutedMemberListQuery: MemberListQuery? // Group
    public var mutedParticipantListQuery: MutedUserListQuery? // Open
    public var bannedUserListQuery: BannedUserListQuery? // Group/Open
    public var participantListQuery: ParticipantListQuery? // Open
    
    public private(set) var userListType: ChannelUserListType = .none
    
    // MARK: - Property (Private)
    @SBUAtomic var customizedUsers: [SBUUser]?
    private var useCustomizedUsers = false

    @SBUAtomic private var isLoading = false
    /// `resetQuery()` 마다 오른다. 콜백 큐에서 오류를 알리기 직전에 그 사이 초기화가 있었는지 가른다(query 속성은 main에서만 읽는다).
    @SBUAtomic private var pageGeneration = 0
    /// 페이지 요청을 시작할 때마다 오른다. 콜백 큐에서 로딩 종료를 알리기 직전에, 그 사이 다음 요청이 시작됐는지 가른다.
    @SBUAtomic private var pageRequestCount = 0
    
    /// 채널 조회 응답과 채널 이벤트를 들어온 순서대로 하나씩 처리한다(`handleChannelLoadResponseInOrder`). 둘 다 `channelLoadResponseLock`으로 지킨다.
    private let channelLoadResponseLock = NSLock()
    private var pendingChannelLoadResponses: [(@escaping () -> Void) -> Void] = []
    private var isHandlingChannelLoadResponse = false
    
    /// main 작업 안에서 부른 `loadNextUserList`가 사용자 지정 목록으로 바로 끝날 때 보낼 알림을 모은다. main 에서만 쓴다.
    /// nil 이면 develop처럼 바로 보낸다. 모은 알림은 그 작업이 develop처럼 Chat 콜백 큐에서 보낸다.
    private var deferredListNotifications: [() -> Void]?
    
    var userStateChangedHandler: ((SBError?) -> Void)?
    
    // MARK: - Life Cycle
    required public init(
        channel: BaseChannel? = nil,
        channelURL: String? = nil,
        channelType: ChannelType = .group,
        users: [SBUUser]? = nil,
        userListType: ChannelUserListType,
        memberListQuery: MemberListQuery? = nil,
        operatorListQuery: OperatorListQuery? = nil,
        mutedMemberListQuery: MemberListQuery? = nil,
        mutedParticipantListQuery: MutedUserListQuery? = nil,
        bannedUserListQuery: BannedUserListQuery? = nil,
        participantListQuery: ParticipantListQuery? = nil,
        delegate: SBUUserListViewModelDelegate? = nil,
        dataSource: SBUUserListViewModelDataSource? = nil
    ) {
        self.delegate = delegate
        self.dataSource = dataSource
        
        self.delegates.addDelegate(delegate, type: .uikit)
        
        super.init()
        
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
            userListType: userListType,
            memberListQuery: memberListQuery,
            operatorListQuery: operatorListQuery,
            mutedMemberListQuery: mutedMemberListQuery,
            mutedParticipantListQuery: mutedParticipantListQuery,
            bannedUserListQuery: bannedUserListQuery,
            participantListQuery: participantListQuery
        )
    }
    
    func initializeAndLoad(
        channelURL: String,
        channelType: ChannelType = .group,
        users: [SBUUser]? = nil,
        userListType: ChannelUserListType,
        memberListQuery: MemberListQuery? = nil,
        operatorListQuery: OperatorListQuery? = nil,
        mutedMemberListQuery: MemberListQuery? = nil,
        mutedParticipantListQuery: MutedUserListQuery? = nil,
        bannedUserListQuery: BannedUserListQuery? = nil,
        participantListQuery: ParticipantListQuery? = nil
    ) {
        self.channelURL = channelURL
        self.channelType = channelType
        
        self.userListType = userListType
        
        if let memberListQuery { self.memberListQuery = memberListQuery }
        if let operatorListQuery { self.operatorListQuery = operatorListQuery }
        if let mutedMemberListQuery { self.mutedMemberListQuery = mutedMemberListQuery }
        if let mutedParticipantListQuery { self.mutedParticipantListQuery = mutedParticipantListQuery }
        if let bannedUserListQuery { self.bannedUserListQuery = bannedUserListQuery }
        if let participantListQuery { self.participantListQuery = participantListQuery }
        
        if let users { self.customizedUsers = users }
        self.useCustomizedUsers = (users?.count ?? 0) > 0
        
        self.userStateChangedHandler = { [weak self] error in
            guard let self = self else { return }
            
            if let error = error {
                self.delegates.forEach { $0.didReceiveError(error, isBlocker: false) }
                self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
                return
            }
            
            // 작업 성공 시 목록 다시 불러오기는 main에서 시작하고, 작업 로딩 종료 알림은 고객이 override 하는 지점이라
            // develop처럼 Chat 콜백 큐에서 그 뒤에 보낸다. main에서 불리면 둘 다 바로 실행된다.
            // 그 사이 채널 이벤트 등으로 다른 목록 요청이 시작됐으면 그 요청의 로딩 표시를 끄지 않는다.
            // 사용자 지정 목록이면 목록 알림과 그 로딩 종료도 콜백 큐에서 먼저 보낸다.
            var checkedRequestCount = 0
            var listNotifications: () -> Void = {}
            Thread.executeOnMainThenNotifyOnCallbackQueue({ [weak self] in
                guard let self = self else { return false }
                // If want using your custom user list, filled users with your custom user list.
                listNotifications = self.deferringListNotifications {
                    self.loadNextUserList(reset: true, users: self.customizedUsers ?? nil)
                }
                checkedRequestCount = self.pageRequestCount
                return true
            }, notify: { [weak self] in
                listNotifications()
                guard let self = self, checkedRequestCount == self.pageRequestCount else { return }
                self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
            })
        }
        
        if self.channelType == .group {
            SendbirdChat.addChannelDelegate(
                self,
                identifier: "\(SBUConstant.groupChannelDelegateIdentifier).\(self.description)"
            )
        } else if self.channelType == .open {
            SendbirdChat.addChannelDelegate(
                self,
                identifier: "\(SBUConstant.openChannelDelegateIdentifier).\(self.description)"
            )
        }
        
        guard let channelURL = self.channelURL else { return }
        self.loadChannel(channelURL: channelURL, type: channelType)
    }
    
    deinit {
        SendbirdChat.removeChannelDelegate(
            forIdentifier: "\(SBUConstant.groupChannelDelegateIdentifier).\(self.description)"
        )
        
        SendbirdChat.removeChannelDelegate(
            forIdentifier: "\(SBUConstant.openChannelDelegateIdentifier).\(self.description)"
        )
    }
    
    // MARK: - Channel related
    public func loadChannel(channelURL: String, type: ChannelType) {
        self.delegates.forEach { $0.shouldUpdateLoadingState(true) }
        
        SendbirdUI.connectIfNeeded { [weak self] _, error in
            guard let self = self else { return }
            
            if let error = error {
                // 성공 응답(main 작업 뒤 콜백 큐 알림)과 같은 길로 보내야 앞 응답의 알림을 앞지르지 않는다.
                Thread.notifyOnCallbackQueueAfterMain { [weak self] in
                    self?.delegates.forEach { $0.shouldUpdateLoadingState(false) }
                    self?.delegates.forEach { $0.didReceiveError(error, isBlocker: false) }
                }
            } else {
                let completionHandler: ((BaseChannel?, SBError?) -> Void) = { [weak self] channel, error in
                    guard let self = self else { return }
                    
                    if let error = error {
                        // 앞 응답의 처리가 끝난 뒤, 성공 응답(main 작업 뒤 콜백 큐 알림)과 같은 길로 보낸다.
                        self.handleChannelLoadResponseInOrder { [weak self] done in
                            Thread.notifyOnCallbackQueueAfterMain { [weak self] in
                                defer { done() }
                                self?.delegates.forEach { $0.didReceiveError(error, isBlocker: false) }
                            }
                        }
                    } else if let channel = channel {
                        // 채널 조회 결과는 Chat 콜백 큐에서 온다. channel 대입과 첫 목록 시작은 한 main 블록에서 한다.
                        // 나눠서 main을 두 번 거치면 연달아 온 두 응답의 대입이 먼저 끝나 앞 응답의 첫 목록이 뒤 채널로 나간다.
                        // 채널 변경 알림은 고객이 override 하는 지점이라 develop처럼 Chat 콜백 큐에서 보낸다.
                        // 그래서 콜백 큐가 main이 아니면 첫 목록의 로딩 시작 알림이 채널 변경 알림보다 먼저 온다.
                        // main에서 불리면 develop 순서(대입, 채널 변경 알림, 첫 목록)대로 바로 실행된다.
                        // 응답은 들어온 순서대로 하나씩 처리한다. 앞 응답의 채널 변경 알림이 콜백 큐에서 기다리는 사이
                        // 뒤 응답이 channel 을 바꾸면, 앞 알림을 받은 앱이 VM 으로 부른 작업(운영자 등록 등)이 뒤 채널로 나간다.
                        self.handleChannelLoadResponseInOrder { [weak self] done in
                            guard let self = self else { return done() }
                            if Thread.isMainThread {
                                defer { done() }
                                self.channel = channel
                                let context = MessageContext(source: .eventChannelChanged, sendingStatus: .succeeded)
                                self.delegates.forEach { $0.userListViewModel(self, didChangeChannel: channel, withContext: context) }
                                // If want using your custom user list, filled users with your custom user list.
                                self.loadNextUserList(reset: true, users: self.customizedUsers ?? nil)
                                return
                            }
                            // 사용자 지정 목록이면 그 목록 알림과 로딩 종료도 develop 순서대로 채널 변경 알림 뒤에 콜백 큐에서 보낸다.
                            var listNotifications: () -> Void = {}
                            Thread.executeOnMainThenNotifyOnCallbackQueue({ [weak self] in
                                guard let self = self else {
                                    done()
                                    return false
                                }
                                self.channel = channel
                                // If want using your custom user list, filled users with your custom user list.
                                listNotifications = self.deferringListNotifications {
                                    self.loadNextUserList(reset: true, users: self.customizedUsers ?? nil)
                                }
                                return true
                            }, notify: { [weak self] in
                                defer { done() }
                                guard let self = self else { return }
                                let context = MessageContext(source: .eventChannelChanged, sendingStatus: .succeeded)
                                self.delegates.forEach { $0.userListViewModel(self, didChangeChannel: channel, withContext: context) }
                                listNotifications()
                            })
                        }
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
    
    /// 채널 조회 응답과 채널 이벤트를 들어온 순서대로 하나씩 처리한다. `handle`은 모든 경로에서 `done`을 한 번 부른다.
    /// 기다리던 응답은 앞 응답이 끝난 뒤 develop처럼 Chat 콜백 큐에서 처리를 시작한다.
    private func handleChannelLoadResponseInOrder(_ handle: @escaping (_ done: @escaping () -> Void) -> Void) {
        channelLoadResponseLock.lock()
        guard !isHandlingChannelLoadResponse else {
            pendingChannelLoadResponses.append(handle)
            channelLoadResponseLock.unlock()
            return
        }
        isHandlingChannelLoadResponse = true
        channelLoadResponseLock.unlock()
        handle(makeChannelLoadResponseDone())
    }
    
    private func makeChannelLoadResponseDone() -> () -> Void {
        return { [weak self] in self?.finishChannelLoadResponse() }
    }
    
    private func finishChannelLoadResponse() {
        channelLoadResponseLock.lock()
        guard !pendingChannelLoadResponses.isEmpty else {
            isHandlingChannelLoadResponse = false
            channelLoadResponseLock.unlock()
            return
        }
        let next = pendingChannelLoadResponses.removeFirst()
        channelLoadResponseLock.unlock()
        let done = makeChannelLoadResponseDone()
        SendbirdChat.performCompletionHandlerDelegateQueue {
            next(done)
        }
    }
    
    // MARK: - List handling
    
    /// This function to load the user list.
    ///
    /// This requests the required list according to `userListType`.
    /// If you want using your custom user list, filled users with your custom user list.
    ///
    /// - Parameters:
    ///   - reset: `true` is reset user list and load new list
    ///   - users: customized `SBUUser` array for add to user list
    public func loadNextUserList(reset: Bool, users: [SBUUser]? = nil) {
        if reset { self.resetQuery() }
        
        guard !self.isLoading else { return }
        self.isLoading = true
        self.pageRequestCount += 1
        self.delegates.forEach { $0.shouldUpdateLoadingState(true) }
        
        Log.info("[Request] Next user List")

        if let users = users {
            // Customized user list
            Log.info("\(users.count) customized users have been added.")
            
            self.userList += users
            self.isLoading = false
            self.notifyCustomizedUsersLoaded()
        } else if self.useCustomizedUsers, let customizedUsers = self.customizedUsers {
            self.userList += customizedUsers
            self.isLoading = false
            self.notifyCustomizedUsersLoaded()
        } else if !self.useCustomizedUsers {
            switch userListType {
            case .members:
                self.loadNextChannelMemberList()
            case .operators:
                self.loadNextOperatorList()
            case .muted:
                if self.channel is GroupChannel {
                    self.loadNextMutedMemberList()
                } else if self.channel is OpenChannel {
                    self.loadNextMutedParticipantList()
                }
            case .banned:
                self.loadNextBannedUserList()
            case .participants:
                self.loadNextChannelParticipantsList()
            default:
                break
            }
        }
    }

    /// 사용자 지정 목록을 붙인 뒤 로딩 종료와 목록 변경을 develop 순서로 알린다.
    /// main 작업이 모으는 중이면(`deferringListNotifications`) 지금 목록 사본으로 미뤄 두고, 보낼 때 그 사이 새 요청이나 초기화가 있었으면 건너뛴다.
    private func notifyCustomizedUsersLoaded() {
        guard Thread.isMainThread, self.deferredListNotifications != nil else {
            self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
            self.delegates.forEach { $0.userListViewModel(self, didChangeUsers: self.userList, needsToReload: true) }
            return
        }
        let users = self.userList
        let checkedGeneration = self.pageGeneration
        let checkedRequestCount = self.pageRequestCount
        self.deferredListNotifications?.append { [weak self] in
            guard let self = self else { return }
            if checkedRequestCount == self.pageRequestCount {
                self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
            }
            guard checkedGeneration == self.pageGeneration else { return }
            self.delegates.forEach { $0.userListViewModel(self, didChangeUsers: users, needsToReload: true) }
        }
    }
    
    /// main 에서 `work`를 돌리며 그 안의 `loadNextUserList`가 바로 보낼 알림을 모아 돌려준다. 돌려받은 알림은 Chat 콜백 큐에서 부른다.
    private func deferringListNotifications(_ work: () -> Void) -> () -> Void {
        let outer = self.deferredListNotifications
        self.deferredListNotifications = []
        work()
        let collected = self.deferredListNotifications ?? []
        self.deferredListNotifications = outer
        return { collected.forEach { $0() } }
    }
    
    /// This function loads channel member list. (Group channel)
    ///
    /// If you want to call a list of operators, use the `loadNextUserList(reset:members:)` function.
    /// - Warning: Use this function only when you need to call `UserList` alone.
    private func loadNextChannelMemberList() {
        if self.memberListQuery == nil, let channel = self.channel as? GroupChannel {
            let params = MemberListQueryParams()
            params.limit = SBUUserListViewModel.limit
            self.memberListQuery = channel.createMemberListQuery(params: params)
        }
        
        guard self.memberListQuery?.hasNext == true else {
            self.isLoading = false
            self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
            Log.info("All members have been loaded.")
            return
        }
        
        let query = self.memberListQuery
        self.requestUserPage(query, completionHandler: { [weak self] users, error in
            self?.applyUserPage(users, error: error, from: query, currentQuery: { $0.memberListQuery })
        })
    }
    
    /// This function loads operator list.
    ///
    /// If you want to call a list of operators, use the `loadNextUserList(reset:users:)` function.
    /// - Warning: Use this function only when you need to call `OperatorList` alone.
    private func loadNextOperatorList() {
        guard let channel = self.channel else { return }
        if self.operatorListQuery == nil {
            let params = OperatorListQueryParams()
            params.limit = SBUUserListViewModel.limit
            self.operatorListQuery = channel.createOperatorListQuery(params: params)
        }
        
        guard self.operatorListQuery?.hasNext == true else {
            self.isLoading = false
            self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
            Log.info("All operators have been loaded.")
            return
        }
        
        let query = self.operatorListQuery
        self.requestUserPage(query, completionHandler: { [weak self] users, error in
            self?.applyUserPage(users, error: error, from: query, currentQuery: { $0.operatorListQuery })
        })
    }
    
    /// This function loads muted member list. (Group channel)
    ///
    /// If you want to call a list of muted members, use the `loadNextUserList(reset:users:)` function.
    /// - Warning: Use this function only when you need to call `MutedMemberList` alone.
    private func loadNextMutedMemberList() {
        if self.mutedMemberListQuery == nil, let channel = self.channel as? GroupChannel {
            let params = MemberListQueryParams()
            params.limit = SBUUserListViewModel.limit
            params.mutedMemberFilter = .muted
            self.mutedMemberListQuery = channel.createMemberListQuery(params: params)
        }
        
        guard self.mutedMemberListQuery?.hasNext == true else {
            self.isLoading = false
            self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
            Log.info("All muted members have been loaded.")
            return
        }
        
        let query = self.mutedMemberListQuery
        self.requestUserPage(query, completionHandler: { [weak self] users, error in
            self?.applyUserPage(users, error: error, from: query, currentQuery: { $0.mutedMemberListQuery })
        })
    }
    
    /// This function loads muted participant list. (Open channel)
    ///
    /// If you want to call a list of muted participants, use the `loadNextUserList(reset:users:)` function.
    /// - Warning: Use this function only when you need to call `MutedParticipantList` alone.
    ///
    /// - Since: 3.1.0
    private func loadNextMutedParticipantList() {
        if self.mutedParticipantListQuery == nil, let channel = self.channel as? OpenChannel {
            let params = MutedUserListQueryParams()
            params.limit = SBUUserListViewModel.limit
            self.mutedParticipantListQuery = channel.createMutedUserListQuery(params: params)
        }
        
        guard self.mutedParticipantListQuery?.hasNext == true else {
            self.isLoading = false
            self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
            Log.info("All muted participants have been loaded.")
            return
        }
        
        let query = self.mutedParticipantListQuery
        let channel = self.channel
        self.requestUserPage(query, completionHandler: { [weak self] users, error in
            self?.applyUserPage(users, error: error, from: query, currentQuery: { $0.mutedParticipantListQuery }, convert: { users in
                guard let channel = channel else { return users }
                return users.sbu_updateOperatorStatus(channel: channel)
            })
        })
    }
    
    /// This function loads banned user list.
    ///
    /// If you want to call a list of banned users, use the `loadNextUserList(reset:users:)` function.
    /// - Warning: Use this function only when you need to call `BannedUserList` alone.
    private func loadNextBannedUserList() {
        if self.bannedUserListQuery == nil, let channel = self.channel {
            let params = BannedUserListQueryParams()
            params.limit = SBUUserListViewModel.limit
            self.bannedUserListQuery = channel.createBannedUserListQuery(params: params)
        }
        
        guard self.bannedUserListQuery?.hasNext == true else {
            self.isLoading = false
            self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
            Log.info("All banned users have been loaded.")
            return
        }
        
        // return [User]
        let query = self.bannedUserListQuery
        self.requestUserPage(query, completionHandler: { [weak self] users, error in
            self?.applyUserPage(users, error: error, from: query, currentQuery: { $0.bannedUserListQuery })
        })
    }
    
    /// This function loads channel participants list. (Open channel)
    ///
    /// If you want to call a list of operators, use the `loadNextUserList(reset:users:)` function.
    /// - Warning: Use this function only when you need to call `ParticipantList` alone.
    /// - Since: 2.0.0
    private func loadNextChannelParticipantsList() {
        if self.participantListQuery == nil, let channel = self.channel as? OpenChannel {
            let params = ParticipantListQueryParams()
            params.limit = SBUUserListViewModel.limit
            self.participantListQuery = channel.createParticipantListQuery(params: params)
        }
        
        guard self.participantListQuery?.hasNext == true else {
            self.isLoading = false
            self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
            Log.info("All participants have been loaded.")
            return
        }
        
        let query = self.participantListQuery
        let channel = self.channel
        self.requestUserPage(query, completionHandler: { [weak self] users, error in
            self?.applyUserPage(users, error: error, from: query, currentQuery: { $0.participantListQuery }, convert: { users in
                guard let channel = channel else { return users }
                return users.sbu_updateOperatorStatus(channel: channel)
            })
        })
    }
    
    /// 페이지 요청을 보낸다. 응답은 Chat 콜백 큐에서 온다.
    /// query 타입이 final 이라, 테스트가 응답을 보낼 큐와 순서를 정하도록 요청만 따로 둔다.
    func requestUserPage(_ query: AnyObject?, completionHandler: @escaping ([User]?, SBError?) -> Void) {
        switch query {
        case let query as MemberListQuery: query.loadNextPage { completionHandler($0, $1) }
        case let query as OperatorListQuery: query.loadNextPage { completionHandler($0, $1) }
        case let query as MutedUserListQuery: query.loadNextPage { completionHandler($0, $1) }
        case let query as BannedUserListQuery: query.loadNextPage { completionHandler($0, $1) }
        case let query as ParticipantListQuery: query.loadNextPage { completionHandler($0, $1) }
        default: break
        }
    }
    
    /// 페이지 응답을 반영한다. 응답은 Chat 콜백 큐에서 오므로 main에서 지금 query의 응답인지 먼저 가르고 목록을 바꾼다.
    /// 그 사이 목록을 초기화했으면(query 교체) 로딩, 오류, 목록 모두 건드리지 않는다. 초기화가 로딩을 풀고 새 요청을 시작한다.
    /// 오류, 목록, 로딩 종료 알림은 고객이 override 하는 지점이라 develop처럼 Chat 콜백 큐에서 develop 순서
    /// (오류 또는 목록 알림 → 로딩 종료)로 보낸다. 보내기 전과 목록 알림 뒤에 그 사이 초기화가 없었는지 다시 본다.
    private func applyUserPage(
        _ users: [User]?,
        error: SBError?,
        from query: AnyObject?,
        currentQuery: @escaping (SBUUserListViewModel) -> AnyObject?,
        convert: @escaping ([SBUUser]) -> [SBUUser] = { $0 }
    ) {
        // main에서 확인할 때의 초기화 횟수. 콜백 큐에서 알리기 전에 다시 비교한다.
        var checkedGeneration = 0
        var checkedRequestCount = 0
        var changedUsers: [SBUUser]?
        Thread.executeOnMainThenNotifyOnCallbackQueue({ [weak self] in
            guard let self = self, let query = query, query === currentQuery(self) else { return false }
            checkedGeneration = self.pageGeneration
            checkedRequestCount = self.pageRequestCount
            self.isLoading = false
            
            guard error == nil else { return true }
            if let users = Self.convertPageUsers(users) {
                Log.info("[Response] \(users.count) users")
                self.userList += convert(users)
                changedUsers = self.userList
            }
            return true
        }, notify: { [weak self] in
            guard let self = self else { return }
            if checkedGeneration != self.pageGeneration {
                // 그 사이 초기화했다. 옛 오류와 목록은 알리지 않는다.
            } else if let error = error {
                self.delegates.forEach { $0.didReceiveError(error) }
            } else if let changedUsers = changedUsers {
                self.delegates.forEach { $0.userListViewModel(self, didChangeUsers: changedUsers, needsToReload: true) }
            }
            // 그 사이(목록 알림 안 포함) 새 요청이 시작돼 로딩 중이면 그 로딩 표시를 끄지 않는다.
            // 새 요청 없이 초기화만 했으면 로딩 중인 것이 없으니 끈다(초기화는 이미 풀린 로딩을 알리지 않는다).
            guard checkedRequestCount == self.pageRequestCount else { return }
            self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
        })
    }
    
    /// 멤버 응답은 멤버로 바꿔야 역할과 mute 상태가 남는다.
    static func convertPageUsers(_ users: [User]?) -> [SBUUser]? {
        if let members = users as? [Member] { return members.sbu_convertUserList() }
        return users?.sbu_convertUserList()
    }
    
    /// This function pre-loads user list.
    ///
    /// When a part of the Tableview is displayed, then this function is load the next user list.
    ///
    /// - Parameter indexPath: TableView's indexpath
    public func preLoadNextUserList(indexPath: IndexPath) {
        guard self.userList.count > 0,
              indexPath.row >= (self.userList.count - Int(SBUUserListViewModel.limit) / 2),
              (self.hasNext() == true) else { return }
        let nextUserList = self.dataSource?.userListViewModel(
            self,
            nextUserListForChannel: self.channel
        )
        self.loadNextUserList(
            reset: false,
            users: nextUserList
        )
    }
    
    /// This function resets the user list.
    public func resetUserList(channel: BaseChannel? = nil) {
        // 채널 이벤트(운영자, mute, 차단, 참여 변경)는 Chat 콜백 큐에서 온다. channel 대입과 목록 비우기, 다시 불러오기는 main에서 한다.
        // 사용자 지정 목록의 목록 알림과 로딩 종료는 develop처럼 Chat 콜백 큐에서 보낸다. main에서 불리면 모두 바로 실행된다.
        var listNotifications: () -> Void = {}
        Thread.executeOnMainThenNotifyOnCallbackQueue({ [weak self] in
            guard let self = self else { return false }
            listNotifications = self.resetUserListOnMain(channel: channel)
            return true
        }, notify: {
            listNotifications()
        })
    }
    
    /// main 에서 채널을 바꾸고 목록을 다시 불러온다. 사용자 지정 목록의 알림은 보내지 않고 돌려준다.
    private func resetUserListOnMain(channel: BaseChannel?) -> () -> Void {
        if let channel = channel {
            self.channel = channel
        }
        return self.deferringListNotifications {
            self.loadNextUserList(reset: true, users: self.customizedUsers)
        }
    }
    
    // MARK: - Query related
    public func hasNext() -> Bool {
        return (self.useCustomizedUsers || self.queryHasNext())
            && !self.isLoading
    }
    
    private func queryHasNext() -> Bool {
        var hasNext = false
        switch self.userListType {
        case .members:
            hasNext = self.memberListQuery?.hasNext ?? false
        case .operators:
            hasNext = self.operatorListQuery?.hasNext ?? false
        case .muted:
            if self.channel is GroupChannel {
                hasNext = self.mutedMemberListQuery?.hasNext ?? false
            } else if self.channel is OpenChannel {
                hasNext = self.mutedParticipantListQuery?.hasNext ?? false
            }
        case .banned:
            hasNext = self.bannedUserListQuery?.hasNext ?? false
        case .participants:
            hasNext = self.participantListQuery?.hasNext ?? false
        default:
            break
        }
        
        return hasNext
    }
    
    public func resetQuery() {
        // query를 비우면 진행 중인 페이지 요청은 무효다(응답은 버린다). 로딩도 풀어 새 요청이 바로 시작되게 한다.
        // 상태를 다 비운 뒤 알린다. 알림 안에서 다시 초기화해 새 요청이 시작돼도 이 함수가 그 query와 목록을 덮지 않는다.
        self.pageGeneration += 1
        let wasLoading = self.isLoading
        self.isLoading = false
        self.memberListQuery = nil
        self.operatorListQuery = nil
        self.mutedMemberListQuery = nil
        self.mutedParticipantListQuery = nil
        self.bannedUserListQuery = nil
        self.participantListQuery = nil
        self.userList = []
        if wasLoading {
            self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
        }
    }
    
    // MARK: - Channel actions
    
    /// Register as operator with user onject.
    /// - Parameter user: user to register
    public func registerAsOperator(user: SBUUser) {
        guard let channel = self.channel else { return }
        let userId = user.userId
        
        self.delegates.forEach { $0.shouldUpdateLoadingState(true) }
        Log.info("[Request] Register user: \(userId)")

        channel.addOperators(userIds: [userId], completionHandler: self.userStateChangedHandler)
    }

    /// Unregister operator with member onject.
    /// - Parameter user: operator to unregister
    public func unregisterOperator(user: SBUUser) {
        guard let channel = self.channel else { return }
        let userId = user.userId
        
        self.delegates.forEach { $0.shouldUpdateLoadingState(true) }
        Log.info("[Request] Unregister operator: \(userId)")
        
        channel.removeOperators(userIds: [userId], completionHandler: self.userStateChangedHandler)
    }
    
    /// This function mutes the member in the case of channel.
    /// - Parameter user: A member/participant to be muted
    public func mute(user: SBUUser) {
        if let groupChannel = self.channel as? GroupChannel {
            groupChannel.muteUser(userId: user.userId, seconds: -1, description: nil, completionHandler: self.userStateChangedHandler)
        } else if let openChannel = self.channel as? OpenChannel {
            self.delegates.forEach { $0.shouldUpdateLoadingState(true) }
            openChannel.muteUser(userId: user.userId, seconds: -1, description: nil, completionHandler: self.userStateChangedHandler)
        }
    }
    
    /// This function unmutes the member in the case of channel.
    /// - Parameter user: A member/participant to be unmuted
    public func unmute(user: SBUUser) {
        if let groupChannel = self.channel as? GroupChannel {
            self.delegates.forEach { $0.shouldUpdateLoadingState(true) }
            groupChannel.unmuteUser(userId: user.userId, completionHandler: self.userStateChangedHandler)
        } else if let openChannel = self.channel as? OpenChannel {
            self.delegates.forEach { $0.shouldUpdateLoadingState(true) }
            openChannel.unmuteUser(userId: user.userId, completionHandler: self.userStateChangedHandler)
        }
    }
    
    /// This function bans the user in the case of channel.
    /// - Parameter user: A user to be banned
    public func ban(user: SBUUser) {
        if let groupChannel = self.channel as? GroupChannel {
            self.delegates.forEach { $0.shouldUpdateLoadingState(true) }
            groupChannel.banUser(
                userId: user.userId,
                seconds: -1,
                description: nil,
                completionHandler: self.userStateChangedHandler
            )
        } else if let openChannel = self.channel as? OpenChannel {
            self.delegates.forEach { $0.shouldUpdateLoadingState(true) }
            openChannel.banUser(
                userId: user.userId,
                seconds: -1,
                description: nil,
                completionHandler: self.userStateChangedHandler
            )
        }
    }

    /// This function unbans the user.
    /// - Parameter user: A user to be unbanned
    public func unban(user: SBUUser) {
        if let groupChannel = self.channel as? GroupChannel {
            self.delegates.forEach { $0.shouldUpdateLoadingState(true) }
            groupChannel.unbanUser(
                userId: user.userId,
                completionHandler: self.userStateChangedHandler
            )
        } else if let openChannel = self.channel as? OpenChannel {
            self.delegates.forEach { $0.shouldUpdateLoadingState(true) }
            openChannel.unbanUser(
                userId: user.userId,
                completionHandler: self.userStateChangedHandler
            )
        }
    }
}

// MARK: - BaseChannelDelegate
extension SBUUserListViewModel: BaseChannelDelegate {
    public func channel(_ channel: BaseChannel, userWasMuted user: RestrictedUser) {
        self.reloadListAfterChannelEvent(channel)
    }

    public func channel(_ channel: BaseChannel, userWasUnmuted user: User) {
        self.reloadListAfterChannelEvent(channel)
    }

    public func channelDidUpdateOperators(_ channel: BaseChannel) {
        self.reloadListAfterChannelEvent(channel)
    }

    public func channel(_ channel: BaseChannel, userWasBanned user: RestrictedUser) {
        self.reloadListAfterChannelEvent(channel)
    }

    public func channel(_ channel: BaseChannel, userWasUnbanned user: User) {
        self.reloadListAfterChannelEvent(channel)
    }

    public func channelWasDeleted(_ channelURL: String, channelType: ChannelType) {
        // 현재 채널 판정은 main에서 하고, 공개 화면 닫기 알림은 기존 Chat 콜백 큐에서 보낸다.
        // 채널 조회 응답과 같은 순서 대기열에서 처리해, 앞서 온 조회 응답의 채널 대입보다 먼저 판정하지 않는다.
        self.handleChannelLoadResponseInOrder { [weak self] done in
            Thread.executeOnMainThenNotifyOnCallbackQueue({ [weak self] in
                guard let self = self, self.isCurrentChannel(channelURL) else {
                    done()
                    return false
                }
                return true
            }, notify: { [weak self] in
                defer { done() }
                guard let self = self else { return }
                self.delegates.forEach { $0.userListViewModel(self, shouldDismissForUserList: nil) }
            })
        }
    }

    private func reloadListAfterChannelEvent(_ channel: BaseChannel, affectsMembership: Bool = false) {
        // 채널 대입과 같은 main에서 이벤트를 확인해야 대기 중인 채널 교체보다 먼저 판정하지 않는다.
        // 채널 조회 응답과 같은 순서 대기열에서 처리해, 앞서 온 조회 응답의 채널 대입 뒤에 판정한다.
        // 사용자 지정 목록의 목록 알림과 로딩 종료는 develop처럼 Chat 콜백 큐에서 보낸다.
        self.handleChannelLoadResponseInOrder { [weak self] done in
            var listNotifications: () -> Void = {}
            Thread.executeOnMainThenNotifyOnCallbackQueue({ [weak self] in
                guard let self = self, self.isCurrentChannel(channel.channelURL) else { return true }
                guard affectsMembership || (self.userListType != .members && self.userListType != .participants) else { return true }
                listNotifications = self.resetUserListOnMain(channel: channel)
                return true
            }, notify: {
                defer { done() }
                listNotifications()
            })
        }
    }

    // channel delegate는 모든 채널의 이벤트를 받는다. 다른 채널의 이벤트로 목록을 비우거나 채널을 바꾸지 않는다.
    func isCurrentChannel(_ channelURL: String) -> Bool {
        channelURL == (self.channel?.channelURL ?? self.channelURL)
    }
}

// MARK: - GroupChannelDelegate
extension SBUUserListViewModel: GroupChannelDelegate {
    open func channel(_ channel: GroupChannel, userDidJoin user: User) {
        self.reloadListAfterChannelEvent(channel, affectsMembership: true)
    }

    open func channel(_ channel: GroupChannel, userDidLeave user: User) {
        self.reloadListAfterChannelEvent(channel, affectsMembership: true)
    }
}

// MARK: - OpenChannelDelegate
extension SBUUserListViewModel: OpenChannelDelegate {
    open func channel(_ channel: OpenChannel, userDidExit user: User) {
//        self.resetUserList()
    }

    open func channel(_ channel: OpenChannel, userDidEnter user: User) {
//        self.resetUserList()
    }
}
