//
//  SBUOpenChannelViewModel.swift
//  SendbirdUIKit
//
//  Created by Hoon Sung on 2021/06/03.
//  Copyright © 2021 Sendbird, Inc. All rights reserved.
//

import Foundation
import SendbirdChatSDK

public protocol SBUOpenChannelViewModelDataSource: SBUBaseChannelViewModelDataSource {
}

public protocol SBUOpenChannelViewModelDelegate: SBUBaseChannelViewModelDelegate {
    /// Called when the user entered channel
    /// - Parameters:
    ///  - viewModel: `SBUOpenChannelViewModel` object.
    ///  - user: The entered user.
    ///  - channel: The channel object.
    func openChannelViewModel(
        _ viewModel: SBUOpenChannelViewModel,
        userDidEnter user: User,
        forChannel channel: OpenChannel
    )
    
    /// Called when the user exited at the channel
    /// - Parameters:
    ///  - viewModel: `SBUOpenChannelViewModel` object.
    ///  - user: The exited user.
    ///  - channel: The channel object.
    func openChannelViewModel(
        _ viewModel: SBUOpenChannelViewModel,
        userDidExit user: User,
        forChannel channel: OpenChannel
    )
}

// swiftlint:disable missing_docs
extension SBUOpenChannelViewModelDelegate {
    public func openChannelViewModel(
        _ viewModel: SBUOpenChannelViewModel,
        userDidEnter user: User,
        forChannel channel: OpenChannel
    ) {}
    
    public func openChannelViewModel(
        _ viewModel: SBUOpenChannelViewModel,
        userDidExit user: User,
        forChannel channel: OpenChannel
    ) {}
}
// swiftlint:enable missing_docs

open class SBUOpenChannelViewModel: SBUBaseChannelViewModel {
    // MARK: - Constant
    private let changelogFetchLimit: Int = 100
    
    // MARK: - Logic properties (Public)
    public weak var delegate: SBUOpenChannelViewModelDelegate? {
        get { self.baseDelegate as? SBUOpenChannelViewModelDelegate }
        set { self.baseDelegate = newValue }
    }
    
    public weak var dataSource: SBUOpenChannelViewModelDataSource? {
        get { self.baseDataSource as? SBUOpenChannelViewModelDataSource }
        set { self.baseDataSource = newValue }
    }
    
    // MARK: SwiftUI (Internal)
    var delegates: WeakDelegateStorage<SBUOpenChannelViewModelDelegate> {
        let computedDelegates = WeakDelegateStorage<SBUOpenChannelViewModelDelegate>()
        self.baseDelegates.allKeyValuePairs().forEach { key, value in
            if let delegate = value as? SBUOpenChannelViewModelDelegate {
                computedDelegates.addDelegate(delegate, type: key)
            }
        }
        return computedDelegates
    }
    
    // MARK: - Logic properties (Private)
    
    @SBUAtomic private var hasMorePrevious: Bool = true
    @SBUAtomic private var hasMoreNext: Bool = false
    
    @SBUAtomic private var changelogToken: String?
    @SBUAtomic private var lastUpdatedTimestamp: Int64 = 0
    private var currentTimeMillis: Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
    
    private var initSucceeded: Bool = false
    
    // MARK: - LifeCycle
    required public init(
        channel: BaseChannel? = nil,
        channelURL: String? = nil,
        messageListParams: MessageListParams? = nil,
        startingPoint: Int64? = nil,
        delegate: SBUOpenChannelViewModelDelegate? = nil,
        dataSource: SBUOpenChannelViewModelDataSource? = nil
    ) {
        super.init()
        self.commonDelegate = delegate
    
        self.delegate = delegate
        self.dataSource = dataSource
        
        self.baseDelegates.addDelegate(self.delegate, type: .uikit)
        
        self.commonDelegate = delegate
        
        SendbirdChat.addChannelDelegate(
            self,
            identifier: "\(SBUConstant.openChannelDelegateIdentifier).\(self.description)"
        )
        
        if let channel = channel {
            self.channel = channel
            self.channelURL = channel.channelURL
        } else if let channelURL = channelURL {
            self.channelURL = channelURL
        }
        
        guard let channelURL = self.channelURL else { return }
        
        self.initializeAndLoad(
            channelURL: channelURL,
            messageListParams: messageListParams,
            startingPoint: startingPoint
        )
    }
    
    func initializeAndLoad(
        channelURL: String,
        messageListParams: MessageListParams? = nil,
        startingPoint: Int64? = nil
    ) {
        self.channelURL = channelURL
        
        if let messageListParams { self.customizedMessageListParams = messageListParams }
        if let startingPoint { self.startingPoint = startingPoint }
        
        self.loadChannel(
            channelURL: channelURL,
            messageListParams: self.customizedMessageListParams
        )
        
        self.setupSendUserMessageCompletionHandlers()
        self.setupSendFileMessageCompletionHandlers()
    }

    deinit {
        Log.info("")
        
        SendbirdChat.removeChannelDelegate(
            forIdentifier: "\(SBUConstant.openChannelDelegateIdentifier).\(self.description)"
        )
    }
    
    // MARK: - Channel related
    
    public override func loadChannel(channelURL: String,
                                     messageListParams: MessageListParams? = nil,
                                     completionHandler: ((BaseChannel?, SBError?) -> Void)? = nil) {
        if let messageListParams = messageListParams {
            self.customizedMessageListParams = messageListParams
        } else if self.customizedMessageListParams == nil {
            let messageListParams = MessageListParams()
            SBUGlobalCustomParams.messageListParamsBuilder?(messageListParams)
            self.customizedMessageListParams = messageListParams
        }
        
        // TODO: loading
//        self.delegate?.shouldUpdateLoadingState(true)
        
        SendbirdUI.connectIfNeeded { [self] _, error in
            if let error = error {
                // 겹친 로드의 다른 응답 처리 중이면 그 처리가 끝난 뒤에 알린다(develop의 응답 순서).
                // 채널 이벤트, 새로 고침 결과처럼 main을 거친 뒤 Chat 콜백 큐에서 알린다(같은 길이라 도착 순서 유지).
                self.handleChannelLoadResponseInOrder { [self] done in
                    Thread.notifyOnCallbackQueueAfterMain { [self] in
                        self.delegates.forEach {
                            $0.didReceiveError(error, isBlocker: true)
                        }
                        completionHandler?(nil, error)
                        done()
                    }
                }
                return
            }
            
            Log.info("[Request] Load channel: \(String(channelURL))")
            OpenChannel.getChannel(url: channelURL) { [weak self] channel, error in
                guard let self = self else {
                    completionHandler?(nil, error)
                    return
                }
                if let error = error {
                    self.handleChannelLoadResponseInOrder { [self] done in
                        Log.error("[Failed] Load channel request: \(error.localizedDescription)")
                        Thread.notifyOnCallbackQueueAfterMain { [self] in
                            self.delegates.forEach {
                                $0.didReceiveError(error, isBlocker: true)
                            }
                            completionHandler?(nil, error)
                            done()
                        }
                    }
                    return
                }
                
                channel?.enter { [weak self] (error) in
                    guard let self = self else {
                        completionHandler?(nil, error)
                        return
                    }
                    // 같은 VM에 로드가 겹치면 앞 응답의 처리(channel 대입, completion, 첫 목록 시작)가 다 끝난 뒤에 이 응답을 처리한다.
                    self.handleChannelLoadResponseInOrder { [self] done in
                        if let error = error {
                            Log.error("[Failed] Enter channel request: \(error.localizedDescription)")
                            Thread.notifyOnCallbackQueueAfterMain { [self] in
                                self.delegates.forEach {
                                    $0.baseChannelViewModel(self, shouldDismissForChannel: nil)
                                }
                                completionHandler?(nil, error)
                                done()
                            }
                            return
                        }
                        
                        // 채널 전체(description)를 문자열로 만들지 않고 URL만 남긴다.
                        Log.info("[Succeed] Load channel request: \(channel?.channelURL ?? "")")
                        // Chat 콜백 큐를 바꾼 앱에서는 이 응답이 백그라운드에서 온다. channel 대입, 새로 고침 시작,
                        // 첫 목록 시작(목록 비우기)은 main에서 한다. 공개 completion은 develop처럼 Chat 콜백 큐에서, 첫 목록 시작 전에 부른다.
                        // main에 넘기는 동안 self를 잡아 둔다. 그 사이 화면이 닫혀도 공개 completion은 develop처럼 불린다.
                        self.executeOnMainThenNotifyErrorOnCallbackQueue({
                            self.channel = channel
                            self.refreshChannel()
                            return true
                        }, notifyError: { [weak self] in
                            completionHandler?(channel, nil)
                            Thread.executeOnMain { [weak self] in
                                defer { done() }
                                guard let self = self else { return }
                                let cachedMessages = self.flushCache(with: [])
                                self.loadInitialMessages(
                                    startingPoint: self.startingPoint,
                                    showIndicator: true,
                                    initialMessages: cachedMessages
                                )
                            }
                        })
                    }
                }
            }
        }
    }
    
    public override func refreshChannel() {
        if let channel = self.channel as? OpenChannel {
            channel.refresh { [weak self] error in
                guard let self = self else { return }
                // 채널 이벤트, 로드 결과처럼 main을 거친 뒤 Chat 콜백 큐에서 알린다(같은 길이라 도착 순서 유지).
                Thread.notifyOnCallbackQueueAfterMain { [self] in
                    self.notifyRefreshResult(channel: channel, error: error)
                }
            }
        } else if let channelURL = self.channelURL {
            self.loadChannel(channelURL: channelURL)
        }
    }
    
    private func notifyRefreshResult(channel: OpenChannel, error: SBError?) {
        if let error = error {
            Log.error("[Failed] Load channel request: \(error.localizedDescription)")
            
            if error.code != CoreError.networkError.rawValue {
                self.delegates.forEach {
                    $0.baseChannelViewModel(self, shouldDismissForChannel: nil)
                }
            } else {
                self.delegates.forEach {
                    $0.didReceiveError(error, isBlocker: true)
                }
            }
        }
        
        Log.info("[Succeed] Refresh channel request")
        let context = MessageContext(source: .eventChannelChanged, sendingStatus: .succeeded)
        self.delegates.forEach {
            $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context)
        }

        // 첫 목록 여부(initSucceeded)와 목록 작업은 main이 바꾼다. 읽기와 목록 시작도 main에서 한다.
        // 로드가 새로 고침을 첫 목록 시작보다 먼저 요청하므로, 이 응답이 첫 목록 시작보다 먼저 올 수 있다.
        // main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            self?.loadMessageChangeLogs()
        }
    }
    
    // MARK: - Load Messages
    public override func loadInitialMessages(
        startingPoint: Int64?,
        showIndicator: Bool,
        initialMessages: [BaseMessage]?
    ) {
        Log.info("""
            loadInitialMessages,
            startingPoint : \(String(describing: startingPoint)),
            initialMessages : \(String(describing: initialMessages))
            """
        )
        
        // Caution in function call order
        self.startingPoint = startingPoint
        self.reset()
        
        if self.hasNext() {
            // Hold on to most recent messages in cache for smooth scrolling.
            setupCache()
        }
        
        if let initialMessages = initialMessages,
           !initialMessages.isEmpty {
            self.handleInitialResponse(usedParam: nil, messages: initialMessages, error: nil)
        } else {
            self.loadBothMessages(timestamp: startingPoint, showIndicator: showIndicator)
        }
    }
    
    public override func loadPrevMessages() {
        self.loadPrevMessages(timestamp: .max)
    }
    
    /// Loads previous messages from given timestamp.
    /// - Parameter timestamp: Timestamp to load messages from to the `previous` direction, or `nil` to start from the latest (`Int64.max`).
    public func loadPrevMessages(timestamp: Int64?) {
        // 잠금을 쥔 뒤에 채널이 없어 요청이 나가지 않으면 잠금이 풀리지 않아 이후 페이지를 불러오지 못한다.
        // 요청 대상을 먼저 확인한다.
        guard let channel = self.channel else { return }
        guard self.prevLock.try() else {
            Log.info("Prev message already loading")
            return
        }
        
        Log.info("[Request] Prev message list from : \(String(describing: timestamp))")
        
        let params = self.messageListParams.copy() as? MessageListParams ?? MessageListParams()
        params.nextResultSize = 0
        
        if params.previousResultSize == 0 {
            params.previousResultSize = self.defaultFetchLimit
        }
        
        channel.getMessagesByTimestamp(
            timestamp ?? .max,
            params: params
        ) { [weak self] (messages, error) in
            // 오류 알림은 고객이 받는 지점(errorHandler)이라 develop처럼 Chat 콜백 큐에서 먼저 보낸다.
            if let error = error {
                self?.delegates.forEach {
                    $0.didReceiveError(error, isBlocker: false)
                }
            }
            // Chat 콜백 큐를 바꾼 앱에서는 이 응답이 백그라운드에서 온다. 스크롤 조회와 목록 반영은 main에서 처리한다.
            // main에서 불리면 지금처럼 바로 실행된다.
            Thread.executeOnMain { [weak self] in
                guard let self else { return }
                defer {
                    self.prevLock.unlock()
                }
            
                guard error == nil else { return }
            
                guard self.isValidResponse(messages: messages, error: error),
                      let messages = messages else {
                    Log.warning("Prev message list request is not valid")
                    return
                }
            
                Log.info("[Prev message response] \(messages.count) messages")
            
                self.hasMorePrevious = messages.count >= params.previousResultSize
            
                self.delegates.forEach {
                    $0.baseChannelViewModel(
                        self,
                        shouldUpdateScrollInMessageList: messages,
                        forContext: nil,
                        keepsScroll: false
                    )
                }
            
                self.updateLastUpdatedTimestamp(messages: messages)
            
                self.upsertMessagesInList(messages: self.discardingStaleMessages(messages), needReload: true)
            }
        }
    }
    
    /// Loads next messages from `lastUpdatedTimestamp`.
    public override func loadNextMessages() {
        // 잠금을 쥔 뒤에 채널이 없어 요청이 나가지 않으면 잠금이 풀리지 않아 이후 페이지를 불러오지 못한다.
        // 요청 대상을 먼저 확인한다.
        guard let channel = self.channel else { return }
        guard self.nextLock.try() else {
            Log.info("Next message already loading")
            return
        }
        
        Log.info("[Request] Next message list from : \(self.lastUpdatedTimestamp)")

        let params: MessageListParams = self.messageListParams.copy() as? MessageListParams ?? MessageListParams()
        params.previousResultSize = 0
        if params.nextResultSize == 0 {
            params.nextResultSize = self.defaultFetchLimit
        }

        self.isLoadingNext = true

        channel.getMessagesByTimestamp(
            self.lastUpdatedTimestamp,
            params: params
        ) { [weak self] messages, error in
            // Chat 콜백 큐를 바꾼 앱에서는 이 응답이 백그라운드에서 온다. 스크롤 조회와 목록 반영은 main에서 처리한다.
            // 오류 알림은 고객이 받는 지점(errorHandler)이라 develop처럼 main 작업 뒤에 Chat 콜백 큐에서 보낸다.
            // main에서 불리면 지금처럼 바로 실행된다.
            self?.executeOnMainThenNotifyErrorOnCallbackQueue({ [weak self] in
                guard let self else { return false }
                defer {
                    self.nextLock.unlock()
                    self.isLoadingNext = false
                }
            
                guard self.isValidResponse(messages: messages, error: error),
                      let messages = messages else {
                    Log.warning("Next message list request is not valid")
                    return error != nil
                }
            
                let prevHasNext = self.hasNext()
                self.hasMoreNext = messages.count >= params.nextResultSize
            
                var mergedList: [BaseMessage]?
                if !self.hasNext() && (self.hasNext() != prevHasNext) {
                    mergedList = self.flushCache(with: messages)
                }
            
                self.updateLastUpdatedTimestamp(messages: mergedList ?? messages)
            
                Log.info("[Next message Response] \(messages.count) messages")
            
                self.delegates.forEach {
                    $0.baseChannelViewModel(
                        self,
                        shouldUpdateScrollInMessageList: mergedList ?? messages,
                        forContext: nil,
                        keepsScroll: true
                    )
                }
                self.upsertMessagesInList(messages: self.discardingStaleMessages(mergedList ?? messages), needReload: true)
                return false
            }, notifyError: { [weak self] in
                guard let error = error else { return }
                self?.notifyListError(error)
            })
        }
    }
    
    /// Loads messages to both direction from given timestamp.
    ///
    /// - Parameters:
    ///   - startingPoint: Starting point to load messages from, or `nil` to load from the latest. (`Int64.max`)
    ///   - showIndicator: Whether to show indicator on load or not.
    public func loadBothMessages(timestamp: Int64?, showIndicator: Bool) {
        Log.info("[Request] Both message list from : \(String(describing: timestamp))")
        guard self.initialLock.try() else { return }
        
        self.delegates.forEach {
            $0.shouldUpdateLoadingState(showIndicator)
        }
        
        let params = self.messageListParams.copy() as? MessageListParams ?? MessageListParams()
        params.isInclusive = true
        
        let shouldFetchBoth: Bool = timestamp != nil
        
        if shouldFetchBoth {
            // prev & next
            
            // if one direction is 0, half the other direction to make both direction equal
            if params.previousResultSize == 0 {
                params.previousResultSize = params.nextResultSize / 2
                params.nextResultSize /= 2
            } else if params.nextResultSize == 0 {
                params.previousResultSize /= 2
                params.nextResultSize = params.previousResultSize / 2
            }
            
            // if one direction is 0, make it half of default limit
            if params.previousResultSize == 0 { params.previousResultSize = self.defaultFetchLimit / 2 }
            if params.nextResultSize == 0 { params.nextResultSize = self.defaultFetchLimit / 2 }
        } else {
            // prev only
            if params.previousResultSize == 0 {
                params.previousResultSize = self.defaultFetchLimit
            }
            params.nextResultSize = 0
        }
        
        let startingTimestamp: Int64 = timestamp ?? .max
        Log.info("Fetch from : \(startingTimestamp) limit: prev = \(params.previousResultSize), next = \(params.nextResultSize)")
        self.isLoadingNext = true
        
        channel?.getMessagesByTimestamp(
            startingTimestamp,
            params: params
        ) { [weak self] (messages, error) in
            // Chat 콜백 큐를 바꾼 앱에서는 이 응답이 백그라운드에서 온다. 첫 목록 반영은 main에서 처리한다.
            // 오류 알림은 고객이 받는 지점(errorHandler)이라 develop처럼 main 작업 뒤에 Chat 콜백 큐에서 보낸다.
            // main에서 불리면 지금처럼 바로 실행된다.
            self?.executeOnMainThenNotifyErrorOnCallbackQueue({ [weak self] in
                guard let self else { return false }
                defer { self.initialLock.unlock() }
            
                if error != nil {
                    self.delegates.forEach {
                        $0.shouldUpdateLoadingState(false)
                    }
                    return true
                }
            
                self.handleInitialResponse(
                    usedParam: params,
                    messages: messages,
                    error: error
                )
                return false
            }, notifyError: { [weak self] in
                guard let error = error else { return }
                self?.delegates.forEach {
                    $0.didReceiveError(error, isBlocker: false)
                }
            })
        }
    }
    
    /// Handles response from initial loading request of messages (see `loadInitialMessages(startingPoint:showIndicator:initialMessages:)`).
    /// - Parameters:
    ///   - usedParam: `MessageListParams` used in `loadInitialMessages`, or `nil` if it was called from custom message list.
    ///   - messages: Messages loaded.
    ///   - error: `SBError` from loading messages.
    private func handleInitialResponse(usedParam: MessageListParams?,
                                       messages: [BaseMessage]?,
                                       error: SBError?) {
        self.initSucceeded = error == nil
        
        defer { self.isLoadingNext = false }
        
        guard self.isValidResponse(messages: messages, error: error),
              let messages = messages else {
            Log.warning("Initial message list request is not valid")
            self.delegates.forEach {
                $0.shouldUpdateLoadingState(false)
            }
            return
        }
        
        Log.info("[Both message response] \(messages.count) messages")
        let startingTimestamp: Int64 = self.startingPoint ?? .max
        
        if let usedParam = usedParam {
            self.hasMorePrevious = messages
                .filter({ $0.createdAt <= startingTimestamp })
                .count >= usedParam.previousResultSize
            
            if usedParam.nextResultSize > 0 {
                // update hasNext only if message is fetched on next direction.
                self.hasMoreNext = messages
                    .filter({ $0.createdAt >= startingTimestamp })
                    .count >= usedParam.nextResultSize
            }
        }
        
        Log.info("""
            [Initial message response] Prev count : \(messages.filter({ $0.createdAt <= startingTimestamp }).count),
            prevLimit : \(String(describing: usedParam?.previousResultSize)),
            hasPrev : \(String(describing: self.hasPrevious))
            """)
        Log.info("""
            [Initial message response] Next count : \(messages.filter({ $0.createdAt >= startingTimestamp }).count),
            nextLimit : \(String(describing: usedParam?.nextResultSize)),
            hasNext : \(String(describing: self.hasNext))
            """)
        
        Log.info("[Initial message response] First : \(String(describing: messages.first)), Last : \(String(describing: messages.last))")
        
        self.updateLastUpdatedTimestamp(messages: messages)
        
        self.upsertMessagesInList(messages: messages, needReload: true)
    }
    
    override func handlePendingResendableMessage<Message: BaseMessage>(_ message: Message?, _ error: SBError?) {
        // Chat 콜백 큐를 바꾼 앱에서는 재전송 결과가 백그라운드에서 온다. 대기 메시지 정리와 목록 반영은 main에서 처리한다.
        // 오류 알림은 고객이 받는 지점(errorHandler)이라 develop처럼 대기 메시지 반영 뒤에 Chat 콜백 큐에서 보낸다.
        // main에서 불리면 지금처럼 바로 실행된다.
        self.executeOnMainThenNotifyErrorOnCallbackQueue({ [weak self] in
            guard let self else { return false }
            if error != nil {
                self.pendingMessageManager.upsertPendingMessage(
                    channelURL: message?.channelURL,
                    message: message
                )
            
                self.sortAllMessageList(needReload: true)
                return true
            
            } else {
                guard let message = message else { return false }
            
                self.pendingMessageManager.removePendingMessage(
                    channelURL: message.channelURL,
                    requestId: message.requestId
                )
            
                Log.info("[Succeed] Resend failed file message: \(message.description)")
            
                self.upsertMessagesInList(messages: [message], needReload: true)
                return false
            }
        }, notifyError: { [weak self] in
            guard let error = error else { return }
            self?.baseDelegates.forEach {
                $0.didReceiveError(error, isBlocker: false)
            }
            Log.error("[Failed] Resend failed user message request: \(error.localizedDescription)")
        })
    }
    
    // MARK: - Last Updated timestamp
    private func updateLastUpdatedTimestamp(messages: [BaseMessage]) {
        Log.info("hasNext : \(String(describing: self.hasNext)). first : \(String(describing: messages.first)), last : \(String(describing: messages.last))")
        
        let currentTime = self.currentTimeMillis
        var newTimestamp: Int64 = 0
        
        if self.hasNext() {
            if let latestMessage = messages.last {
                newTimestamp = latestMessage.createdAt
            }
        } else {
            // TODO: Remove after confirmation
            if let latestMessage = messages.last {
                newTimestamp = latestMessage.createdAt
            }
        }
        
        Log.info("newTimestamp : \(newTimestamp), lastUpdatedTimestamp : \(self.lastUpdatedTimestamp), currentTime : \(currentTime)")
        guard newTimestamp > self.lastUpdatedTimestamp else { return }
        self.setLastUpdatedTimestamp(timestamp: newTimestamp)
    }
    
    private func setLastUpdatedTimestamp(timestamp: Int64) {
        Log.info("set to \(timestamp)")
        self.lastUpdatedTimestamp = timestamp
    }
    
    private func resetLastUpdatedTimestamp() {
        let currentTime = self.currentTimeMillis
        self.lastUpdatedTimestamp = self.startingPoint ?? currentTime
        Log.info("reset timestamp to : \(self.lastUpdatedTimestamp), startingPoint : \(String(describing: self.startingPoint)) currentTime : \(currentTime)")
    }
    
    // MARK: - Changelog
    
    /// Loads SDK's changelog (updated + deleted) fully + new added messages (fully || once depending on `hasNext`)
    private func loadMessageChangeLogs() {
        guard self.initSucceeded else {
            self.loadInitialMessages(startingPoint: self.startingPoint, showIndicator: false, initialMessages: nil)
            return
        }
        
        /// Prevent loadNext being called if changelog is called
        guard self.nextLock.try() else { return }
        
        if self.hasNext() {
            self.messageCache?.loadNext()
        }

        self.requestMessageChangeLogs()
    }
    
    /// nextLock을 쥔 상태에서 changelog 한 쪽을 요청한다.
    /// 응답이 has_more면 잠금을 쥔 채로 다음 쪽을 이어 요청하고, 마지막 쪽 처리가 끝나면 잠금을 푼다.
    private func requestMessageChangeLogs() {
        let changeLogsParams = MessageChangeLogsParams.create(with: self.messageListParams)
        
        var completion: (([BaseMessage]?, [Int64]?, Bool, String?, SBError?) -> Void)!
        completion = { [weak self] updatedMessages, deletedMessageIds, hasMore, nextToken, error in
            // Chat 콜백 큐를 바꾼 앱에서는 changelog 응답이 백그라운드에서 온다. 스크롤 조회와 목록 반영은 main에서 처리한다.
            // 오류 알림은 고객이 받는 지점(errorHandler)이라 develop처럼 main 작업 뒤에 Chat 콜백 큐에서 보낸다.
            // main에서 불리면 지금처럼 바로 실행된다.
            self?.executeOnMainThenNotifyErrorOnCallbackQueue({ [weak self] in
                guard let self else { return false }
                self.handleChangelogResponse(
                    updatedMessages: updatedMessages,
                    deletedMessageIds: deletedMessageIds,
                    hasMore: hasMore,
                    nextToken: nextToken,
                    error: error
                )
                return error != nil
            }, notifyError: { [weak self] in
                guard let error = error else { return }
                self?.notifyListError(error)
            })
        }
        
        if let token = self.changelogToken {
            Log.info("[Request] Message change logs with token")
            self.channel?.getMessageChangeLogs(
                token: token,
                params: changeLogsParams,
                completionHandler: completion
            )
        } else {
            Log.info("[Request] Message change logs with last updated timestamp")
            self.channel?.getMessageChangeLogs(
                timestamp: self.lastUpdatedTimestamp,
                params: changeLogsParams,
                completionHandler: completion
            )
        }
    }
    
    /// Separated loadNext for changelog and normal loading on scroll.
    /// Difference on limit + handling response (setting hasNext, updatedAt, etc)
    private func loadNextMessagesForChangelog(completion: @escaping ([BaseMessage]) -> Void) {
        Log.info("[Request] Changelog added message list from : \(self.lastUpdatedTimestamp)")
        
        let params: MessageListParams = messageListParams.copy() as? MessageListParams ?? MessageListParams()
        params.previousResultSize = 0
        params.nextResultSize = self.changelogFetchLimit
        
        self.channel?.getMessagesByTimestamp(self.lastUpdatedTimestamp, params: params) { [weak self] messages, error in
            // changelog 뒤 새 메시지 응답도 Chat 콜백 큐로 온다. 스크롤 조회와 목록 반영은 main에서 처리한다.
            // 오류 알림은 고객이 받는 지점(errorHandler)이라 develop처럼 main 작업 뒤에 Chat 콜백 큐에서 보낸다.
            self?.executeOnMainThenNotifyErrorOnCallbackQueue({ [weak self] in
                guard let self else { return false }

                guard self.isValidResponse(messages: messages, error: error),
                      let messages = messages else {
                    Log.warning("Changelog added message list request is not valid")
                    self.nextLock.unlock()
                    return error != nil
                }

                Log.info("[Changelog added response] \(messages.count) messages")
                completion(messages)
                return false
            }, notifyError: { [weak self] in
                guard let error = error else { return }
                self?.notifyListError(error)
            })
        }
    }
    
    /// Handling response for Messaging SDK's `getMessageChangeLogs`
    /// Loads SDK's changelog (updated + deleted) fully + new added messages (fully || once depending on `hasNext`)
    private func handleChangelogResponse(updatedMessages: [BaseMessage]?,
                                         deletedMessageIds: [Int64]?,
                                         hasMore: Bool,
                                         nextToken: String?,
                                         error: SBError?) {
        if let error = error {
            Log.error("""
                [Failed] Message change logs request:
                \(error.localizedDescription)
                """)
            
            self.nextLock.unlock()
            // 오류 알림은 부른 쪽이 이 정리 뒤에 Chat 콜백 큐에서 보낸다.
            return
        }
        
        Log.info("""
            [Response]
            \(String(format: "%d updated messages", updatedMessages?.count ?? 0)),
            \(String(format: "%d deleted messages", deletedMessageIds?.count ?? 0))
            """)
        
        self.changelogToken = nextToken
        
        self.handleChangelogResponse(
            updatedMessages: updatedMessages,
            deletedMessageIds: deletedMessageIds
        )
        
        if hasMore {
            // 이미 nextLock을 쥐고 있다. loadMessageChangeLogs()는 잠금을 다시 try해 실패하고 돌아가므로,
            // 다음 쪽 요청이 나가지 않고 잠금도 풀리지 않는다. 잠금을 쥔 채로 다음 쪽만 요청한다.
            self.requestMessageChangeLogs()
        } else {
            isLoadingNext = true
            
            var loadNextCompletion: (([BaseMessage]) -> Void)!
            loadNextCompletion = { [weak self] messages in
                guard let self = self else { return }
                
                if let firstMessage = messages.first {
                    self.setLastUpdatedTimestamp(timestamp: firstMessage.createdAt)
                }
                
                let canLoadMore = self.handleChangelogResponse(addedMessages: messages)
                guard canLoadMore else {
                    self.nextLock.unlock()
                    self.isLoadingNext = false
                    return
                }
                
                self.loadNextMessagesForChangelog(completion: loadNextCompletion)
            }
            
            self.loadNextMessagesForChangelog(completion: loadNextCompletion)
        }
    }
    
    /// Handling updated & deleted messages
    private func handleChangelogResponse(updatedMessages: [BaseMessage]?, deletedMessageIds: [Int64]?) {
        if let updatedMessages = updatedMessages,
           !updatedMessages.isEmpty {
            self.delegates.forEach {
                $0.baseChannelViewModel(
                    self,
                    shouldUpdateScrollInMessageList: updatedMessages,
                    forContext: nil,
                    keepsScroll: false
                )
            }
            self.upsertMessagesInList(messages: self.discardingStaleMessages(updatedMessages), needReload: true)
            
        }
        if let deletedMessageIds = deletedMessageIds,
           !deletedMessageIds.isEmpty {
            self.deleteMessagesInList(messageIds: deletedMessageIds, needReload: true)
        }
        
        self.messageCache?.applyChangeLog(updated: updatedMessages,
                                         deleted: deletedMessageIds)
    }
    
    /// Handling added messages
    ///
    /// - Returns: Whether there's more messages to fetch or not.
    private func handleChangelogResponse(addedMessages: [BaseMessage]) -> Bool {
        var mergedList: [BaseMessage]?
        let hasMore = addedMessages.count >= self.changelogFetchLimit
        
        if !hasMore, self.hasNext() {
            self.hasMoreNext = false
            mergedList = self.flushCache(with: addedMessages)
        }

        self.delegates.forEach {
            $0.baseChannelViewModel(
                self,
                shouldUpdateScrollInMessageList: mergedList ?? addedMessages,
                forContext: nil,
                keepsScroll: true
            )
        }
        self.upsertMessagesInList(messages: self.discardingStaleMessages(mergedList ?? addedMessages), needReload: true)
        
        Log.info("Loaded added messages : \(addedMessages.count), hasNext : \(String(describing: self.hasNext))")
        
        return hasMore
    }
    
    // MARK: - Message
    open func setupSendUserMessageCompletionHandlers() {
        self.sendUserMessageCompletionHandler = { [weak self] userMessage, error in
            // Chat 콜백 큐를 바꾼 앱에서는 전송 결과가 백그라운드에서 온다. 대기 메시지 정리와 목록 반영은 main에서 처리한다.
            // 오류 알림은 고객이 받는 지점(errorHandler)이라 develop처럼 대기 메시지 반영 뒤에 Chat 콜백 큐에서 보낸다.
            // main에서 불리면 지금처럼 바로 실행된다.
            self?.executeOnMainThenNotifyErrorOnCallbackQueue({ [weak self] in
                guard let self else { return false }
                guard self.channel is OpenChannel else { return false }
            
                if error != nil {
                    self.pendingMessageManager.upsertPendingMessage(
                        channelURL: userMessage?.channelURL,
                        message: userMessage
                    )
                
                    self.sortAllMessageList(needReload: true)
                    return true
                }

                guard let userMessage = userMessage else { return false }
            
                self.pendingMessageManager.removePendingMessage(
                    channelURL: userMessage.channelURL,
                    requestId: userMessage.requestId
                )
            
                Log.info("[Succeed] Send user message: \(userMessage.description)")
                self.upsertMessagesInList(messages: [userMessage], needReload: true)
                return false
            }, notifyError: { [weak self] in
                guard let error = error else { return }
                self?.baseDelegates.forEach {
                    $0.didReceiveError(error)
                }
                Log.error("[Failed] Send user message request: \(error.localizedDescription)")
            })
        }
    }

    open func setupSendFileMessageCompletionHandlers() {
        self.sendFileMessageCompletionHandler = { [weak self] fileMessage, error in
            // Chat 콜백 큐를 바꾼 앱에서는 전송 결과가 백그라운드에서 온다. 대기 메시지 정리와 목록 반영은 main에서 처리한다.
            // 오류 알림은 고객이 받는 지점(errorHandler)이라 develop처럼 대기 메시지 반영 뒤에 Chat 콜백 큐에서 보낸다.
            // main에서 불리면 지금처럼 바로 실행된다.
            self?.executeOnMainThenNotifyErrorOnCallbackQueue({ [weak self] in
                guard let self else { return false }
                guard self.channel is OpenChannel else { return false }
            
                if error != nil {
                    if let fileMessage = fileMessage, self.messageListParams.belongsTo(fileMessage) {
                        self.pendingMessageManager.upsertPendingMessage(
                            channelURL: fileMessage.channelURL,
                            message: fileMessage
                        )
                    }
                
                    self.sortAllMessageList(needReload: true)
                    return true
                }

                guard let fileMessage = fileMessage else { return false }
            
                self.pendingMessageManager.removePendingMessage(
                    channelURL: fileMessage.channelURL,
                    requestId: fileMessage.requestId
                )
            
                Log.info("[Succeed] Send file message: \(fileMessage.description)")
            
                self.upsertMessagesInList(messages: [fileMessage], needReload: true)
                return false
            }, notifyError: { [weak self] in
                guard let error = error else { return }
                self?.baseDelegates.forEach {
                    $0.didReceiveError(error)
                }
                Log.error(
                    """
                    [Failed] Send file message request:
                    \(error.localizedDescription)
                    """
                )
            })
        }
    }
    
    // MARK: - Common
    
    /// Checks if the response of loading message is valid.
    /// - Parameters:
    ///   - messages: Messages loaded.
    ///   - error: `SBError` from loading messages.
    /// - Returns: `true` if response is valid.
    /// 목록 응답 오류를 알린다. 고객이 받는 지점(errorHandler)이라 Chat 콜백 큐에서 부른다.
    private func notifyListError(_ error: SBError) {
        self.delegates.forEach { $0.didReceiveError(error, isBlocker: true) }
    }

    private func isValidResponse(messages: [BaseMessage]?, error: SBError?) -> Bool {
        if let error = error {
            Log.error("[Failed] Message list request: \(error)")
            self.isLoadingNext = false
            // 오류 알림(`notifyListError`)은 부른 쪽이 이 정리 뒤에 Chat 콜백 큐에서 보낸다.
            return false
        }
        
        guard messages != nil else {
            Log.warning("Message list request is nil")
            self.isLoadingNext = false
            return false
        }
        
        return true
    }
    
    public override func hasNext() -> Bool {
        return self.hasMoreNext
    }
    
    public override func hasPrevious() -> Bool {
        return self.hasMorePrevious
    }
    
    public override func getStartingPoint() -> Int64? {
        return self.startingPoint
    }
    
    override func reset() {
        self.hasMorePrevious = true
        self.hasMoreNext = self.startingPoint != nil
        self.resetLastUpdatedTimestamp()
        
        super.reset()
    }
}

// MARK: - ConnectionDelegate
extension SBUOpenChannelViewModel {
    // MARK: ConnectionDelegate
    open override func didSucceedReconnection() {
        super.didSucceedReconnection()
    }
}

// MARK: - OpenChannelDelegate
extension SBUOpenChannelViewModel: OpenChannelDelegate {
    // Received message
    open override func channel(_ channel: BaseChannel, didReceive message: BaseMessage) {
        // Chat 콜백 큐를 바꾼 앱에서는 이 콜백이 백그라운드에서 온다. 스크롤 위치 읽기, 새 메시지 안내와 목록 갱신은 main에서 한다.
        // main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain {
            guard self.channel?.channelURL == channel.channelURL else { return }
            guard self.messageListParams.belongsTo(message) else { return }

            super.channel(channel, didReceive: message)
        
            let isScrollNearBottom = self.dataSource?.baseChannelViewModel(self, isScrollNearBottomInChannel: self.channel) ?? true
            if self.hasNext() == true || isScrollNearBottom == false {
                self.messageCache?.add(messages: [message])

                guard message is UserMessage || message is FileMessage else { return }
            
                if let channel = self.channel {
                    self.delegates.forEach { $0.baseChannelViewModel(self, didReceiveNewMessage: message, forChannel: channel) }
                }
            }
        
            if self.hasNext() == false {
                self.delegates.forEach { $0.baseChannelViewModel(
                    self,
                    shouldUpdateScrollInMessageList: [message],
                    forContext: nil,
                    keepsScroll: !isScrollNearBottom
                ) }
            
                self.upsertMessagesInList(messages: [message], needReload: true)
            }
        }
    }
    
    // Updated message
    open override func channel(_ channel: BaseChannel, didUpdate message: BaseMessage) {
        // Chat 콜백 큐를 바꾼 앱에서는 이 콜백이 백그라운드에서 온다. 전송 결과, 메시지 수신처럼 main에서 도착 순서대로 처리한다
        // (전송 성공 뒤 수정이나 삭제가 이어 와도 목록 변경 순서가 뒤집히지 않게). main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            guard self.channel?.channelURL == channel.channelURL else { return }
            Log.info("Did update message: \(message)")
            // 맨 아래로 내려가면 캐시를 목록에 합치므로, 캐시에 있는 메시지도 함께 고친다.
            self.messageCache?.applyChangeLog(updated: [message], deleted: nil)
            self.updateMessagesInList(messages: [message], needReload: true)
        }
    }
    
    // Deleted message
    open override func channel(_ channel: BaseChannel, messageWasDeleted messageId: Int64) {
        // Chat 콜백 큐를 바꾼 앱에서는 이 콜백이 백그라운드에서 온다. 전송 결과, 메시지 수신처럼 main에서 도착 순서대로 처리한다
        // (전송 성공 뒤 수정이나 삭제가 이어 와도 목록 변경 순서가 뒤집히지 않게). main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            guard self.channel?.channelURL == channel.channelURL else { return }
            Log.info("Message was deleted: \(messageId)")
            self.deletedMessageIds.insert(messageId)
            self.messageCache?.applyChangeLog(updated: nil, deleted: [messageId])
            self.deleteMessagesInList(messageIds: [messageId], needReload: true)
        }
    }
      
    /// 채널 이벤트가 지금 채널의 것인지는 channel 대입(채널 로드)과 같은 main에서 판정한다.
    /// Chat 콜백 큐를 바꾼 앱에서 조회 응답이 main에 대입을 예약한 직후 이벤트가 와도, develop처럼 대입이 끝난 뒤의 channel로 거른다.
    /// 지금 채널이면 `onMain`을 같은 main 블록에서 하고, 화면 알림(`notify`)은 develop처럼 Chat 콜백 큐에서 보낸다.
    /// main에서 불리면 모두 바로 실행된다.
    private func handleEventIfCurrentChannel(
        _ channelURL: String,
        onMain: (() -> Void)? = nil,
        notify: @escaping () -> Void
    ) {
        Thread.executeOnMainThenNotifyOnCallbackQueue({ [weak self] in
            guard let self = self, self.channel?.channelURL == channelURL else { return false }
            onMain?()
            return true
        }, notify: notify)
    }
      
    open override func channelWasChanged(_ channel: BaseChannel) {
        guard let channel = channel as? OpenChannel else { return }
        self.handleEventIfCurrentChannel(
            channel.channelURL,
            onMain: { [weak self] in
                self?.channel = channel
            },
            notify: { [weak self] in
                guard let self = self else { return }
                Log.info("Channel was changed, ChannelURL:\(channel.channelURL)")

                let context = MessageContext(source: .eventChannelChanged, sendingStatus: .succeeded)
                self.delegates.forEach { $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context) }
            }
        )
    }
    
    open override func channelWasFrozen(_ channel: BaseChannel) {
        guard let channel = channel as? OpenChannel else { return }
        self.handleEventIfCurrentChannel(channel.channelURL) { [weak self] in
            guard let self = self else { return }
            Log.info("Channel was frozen, ChannelURL:\(channel.channelURL)")
            
            let context = MessageContext(source: .eventChannelFrozen, sendingStatus: .succeeded)
            self.delegates.forEach { $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context) }
        }
    }
    
    open override func channelWasUnfrozen(_ channel: BaseChannel) {
        guard let channel = channel as? OpenChannel else { return }
        self.handleEventIfCurrentChannel(channel.channelURL) { [weak self] in
            guard let self = self else { return }
            Log.info("Channel was unfrozen, ChannelURL:\(channel.channelURL)")
            
            let context = MessageContext(source: .eventChannelUnfrozen, sendingStatus: .succeeded)
            self.delegates.forEach { $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context) }
        }
    }
    
    open override func channel(_ channel: BaseChannel, userWasMuted user: RestrictedUser) {
        self.handleEventIfCurrentChannel(channel.channelURL) { [weak self] in
            guard let self = self else { return }
            if user.userId == SBUGlobals.currentUser?.userId {
                Log.info("You are muted.")
                let context = MessageContext(source: .eventUserMuted, sendingStatus: .succeeded)
                self.delegates.forEach { $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context) }
            }
        }
    }
    
    open override func channel(_ channel: BaseChannel, userWasUnmuted user: User) {
        self.handleEventIfCurrentChannel(channel.channelURL) { [weak self] in
            guard let self = self else { return }
            if user.userId == SBUGlobals.currentUser?.userId {
                Log.info("You are unmuted.")
                let context = MessageContext(source: .eventUserUnmuted, sendingStatus: .succeeded)
                self.delegates.forEach { $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context) }
            }
        }
    }
    
    open override func channelDidUpdateOperators(_ channel: BaseChannel) {
        self.handleEventIfCurrentChannel(channel.channelURL) { [weak self] in
            guard let self = self else { return }
            let context = MessageContext(source: .eventOperatorUpdated, sendingStatus: .succeeded)
            self.delegates.forEach { $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context) }
        }
    }

    open override func channel(_ channel: BaseChannel, userWasBanned user: RestrictedUser) {
        self.handleEventIfCurrentChannel(channel.channelURL) { [weak self] in
            guard let self = self else { return }
            if user.userId == SBUGlobals.currentUser?.userId {
                Log.info("You are banned.")
                self.delegates.forEach { $0.baseChannelViewModel(self, shouldDismissForChannel: channel) }
            } else {
                let context = MessageContext(source: .eventUserBanned, sendingStatus: .succeeded)
                self.delegates.forEach { $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context) }
            }
        }
    }
    
    open func channel(_ channel: OpenChannel, userDidEnter user: User) {
        self.handleEventIfCurrentChannel(channel.channelURL) { [weak self] in
            guard let self = self else { return }
            let context = MessageContext(source: .eventChannelMemberCountChanged, sendingStatus: .succeeded)
            self.delegates.forEach { $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context) }
            self.delegates.forEach { $0.openChannelViewModel(self, userDidEnter: user, forChannel: channel) }
        }
    }
    
    open func channel(_ channel: OpenChannel, userDidExit user: User) {
        self.handleEventIfCurrentChannel(channel.channelURL) { [weak self] in
            guard let self = self else { return }
            let context = MessageContext(source: .eventChannelMemberCountChanged, sendingStatus: .succeeded)
            self.delegates.forEach { $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context) }
            self.delegates.forEach { $0.openChannelViewModel(self, userDidExit: user, forChannel: channel) }
        }
    }
    
    open override func channelWasDeleted(_ channelURL: String, channelType: ChannelType) {
        self.handleEventIfCurrentChannel(channelURL) { [weak self] in
            guard let self = self else { return }
            let context = MessageContext(source: .eventChannelDeleted, sendingStatus: .succeeded)
            self.delegates.forEach { $0.baseChannelViewModel(self, didChangeChannel: nil, withContext: context) }
        }
    }
}
