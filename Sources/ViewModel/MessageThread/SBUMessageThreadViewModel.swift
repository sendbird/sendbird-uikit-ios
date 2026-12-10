//
//  SBUMessageThreadViewModel.swift
//  SendbirdUIKit
//
//  Created by Tez Park on 2022/11/01.
//  Copyright © 2022 Sendbird, Inc. All rights reserved.
//

import UIKit
import SendbirdChatSDK

/// Methods to get data source for the `SBUMessageThreadViewModel`.
public protocol SBUMessageThreadViewModelDataSource: SBUBaseChannelViewModelDataSource { }

public protocol SBUMessageThreadViewModelDelegate: SBUBaseChannelViewModelDelegate {
    /// Called when the message thread has received mentional member list. Please refer to `loadSuggestedMentions(with:)` in `SBUMessageThreadViewModel`.
    /// - Parameters:
    ///   - viewModel: `SBUMessageThreadViewModel` object.
    ///   - members: Mentional members
    func messageThreadViewModel(
        _ viewModel: SBUMessageThreadViewModel,
        didReceiveSuggestedMentions members: [SBUUser]?
    )
    
    /// Called when the message thread has loaded parent message.
    /// - Parameters:
    ///   - viewModel: `SBUMessageThreadViewModel` object.
    ///   - parentMessage: Mentional members
    func messageThreadViewModel(
        _ viewModel: SBUMessageThreadViewModel,
        didLoadParentMessage parentMessage: BaseMessage?
    )
    
    /// Called when the message thread has updated parent message.
    /// - Parameters:
    ///   - viewModel: `SBUMessageThreadViewModel` object.
    ///   - parentMessage: Mentional members
    func messageThreadViewModel(
        _ viewModel: SBUMessageThreadViewModel,
        didUpdateParentMessage parentMessage: BaseMessage?
    )
    
    /// Called when the message thread should be dismissed.
    func messageThreadViewModelShouldDismissMessageThread(_ viewModel: SBUMessageThreadViewModel)
    
    func messageThreadViewModel(
        _ viewModel: SBUMessageThreadViewModel,
        didFinishUploadingFileAt index: Int,
        multipleFilesMessageRequestId requestId: String
    )
}

open class SBUMessageThreadViewModel: SBUBaseChannelViewModel {
    /**
     - Header: Channel delegate
     - ParentMessage: Channel delegate, MessageCollection
     - ThreadedMessage list: Channel delegate
     - Pending message: MessageCollection
     */
    
    // MARK: - Constant
    private let changelogFetchLimit: Int = 100
    
    // MARK: - Logic properties (Public)
    public weak var delegate: SBUMessageThreadViewModelDelegate? {
        get { self.baseDelegate as? SBUMessageThreadViewModelDelegate }
        set { self.baseDelegate = newValue }
    }
    
    public weak var dataSource: SBUMessageThreadViewModelDataSource? {
        get { self.baseDataSource as? SBUMessageThreadViewModelDataSource }
        set { self.baseDataSource = newValue }
    }
    
    // MARK: SwiftUI (Internal)
    var delegates: WeakDelegateStorage<SBUMessageThreadViewModelDelegate> {
        let computedDelegates = WeakDelegateStorage<SBUMessageThreadViewModelDelegate>()
        self.baseDelegates.allKeyValuePairs().forEach { key, value in
            if let delegate = value as? SBUMessageThreadViewModelDelegate {
                computedDelegates.addDelegate(delegate, type: key)
            }
        }
        return computedDelegates
    }
    
    public internal(set) var customizedThreadedMessageListParams: ThreadedMessageListParams?
    public internal(set) var threadedMessageListParams = ThreadedMessageListParams()
    
    // swiftlint:disable identifier_name
    /// A completion handler that is called after sending a multiple files message is completed.
    /// - Note: This interface is beta. We do not gaurantee this interface to work properly yet.
    /// - Since: [NEXT_VERSION_MFM_THREAD]
    public var sendMultipleFilesMessageCompletionHandler: SendbirdChatSDK.MultipleFilesMessageHandler?
    // swiftlint:enable identifier_name

    // MARK: - Logic properties (Private)
    
    @SBUAtomic private var hasMorePrevious: Bool = true
    @SBUAtomic private var hasMoreNext: Bool = false
    
    @SBUAtomic private var changelogToken: String?
    @SBUAtomic private var lastUpdatedTimestamp: Int64 = 0
    private var currentTimeMillis: Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
    
    private var initSucceeded: Bool = false
    
    var parentMessage: BaseMessage?
    var parentMessageId: Int64?
    
    var debouncer: SBUDebouncer?
    var suggestedMemberList: [SBUUser]?
    var query: MemberListQuery?
    
    var messageCollection: MessageCollection? // for parent message's reply update
    
    // MARK: - LifeCycle
    required public init(
        channel: BaseChannel? = nil,
        channelURL: String? = nil,
        parentMessage: BaseMessage? = nil,
        parentMessageId: Int64? = 0,
        threadedMessageListParams: ThreadedMessageListParams? = nil,
        startingPoint: Int64? = .max,
        delegate: SBUMessageThreadViewModelDelegate? = nil,
        dataSource: SBUMessageThreadViewModelDataSource? = nil
    ) {
        super.init()
        self.commonDelegate = delegate
        
        self.delegate = delegate
        self.baseDelegates.addDelegate(self.delegate, type: .uikit)
        
        self.dataSource = dataSource
        self.isTransformedList = false
        self.isThreadMessageMode = true
        
        self.pendingMessageManager = SBUPendingMessageManager.shared
        
        SendbirdChat.addChannelDelegate(
            self,
            identifier: "\(SBUConstant.groupChannelDelegateIdentifier).\(self.description)"
        )
        
        self.debouncer = SBUDebouncer(
            debounceTime: SBUGlobals.userMentionConfig?.debounceTime ?? SBUDebouncer.defaultTime
        )
        
        if let channel = channel {
            self.channel = channel
            self.channelURL = channel.channelURL
        } else if let channelURL = channelURL {
            self.channelURL = channelURL
        }
        
        if let parentMessage = parentMessage {
            self.parentMessage = parentMessage
            self.parentMessageId = parentMessage.messageId
        } else if let parentMessageId = parentMessageId {
            self.parentMessageId = parentMessageId
        }
        
        guard let channelURL = self.channelURL,
              let parentMessageId = self.parentMessageId else { return }
        
        self.initializeAndLoad(
            channelURL: channelURL,
            parentMessageId: parentMessageId,
            threadedMessageListParams: threadedMessageListParams,
            startingPoint: startingPoint
        )
    }
    
    func initializeAndLoad(
        channelURL: String,
        parentMessageId: Int64,
        threadedMessageListParams: ThreadedMessageListParams? = nil,
        startingPoint: Int64? = nil
    ) {
        self.channelURL = channelURL
        self.parentMessageId = parentMessageId
        
        if let threadedMessageListParams { self.customizedThreadedMessageListParams = threadedMessageListParams }
        if let startingPoint { self.startingPoint = startingPoint }
        
        self.loadChannelAndMessages(channelURL: channelURL)
        
        self.setupSendUserMessageCompletionHandlers()
        self.setupSendFileMessageCompletionHandlers()
    }
    
    deinit {
        self.messageCollection?.dispose()
        
        SendbirdChat.removeChannelDelegate(
            forIdentifier: "\(SBUConstant.groupChannelDelegateIdentifier).\(self.description)"
        )
    }
    
    /// Loads channel and messages
    ///
    /// Process order
    /// ```
    /// 1. Connect
    /// 2. loadChannel
    /// 3. loadParentMessage
    /// 4. loadThreadedMessage
    /// ```
    ///
    /// - Parameter channelURL: channel URL string
    public func loadChannelAndMessages(channelURL: String?) {
        guard let channelURL = self.channelURL else { return }
        
        // 1. Connect
        SendbirdUI.connectIfNeeded { [weak self] _, error in
            if let error = error {
                self?.delegates.forEach {
                    $0.didReceiveError(error, isBlocker: true)
                }
                return
            }
            
            // 2. loadChannel
            self?.loadChannel(
                channelURL: channelURL,
                completionHandler: { channel, error in
                    guard error == nil,
                          let parentMessageId = self?.parentMessageId,
                          let channel = channel else {
                        self?.delegates.forEach {
                            $0.didReceiveError(error, isBlocker: true)
                        }
                        return
                    }
                    
                    self?.channel = channel
                    
                    // 3. loadParentMessage
                    self?.loadParentMessage(
                        parentMessageId: parentMessageId,
                        channelURL: channelURL,
                        isInitilize: true,
                        completionHandler: { parentMessage, error in
                            guard error == nil, let parentMessage = parentMessage else {
                                self?.delegates.forEach {
                                    $0.didReceiveError(error, isBlocker: true)
                                }
                                return
                            }
                            
                            // 부모 메시지 응답은 Chat 콜백 큐(백그라운드일 수 있음)에서 온다. 화면에 부모 메시지를 넘기고
                            // 답글 목록을 여는 일은 main에서 한다. main에서 불리면 지금처럼 바로 실행된다.
                            Thread.executeOnMain {
                                self?.parentMessage = parentMessage
                                if let self = self {
                                    self.delegates.forEach {
                                        $0.messageThreadViewModel(
                                            self,
                                            didLoadParentMessage: parentMessage
                                        )
                                    }
                                }

                                // 4. loadThreadedMessage
                                self?.loadInitialMessages(
                                    startingPoint: self?.startingPoint,
                                    showIndicator: true,
                                    initialMessages: nil
                                )

                                guard let self = self,
                                      let channel = self.channel as? GroupChannel else { return }
                                self.messageCollection = SendbirdChat.createMessageCollection(
                                    channel: channel,
                                    startingPoint: .max,
                                    params: self.messageListParams
                                )
                                self.messageCollection?.delegate = self
                            }
                        }
                    )
                }
            )
        }
    }
    
    // MARK: - Channel
    public override func loadChannel(channelURL: String,
                                     messageListParams: MessageListParams? = nil,
                                     completionHandler: ((BaseChannel?, SBError?) -> Void)? = nil) {
        Log.info("[Request] Load channel: \(String(channelURL))")
        GroupChannel.getChannel(url: channelURL) { [weak self] channel, error in
            guard let self = self else {
                completionHandler?(nil, error)
                return
            }
            
            self.channel = channel
            guard self.canProceed(with: channel, error: error) else {
                completionHandler?(nil, error)
                return
            }
            
            // 채널 전체(description)를 문자열로 만들지 않고 URL만 남긴다.
            Log.info("[Succeed] Load channel request: \(self.channel?.channelURL ?? "")")
            
            // background refresh to check if user is banned or not.
            self.refreshChannel()
            
            // for updating channel information when the connection state is closed at the time of initial load.
            if SendbirdChat.getConnectState() == .closed {
                let context = MessageContext(
                    source: .eventChannelChanged,
                    sendingStatus: .succeeded
                )
                self.delegates.forEach {
                    $0.baseChannelViewModel(
                        self,
                        didChangeChannel: channel,
                        withContext: context
                    )
                }
                // completionHandler는 분기 밖에서 한 번만 부름(여기서도 부르면 부모 메시지와 목록을 두 번 불러옴)
            }
            
            completionHandler?(channel, nil)
        }
    }
    
    public override func refreshChannel() {
        if let channel = self.channel as? GroupChannel {
            channel.refresh { [weak self] error in
                guard let self = self else { return }
                guard self.canProceed(with: channel, error: error) == true else {
                    let context = MessageContext(source: .eventChannelChanged, sendingStatus: .failed)
                    self.delegates.forEach {
                        $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context)
                    }
                    return
                }
                
                let context = MessageContext(
                    source: .eventChannelChanged,
                    sendingStatus: .succeeded
                )
                self.delegates.forEach {
                    $0.baseChannelViewModel(
                        self,
                        didChangeChannel: channel,
                        withContext: context
                    )
                }
            }
        } else if let channelURL = self.channelURL {
            self.loadChannel(channelURL: channelURL)
        }
    }
    
    private func canProceed(with channel: GroupChannel?, error: SBError?) -> Bool {
        if let error = error {
            Log.error("[Failed] Load channel request: \(error.localizedDescription)")
            
            if error.code == ChatError.nonAuthorized.rawValue {
                self.delegates.forEach {
                    $0.baseChannelViewModel(self, shouldDismissForChannel: nil)
                }
            } else {
                // Currently thread messages do not support local caching.
//                if SendbirdChat.isLocalCachingEnabled { return true }
                self.delegates.forEach {
                    $0.didReceiveError(error, isBlocker: true)
                }
            }
            return false
        }
        
        guard let channel = channel,
              channel.myMemberState != .none
        else {
            self.delegates.forEach {
                $0.baseChannelViewModel(self, shouldDismissForChannel: channel)
            }
            return false
        }
        
        return true
    }
    
    // MARK: - Parent Message
    
    /// Loads parent message.
    /// - Parameters:
    ///   - parentMessageId: Parent message Id
    ///   - channelURL: channel URL string
    ///   - isInitilize: For initialization process, set this value to `true`.
    ///   - completionHandler: completion handler
    public func loadParentMessage(parentMessageId: Int64,
                                  channelURL: String,
                                  isInitilize: Bool? = false,
                                  completionHandler: ((BaseMessage?, SBError?) -> Void)? = nil) {
        if let parentMessage = self.parentMessage, !isInitialLoading {
            // TODO: collection 붙이면 collection 에서 가져오는거 먼저 처리
            completionHandler?(parentMessage, nil)
            return
        }
        
        let params = MessageRetrievalParams()
        params.messageId = parentMessageId
        params.channelType = .group
        params.channelURL = channelURL
        params.includeThreadInfo = true
        params.includeReactions = true
        params.includeMetaArray = true
        
        // 공개 completion은 Chat 콜백 큐에서 그대로 부른다. 화면을 바꾸는 SDK 내부 호출자가 main으로 넘긴다.
        BaseMessage.getMessage(params: params) { (message, error) in
            guard error == nil else {
                completionHandler?(nil, error)
                return
            }

            completionHandler?(message, nil)
        }
    }
    
    /// Updates parent message.
    public func updateParentMessage() {
        guard let parentMessageId = parentMessageId,
              let channelURL = channelURL else { return }
        self.loadParentMessage(
            parentMessageId: parentMessageId,
            channelURL: channelURL
        ) { parentMessage, error in
            guard error == nil, let parentMessage = parentMessage else {
                return
            }
            // 부모 메시지 응답은 Chat 콜백 큐(백그라운드일 수 있음)에서 온다. 받은 화면이 입력창과 상단 정보를 바꾸므로 main에서 넘긴다.
            // main에서 불리면 지금처럼 바로 실행된다.
            Thread.executeOnMain {
                self.parentMessage = parentMessage
                self.delegates.forEach {
                    $0.messageThreadViewModel(self, didUpdateParentMessage: self.parentMessage)
                }
            }
        }
    }
    
    // MARK: - Load Threaded Messages
    public override func loadInitialMessages(startingPoint: Int64?,
                                             showIndicator: Bool,
                                             initialMessages: [BaseMessage]?) {
        guard SendbirdChat.getConnectState() == .open else { return }
        
        Log.info("""
            loadInitialMessages,
            startingPoint : \(String(describing: startingPoint)),
            initialMessages : \(String(describing: initialMessages))
            """
        )
        
        // Caution in function call order
        self.startingPoint = startingPoint
        self.isInitialLoading = true
        self.reset()
        
        if let initialMessages = initialMessages,
           !initialMessages.isEmpty {
            self.handleInitialResponse(usedParam: nil, messages: initialMessages, error: nil)
        } else {
            self.loadBothMessages(timestamp: startingPoint, showIndicator: showIndicator)
        }
    }
    
    public override func loadPrevMessages() {
        self.loadPrevMessages(timestamp: self.messageList.first?.createdAt)
    }
    
    /// Loads previous messages from given timestamp. Load messages from the latest (`Int64.max`).
    public func loadPrevMessages(timestamp: Int64?) {
        // 잠금을 쥔 뒤에 부모 메시지가 없어 요청이 나가지 않으면 잠금과 로딩 표시가 풀리지 않아 이후 페이지를 불러오지 못한다.
        // 요청 대상을 먼저 확인한다.
        guard let parentMessage = self.parentMessage else { return }
        guard self.prevLock.try() else {
            Log.info("Prev message already loading")
            return
        }
        
        Log.info("[Request] Prev message list from : \(String(describing: timestamp))")
        
        self.isLoadingPrev = true
        
        let params = (self.threadedMessageListParams.copy() as? ThreadedMessageListParams) ?? ThreadedMessageListParams()
        params.nextResultSize = 0
        if params.previousResultSize == 0 {
            params.previousResultSize = self.defaultFetchLimit
            params.includeReactions = SBUEmojiManager.isReactionEnabled(channel: channel)
            params.includeParentMessageInfo = true
        }
        
        parentMessage.getThreadedMessages(
            timestamp: timestamp ?? .max,
            params: params,
            completionHandler: { [weak self] _, messages, error in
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
                
                    if error != nil {
                        self.isLoadingPrev = false
                        return
                    }
                
                    guard self.isValidResponse(messages: messages, error: error),
                          let messages = messages else {
                        Log.warning("Prev message list request is not valid")
                        self.isLoadingPrev = false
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
                
                    self.isLoadingPrev = false
                }
            }
        )
    }
    
    public override func loadNextMessages() {
        // 잠금을 쥔 뒤에 부모 메시지가 없어 요청이 나가지 않으면 잠금과 로딩 표시가 풀리지 않아 이후 페이지를 불러오지 못한다.
        // 요청 대상을 먼저 확인한다.
        guard let parentMessage = self.parentMessage else { return }
        guard self.nextLock.try() else {
            Log.info("Next message already loading")
            return
        }
        
        Log.info("[Request] Next message list from : \(self.lastUpdatedTimestamp)")
        
        self.isLoadingNext = true
        
        let params = (self.threadedMessageListParams.copy() as? ThreadedMessageListParams) ?? ThreadedMessageListParams()
        params.previousResultSize = 0
        if params.nextResultSize == 0 {
            params.nextResultSize = self.defaultFetchLimit
            params.includeReactions = SBUEmojiManager.isReactionEnabled(channel: channel)
            params.includeParentMessageInfo = true
        }
        
        parentMessage.getThreadedMessages(
            timestamp: self.lastUpdatedTimestamp,
            params: params,
            completionHandler: { [weak self] _, messages, error in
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
                
                    Log.info("[Next message Response] \(messages.count) messages")
                
                    self.hasMoreNext = messages.count >= params.nextResultSize
                
                    self.delegates.forEach {
                        $0.baseChannelViewModel(
                            self,
                            shouldUpdateScrollInMessageList: messages,
                            forContext: nil,
                            keepsScroll: true
                        )
                    }
                    self.updateLastUpdatedTimestamp(messages: messages)
                
                    self.upsertMessagesInList(messages: self.discardingStaleMessages(messages), needReload: true)
                    return false
                }, notifyError: { [weak self] in
                    guard let error = error else { return }
                    self?.notifyListError(error)
                })
            }
        )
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
        
        let params = (self.threadedMessageListParams.copy() as? ThreadedMessageListParams) ?? ThreadedMessageListParams()
        params.isInclusive = true
        params.includeReactions = SBUEmojiManager.isReactionEnabled(channel: channel)
        params.includeParentMessageInfo = true
        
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
            if params.previousResultSize == 0 { params.previousResultSize = self.defaultFetchLimit }
            if params.nextResultSize == 0 { params.nextResultSize = self.defaultFetchLimit }
        } else {
            // prev only
            if params.previousResultSize == 0 {
                params.previousResultSize = self.defaultFetchLimit
            }
            params.nextResultSize = 0
        }
        
        let startingTimestamp: Int64 = timestamp ?? .max
        Log.info("""
            Fetch from : \(startingTimestamp),
            limit: prev = \(params.previousResultSize),
            next = \(params.nextResultSize)
            """)
        self.isLoadingNext = true
        
        self.parentMessage?.getThreadedMessages(
            timestamp: startingTimestamp,
            params: params,
            completionHandler: { [weak self] _, messages, error in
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
        )
    }
    
    /// Handles response from initial loading request of messages (see `loadInitialMessages(startingPoint:showIndicator:initialMessages:)`).
    /// - Parameters:
    ///   - usedParam: `ThreadedMessageListParams` used in `loadInitialMessages`, or `nil` if it was called from custom message list.
    ///   - messages: Messages loaded.
    ///   - error: `SBError` from loading messages.
    private func handleInitialResponse(usedParam: ThreadedMessageListParams?,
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
        
        Log.info("""
            [Initial message response] First : \(String(describing: messages.first)),
            Last : \(String(describing: messages.last))
            """)

        self.updateLastUpdatedTimestamp(messages: messages)
        
        self.isInitialLoading = false
        self.upsertMessagesInList(messages: messages, needReload: true)
    }
    
    // MARK: - Message
    
    /// Sends a multiple files message.
    /// - Parameters:
    ///    - fileInfoList: A list of `UploadableFileInfo` that contains information about the files to be included in the multiple files message.
    /// - Note: This interface is beta. We do not gaurantee this interface to work properly yet.
    /// - Since: [NEXT_VERSION_MFM_THREAD]
    public func sendMultipleFilesMessage(
        fileInfoList: [UploadableFileInfo],
        parentMessageId: Int64
    ) {
        if let channel = self.channel as? GroupChannel {
            let param = MultipleFilesMessageCreateParams(uploadableFileInfoList: fileInfoList)
            param.parentMessageId = parentMessageId
            
            SBUGlobalCustomParams.multipleFilesMessageParamsSendBuilder?(param)
            
            let preSendMessage: MultipleFilesMessage?
            preSendMessage = channel.sendMultipleFilesMessage(
                params: param,
                fileUploadHandler: { requestId, index, _, error in
                    if let error = error {
                        Log.error("Multiple files message - failed to upload file at index [\(index)]. \(error.localizedDescription)")
                    } else {
                        Log.info("Multiple files message - file at index [\(index)] upload completed.")
                    }
                    
                    // Update the multipleFilesMessage collection view cell
                    // when the upload is complete.
                    self.updateMultipleFilesMessageCell(requestId: requestId, index: index)
                },
                completionHandler: { [weak self] multipleFilesMessage, error in
                    if let error = error {
                        Log.error(error.localizedDescription)
                    }
                    self?.sendMultipleFilesMessageCompletionHandler?(multipleFilesMessage, error)
                })
            
            // Save each file data to cache.
            if let preSendMessage = preSendMessage {
                for (index, fileInfo) in param.uploadableFileInfoList.enumerated() {
                    SBUCacheManager.Image.preSave(
                        multipleFilesMessage: preSendMessage,
                        uploadableFileInfo: fileInfo,
                        index: index,
                        isQuotedImage: false,
                        completionHandler: nil
                    )
                }
            }
            
            // Upsert pending message to fullMessageList.
            if let preSendMessage = preSendMessage, self.messageListParams.belongsTo(preSendMessage) {
              // Upsert pendingMessage.
              self.pendingMessageManager.upsertPendingMessage(
                  channelURL: channel.channelURL,
                  message: preSendMessage
              )
            } else {
                Log.info("A filtered file message has been sent.")
            }
          
            self.sortAllMessageList(needReload: true)
            let context = MessageContext(source: .eventMessageSent, sendingStatus: .succeeded)
            self.baseDelegates.forEach {
                $0.baseChannelViewModel(
                    self,
                    shouldUpdateScrollInMessageList: self.fullMessageList,
                    forContext: context,
                    keepsScroll: false
                )
            }
        }
    }
    
    /// - Note: This interface is beta. We do not gaurantee this interface to work properly yet.
    /// - Since: [NEXT_VERSION_MFM_THREAD]
    public func updateMultipleFilesMessageCell(requestId: String, index: Int) {
        // 파일 업로드 진행 콜백은 Chat 콜백 큐에서 온다. 알림을 받은 화면이 보이는 셀을 찾아 다시 그리므로 main에서 알린다.
        // main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            self.delegates.forEach {
                $0.messageThreadViewModel(
                    self,
                    didFinishUploadingFileAt: index,
                    multipleFilesMessageRequestId: requestId
                )
            }
        }
    }
    
    /// Sets up  completion handlers of send user message.
    open func setupSendUserMessageCompletionHandlers() {
        self.sendUserMessageCompletionHandler = { [weak self] userMessage, error in
            if let error = error {
                // 오류 알림은 고객이 받는 지점(errorHandler)이라 develop처럼 Chat 콜백 큐에서 먼저 보낸다.
                self?.baseDelegates.forEach {
                    $0.didReceiveError(error)
                }
                Log.error("[Failed] Send user message request: \(error.localizedDescription)")
                return
            }
            // Chat 콜백 큐를 바꾼 앱에서는 전송 결과가 백그라운드에서 온다. 대기 메시지 정리와 목록 반영은 main에서 처리한다.
            // main에서 불리면 지금처럼 바로 실행된다.
            Thread.executeOnMain { [weak self] in
                guard let self else { return }

                guard let userMessage = userMessage else { return }
            
                self.pendingMessageManager.removePendingMessage(
                    channelURL: userMessage.channelURL,
                    requestId: userMessage.requestId,
                    forMessageThread: self.isThreadMessageMode
                )
            
                Log.info("[Succeed] Send user message: \(userMessage.description)")
                self.upsertMessagesInList(messages: [userMessage], needReload: true)
            }
        }
    }
    
    /// Sets up  completion handlers of send file message.
    open func setupSendFileMessageCompletionHandlers() {
        self.sendFileMessageCompletionHandler = { [weak self] fileMessage, error in
            if let error = error {
                // 오류 알림은 고객이 받는 지점(errorHandler)이라 develop처럼 Chat 콜백 큐에서 먼저 보낸다.
                self?.baseDelegates.forEach {
                    $0.didReceiveError(error)
                }
                Log.error(
                    """
                    [Failed] Send file message request:
                    \(error.localizedDescription)
                    """
                )
                return
            }
            // Chat 콜백 큐를 바꾼 앱에서는 전송 결과가 백그라운드에서 온다. 대기 메시지 정리와 목록 반영은 main에서 처리한다.
            // main에서 불리면 지금처럼 바로 실행된다.
            Thread.executeOnMain { [weak self] in
                guard let self else { return }

                guard let fileMessage = fileMessage else { return }
            
                self.pendingMessageManager.removePendingMessage(
                    channelURL: fileMessage.channelURL,
                    requestId: fileMessage.requestId,
                    forMessageThread: self.isThreadMessageMode
                )
            
                Log.info("[Succeed] Send file message: \(fileMessage.description)")
            
                self.upsertMessagesInList(messages: [fileMessage], needReload: true)
            }
        }
    }
    
    override func handlePendingResendableMessage<Message: BaseMessage>(_ message: Message?,
                                                                       _ error: SBError?) {
        // Chat 콜백 큐를 바꾼 앱에서는 재전송 결과가 백그라운드에서 온다. 대기 메시지 정리와 목록 반영은 main에서 처리한다.
        // 오류 알림은 고객이 받는 지점(errorHandler)이라 develop처럼 대기 메시지 반영 뒤에 Chat 콜백 큐에서 보낸다.
        // main에서 불리면 지금처럼 바로 실행된다.
        self.executeOnMainThenNotifyErrorOnCallbackQueue({ [weak self] in
            guard let self else { return false }
            if error != nil {
                self.pendingMessageManager.upsertPendingMessage(
                    channelURL: message?.channelURL,
                    message: message,
                    forMessageThread: self.isThreadMessageMode
                )
            
                self.sortAllMessageList(needReload: true)
                return true
            
            } else {
                guard let message = message else { return false }
            
                self.pendingMessageManager.removePendingMessage(
                    channelURL: message.channelURL,
                    requestId: message.requestId,
                    forMessageThread: self.isThreadMessageMode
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
    
    // MARK: - List
    public override func sortAllMessageList(needReload: Bool, shouldUpdateFirstUnreadMessage: Bool = false, isEventMessageReceived: Bool = false) {
        self.messageList.sort { $0.createdAt < $1.createdAt }
        let initialLoad = self.isInitialLoading
        
        // 화면이 읽는 목록은 main에서 그때의 상태로 만들고 바로 내보낸다. 백그라운드에서 만든 목록을 나중에 넣으면
        // 그 사이 main이 내보낸 더 새 목록(전송 중 메시지 등)을 덮는다. Chat 콜백 큐가 main이면 지금 바로 돈다.
        Thread.executeOnMain { [weak self] in
            guard let self = self else { return }
            // Generate full list for draw
            let pendingMessages = self.pendingMessageManager
                .getPendingMessages(
                    channelURL: self.channel?.channelURL,
                    forMessageThread: self.isThreadMessageMode
                )
                .filter { $0.parentMessageId == self.parentMessageId }
            
            let newFullMessageList = self.messageList.sorted { $0.createdAt < $1.createdAt }
            + pendingMessages.sorted { $0.createdAt < $1.createdAt }
            self.fullMessageList = newFullMessageList
            
            self.baseDelegates.forEach {
                $0.shouldUpdateLoadingState(false)

                // Call deprecated method for backward compatibility.
                $0.baseChannelViewModel(
                    self,
                    didChangeMessageList: newFullMessageList,
                    needsToReload: needReload,
                    initialLoad: initialLoad
                )

                $0.baseChannelViewModel(
                    self,
                    didChangeMessageList: newFullMessageList,
                    needsToReload: needReload,
                    initialLoad: initialLoad,
                    isEventMessageReceived: isEventMessageReceived
                )
            }
        }
    }

    // MARK: - Last Updated timestamp
    private func updateLastUpdatedTimestamp(messages: [BaseMessage]) {
        Log.info("""
            hasNext : \(String(describing: self.hasNext)),
            first : \(String(describing: messages.first)),
            last : \(String(describing: messages.last))
            """)
        
        let currentTime = self.currentTimeMillis
        var newTimestamp: Int64 = 0
        
        if self.hasNext() {
            if let latestMessage = messages.last {
                newTimestamp = latestMessage.createdAt
            }
        }
        
        Log.info("""
            newTimestamp : \(newTimestamp),
            lastUpdatedTimestamp : \(self.lastUpdatedTimestamp),
            currentTime : \(currentTime)
            """)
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
        Log.info("""
            reset timestamp to : \(self.lastUpdatedTimestamp),
            startingPoint : \(String(describing: self.startingPoint)),
            currentTime : \(currentTime)
            """)
    }
    
    // MARK: - Changelog
    
    /// Loads SDK's changelog (updated + deleted) fully + new added messages (fully || once depending on `hasNext`)
    private func loadMessageChangeLogs() {
        guard self.initSucceeded else {
            self.loadInitialMessages(
                startingPoint: self.startingPoint,
                showIndicator: false,
                initialMessages: nil
            )
            return
        }
        
        /// Prevent loadNext being called if changelog is called
        guard self.nextLock.try() else { return }
        
        self.requestMessageChangeLogs()
    }
    
    /// nextLock을 쥔 상태에서 changelog 한 쪽을 요청한다.
    /// 응답이 has_more면 잠금을 쥔 채로 다음 쪽을 이어 요청하고, 마지막 쪽 처리가 끝나면 잠금을 푼다.
    private func requestMessageChangeLogs() {
        let changeLogsParams = MessageChangeLogsParams {
            $0.includeThreadInfo = true
            $0.replyType = .all
        }
        
        var completion: (([BaseMessage]?, [Int64]?, Bool, String?, SBError?) -> Void)!
        completion = { [weak self] updatedMessages, deletedMessageIds, hasMore, nextToken, error in
            // Chat 콜백 큐를 바꾼 앱에서는 changelog 응답이 백그라운드에서 온다. 스크롤 조회와 목록 반영은 main에서 처리한다.
            // 오류 알림은 고객이 받는 지점(errorHandler)이라 develop처럼 main 작업 뒤에 Chat 콜백 큐에서 보낸다.
            // main에서 불리면 지금처럼 바로 실행된다.
            self?.executeOnMainThenNotifyErrorOnCallbackQueue({ [weak self] in
                guard let self else { return false }

                let updatedMessages = updatedMessages?.filter { $0.parentMessageId == self.parentMessageId }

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
        
        let params = (self.threadedMessageListParams.copy() as? ThreadedMessageListParams) ?? ThreadedMessageListParams()
        params.previousResultSize = 0
        params.nextResultSize = self.changelogFetchLimit
        params.includeParentMessageInfo = true
        
        self.parentMessage?.getThreadedMessages(
            timestamp: self.lastUpdatedTimestamp,
            params: params,
            completionHandler: { [weak self] _, messages, error in
                // changelog 뒤 새 답글 응답도 Chat 콜백 큐로 온다. 스크롤 조회와 목록 반영은 main에서 처리한다.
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
        )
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
    }
    
    /// Handling added messages
    ///
    /// - Returns: Whether there's more messages to fetch or not.
    private func handleChangelogResponse(addedMessages: [BaseMessage]) -> Bool {
        let hasMore = addedMessages.count >= self.changelogFetchLimit
        
        self.delegates.forEach {
            $0.baseChannelViewModel(
                self,
                shouldUpdateScrollInMessageList: addedMessages,
                forContext: nil,
                keepsScroll: true
            )
        }
        self.upsertMessagesInList(messages: self.discardingStaleMessages(addedMessages), needReload: true)
        
        Log.info("Loaded added messages : \(addedMessages.count), hasNext : \(String(describing: self.hasNext))")
        
        return hasMore
    }
    
    // MARK: - Typing
    public func startTypingMessage() {
        guard let channel = self.channel as? GroupChannel else { return }
        
        Log.info("[Request] Start typing")
        channel.startTyping()
    }
    
    public func endTypingMessage() {
        guard let channel = self.channel as? GroupChannel else { return }
        
        Log.info("[Request] End typing")
        channel.endTyping()
    }
    
    // MARK: - Mention
    
    /// Loads mentionable member list.
    /// When the suggested list is received, it calls `groupChannelViewModel(_:didReceiveSuggestedMembers:)` delegate method.
    /// - Parameter filterText: The text that is used as filter while searching for the suggested mentions.
    public func loadSuggestedMentions(with filterText: String) {
        self.debouncer?.add { [weak self] in
            guard let self = self else { return }
            
            if let channel = self.channel as? GroupChannel {
                if channel.isSuper {
                    guard let config = SBUGlobals.userMentionConfig else {
                        Log.error("`SBUGlobals.userMentionConfig` is `nil`")
                        return
                    }
                    
                    guard SendbirdUI.config.groupChannel.channel.isMentionEnabled else {
                        Log.error("User mention features are disabled. See `SBUGlobals.isMentionEnabled` for more information")
                        return
                    }
                    
                    let params = MemberListQueryParams()
                    params.nicknameStartsWithFilter = filterText
                    
                    // +1 is buffer for when the current user is included in the search results
                    params.limit = UInt(config.clampedSuggestionLimit) + 1
                    self.query = channel.createMemberListQuery(params: params)
                    
                    self.query?.loadNextPage { [weak self] members, _ in
                        // super 그룹의 추천 응답은 Chat 콜백 큐에서 온다. 추천 목록 대입은 main에서 한다.
                        // 추천 알림은 고객이 override 하는 지점이라 develop처럼 Chat 콜백 큐에서 보낸다. 기본 화면은 받은 뒤 main에서 그린다.
                        let suggestedMembers = SBUUser.convertUsers(members)
                        Thread.executeOnMainThenNotifyOnCallbackQueue({ [weak self] in
                            guard let self = self else { return false }
                            self.suggestedMemberList = suggestedMembers
                            return true
                        }, notify: { [weak self] in
                            guard let self = self else { return }
                            self.delegates.forEach {
                                $0.messageThreadViewModel(
                                    self,
                                    didReceiveSuggestedMentions: suggestedMembers
                                )
                            }
                        })
                    }
                } else {
                    guard channel.members.count > 0 else {
                        self.suggestedMemberList = nil
                        self.delegates.forEach {
                            $0.messageThreadViewModel(self, didReceiveSuggestedMentions: nil)
                        }
                        return
                    }
                    
                    let sortedMembers = channel.members.sorted {
                        $0.nickname.lowercased() < $1.nickname.lowercased()
                    }
                    let matchedMembers = sortedMembers.filter {
                        return $0.nickname.lowercased().hasPrefix(filterText.lowercased())
                    }
                    let memberCount = matchedMembers.count
                    // +1 is buffer for when the current user is included in the search results
                    let limit = (SBUGlobals.userMentionConfig?.clampedSuggestionLimit ?? 0) + 1
                    let splitCount = min(memberCount, Int(limit))
                    
                    let resultMembers = Array(matchedMembers[0..<splitCount])
                    self.suggestedMemberList = SBUUser.convertUsers(resultMembers)
                    self.delegates.forEach {
                        $0.messageThreadViewModel(
                            self,
                            didReceiveSuggestedMentions: self.suggestedMemberList
                        )
                    }
                }
            }
        }
    }
    
    /// Cancels loading the suggested mentions.
    public func cancelLoadingSuggestedMentions() {
        self.debouncer?.cancel()
    }
    
    // MARK: - Common
    
    /// Checks if the response of loading message is valid.
    /// - Parameters:
    ///   - messages: Messages loaded.
    ///   - error: `SBError` from loading messages.
    /// - Returns: `true` if response is valid.
    /// 목록 응답 오류를 알린다. 고객이 받는 지점(errorHandler)이라 Chat 콜백 큐에서 부른다.
    private func notifyListError(_ error: SBError) {
        self.delegates.forEach {
            $0.didReceiveError(error, isBlocker: true)
        }
    }

    private func isValidResponse(messages: [BaseMessage]?, error: SBError?) -> Bool {
        if let error = error {
            Log.error("Couldn't retrieve thread list.: \(error)")
            self.isLoadingNext = false
            // 오류 알림(`notifyListError`)은 부른 쪽이 이 정리 뒤에 Chat 콜백 큐에서 보낸다.
            return false
        }
        
        guard messages != nil else {
            Log.warning("Response of retrieve thread list is nil")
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
        
        self.messageCache = nil
        self.deletedMessageIds.removeAll()
        self.resetMessageListParams()
        self.isScrollToInitialPositionFinish = false
    }
    
    private func resetMessageListParams() {
        self.threadedMessageListParams = self.customizedThreadedMessageListParams?.copy() as? ThreadedMessageListParams ?? ThreadedMessageListParams()
        
        if self.threadedMessageListParams.previousResultSize <= 0 {
            self.threadedMessageListParams.previousResultSize = self.defaultFetchLimit
        }
        if self.threadedMessageListParams.nextResultSize <= 0 {
            self.threadedMessageListParams.nextResultSize = self.defaultFetchLimit
        }
        
        self.threadedMessageListParams.includeReactions = SBUEmojiManager.isReactionEnabled(channel: channel)
        self.threadedMessageListParams.includeParentMessageInfo = SBUGlobals.reply.includesParentMessageInfo
        
        self.threadedMessageListParams.includeMetaArray = true
    }
}

// MARK: - ConnectionDelegate
extension SBUMessageThreadViewModel {
    open override func didSucceedReconnection() {
        super.didSucceedReconnection()
        
        self.refreshChannel()
        if let parentMessageId = self.parentMessageId, let channelURL = channelURL {
            self.loadParentMessage(
                parentMessageId: parentMessageId,
                channelURL: channelURL
            ) { [weak self] parentMessage, error in
                guard error == nil, let parentMessage = parentMessage else {
                    return
                }
                
                // 부모 메시지 응답은 Chat 콜백 큐(백그라운드일 수 있음)에서 온다. 화면에 넘기고 changelog를 부르는 일은 main에서 한다.
                // main에서 불리면 지금처럼 바로 실행된다.
                Thread.executeOnMain { [weak self] in
                    self?.parentMessage = parentMessage
                    if let self = self {
                        self.delegates.forEach {
                            $0.messageThreadViewModel(self, didLoadParentMessage: parentMessage)
                        }
                    }

                    self?.loadMessageChangeLogs()
                }
            }
        }
    }
    
    /// This function is called when reconnection fails.
    /// It is currently empty and can be overridden in subclasses to provide custom behavior.
    open override func didFailReconnection() { }
}

// MARK: - GroupChannelDelegate (parent message, threaded message)
extension SBUMessageThreadViewModel: GroupChannelDelegate {
    // Received message
    open override func channel(_ channel: BaseChannel, didReceive message: BaseMessage) {
        // Chat 콜백 큐를 바꾼 앱에서는 이 콜백이 백그라운드에서 온다. 스크롤 위치 읽기, 새 메시지 안내와 목록 갱신은 main에서 한다.
        // main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain {
            guard self.channel?.channelURL == channel.channelURL else { return }
            guard self.parentMessageId == message.parentMessageId else { return }
        
            super.channel(channel, didReceive: message)
        
            self.updateParentMessage()
        
            let isScrollNearBottom = self.dataSource?.baseChannelViewModel(
                self,
                isScrollNearBottomInChannel: self.channel
            ) ?? true
        
            if self.hasNext() == true || isScrollNearBottom == false {
                guard message is UserMessage || message is FileMessage else { return }
            
                if let channel = self.channel {
                    self.delegates.forEach {
                        $0.baseChannelViewModel(
                            self,
                            didReceiveNewMessage: message,
                            forChannel: channel
                        )
                    }
                }
            }
        
            if self.hasNext() == false {
                self.delegates.forEach {
                    $0.baseChannelViewModel(
                        self,
                        shouldUpdateScrollInMessageList: [message],
                        forContext: nil,
                        keepsScroll: !isScrollNearBottom
                    )
                }
            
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

            if message.messageId == self.parentMessageId {
                Log.info("Did update message: \(message)")
                // 수정된 부모를 보관한다. 보관하지 않으면 뒤이은 updateParentMessage()가 수정 전 부모를 다시 화면에 올린다.
                self.parentMessage = message
                self.delegates.forEach {
                    $0.messageThreadViewModel(self, didUpdateParentMessage: message)
                }

            } else if self.parentMessageId == message.parentMessageId {
                Log.info("Did update message: \(message)")
                self.upsertMessagesInList(messages: [message], needReload: true)
            }
        }
    }
    
    open override func channel(_ channel: BaseChannel,
                               didUpdateThreadInfo threadInfoUpdateEvent: ThreadInfoUpdateEvent) {
        // Chat 콜백 큐를 바꾼 앱에서는 이 콜백이 백그라운드에서 온다. 받은 화면이 입력창과 부모 정보를 바꾸므로 main에서 처리하고,
        // 전송 결과, 메시지 수신과 같은 순서로 반영한다. main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            if self.parentMessage?.messageId == threadInfoUpdateEvent.targetMessageId {
                self.parentMessage?.apply(threadInfoUpdateEvent)
                if let parentMessage = self.parentMessage {
                    self.delegates.forEach {
                        $0.messageThreadViewModel(self, didUpdateParentMessage: parentMessage)
                    }
                }
            }
        }
    }
    
    open override func channel(_ channel: BaseChannel, updatedReaction reactionEvent: ReactionEvent) {
        // Chat 콜백 큐를 바꾼 앱에서는 이 콜백이 백그라운드에서 온다. 받은 화면이 입력창과 부모 정보를 바꾸므로 main에서 처리하고,
        // 전송 결과, 메시지 수신과 같은 순서로 반영한다. main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            guard self.channel?.channelURL == channel.channelURL else { return }

            let message = self.fullMessageList.first { $0.messageId == reactionEvent.messageId }

            if reactionEvent.messageId == self.parentMessageId {
                // Parent message
                Log.info("Did update message: \(String(describing: self.parentMessage))")
                if let parentMessage = self.parentMessage {
                    if reactionEvent.messageId == parentMessage.messageId {
                        parentMessage.apply(reactionEvent)
                    }
                    self.baseDelegates.forEach {
                        $0.baseChannelViewModel(
                            self,
                            didUpdateReaction: reactionEvent,
                            forMessage: parentMessage
                        )
                    }
                }

            } else if self.parentMessageId == message?.parentMessageId {
                guard let message = message else { return }
                // threaded message
                Log.info("Did update message: \(message.parentMessageId)")
                if reactionEvent.messageId == message.messageId {
                    message.apply(reactionEvent)
                }

                self.upsertMessagesInList(messages: [message], needReload: true)
            }
        }
    }
    
    // Deleted message
    open override func channel(_ channel: BaseChannel, messageWasDeleted messageId: Int64) {
        // Chat 콜백 큐를 바꾼 앱에서는 이 콜백이 백그라운드에서 온다. 전송 결과, 메시지 수신처럼 main에서 도착 순서대로 처리한다
        // (전송 성공 뒤 수정이나 삭제가 이어 와도 목록 변경 순서가 뒤집히지 않게). main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            guard self.channel?.channelURL == channel.channelURL else { return }
            if messageId == self.parentMessageId {
                self.delegates.forEach {
                    $0.messageThreadViewModelShouldDismissMessageThread(self)
                }
            } else {
                Log.info("Message was deleted: \(messageId)")
                self.deletedMessageIds.insert(messageId)

                for message in self.messageList where message.messageId == messageId {
                    self.delegates.forEach {
                        $0.baseChannelViewModel(self, deletedMessages: [message])
                    }
                }

                self.deleteMessagesInList(messageIds: [messageId], needReload: true)
            }
        }
    }
    
    // MARK: Channel related
    open override func channelWasChanged(_ channel: BaseChannel) {
        guard self.channel?.channelURL == channel.channelURL else { return }
        guard let channel = channel as? GroupChannel else { return }
        self.channel = channel
        
        Log.info("Channel was changed, ChannelURL:\(channel.channelURL)")
        
        let context = MessageContext(source: .eventChannelChanged, sendingStatus: .succeeded)
        self.delegates.forEach {
            $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context)
        }
    }
    
    open override func channelWasFrozen(_ channel: BaseChannel) {
        guard self.channel?.channelURL == channel.channelURL else { return }
        guard let channel = channel as? GroupChannel else { return }
        Log.info("Channel was frozen, ChannelURL:\(channel.channelURL)")
        
        let context = MessageContext(source: .eventChannelFrozen, sendingStatus: .succeeded)
        self.delegates.forEach {
            $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context)
        }
    }
    
    open override func channelWasUnfrozen(_ channel: BaseChannel) {
        guard self.channel?.channelURL == channel.channelURL else { return }
        guard let channel = channel as? GroupChannel else { return }
        Log.info("Channel was unfrozen, ChannelURL:\(channel.channelURL)")
        
        let context = MessageContext(source: .eventChannelUnfrozen, sendingStatus: .succeeded)
        self.delegates.forEach {
            $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context)
        }
    }
    
    open override func channel(_ channel: BaseChannel, userWasMuted user: RestrictedUser) {
        guard self.channel?.channelURL == channel.channelURL else { return }
        
        if user.userId == SBUGlobals.currentUser?.userId {
            Log.info("You are muted.")
            let context = MessageContext(source: .eventUserMuted, sendingStatus: .succeeded)
            self.delegates.forEach {
                $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context)
            }
        }
    }
    
    open override func channel(_ channel: BaseChannel, userWasUnmuted user: User) {
        guard self.channel?.channelURL == channel.channelURL else { return }
        
        if user.userId == SBUGlobals.currentUser?.userId {
            Log.info("You are unmuted.")
            let context = MessageContext(source: .eventUserUnmuted, sendingStatus: .succeeded)
            self.delegates.forEach {
                $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context)
            }
        }
    }
    
    open override func channelDidUpdateOperators(_ channel: BaseChannel) {
        guard self.channel?.channelURL == channel.channelURL else { return }
        
        let context = MessageContext(source: .eventOperatorUpdated, sendingStatus: .succeeded)
        self.delegates.forEach {
            $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context)
        }
    }
    
    open override func channel(_ channel: BaseChannel, userWasBanned user: RestrictedUser) {
        guard self.channel?.channelURL == channel.channelURL else { return }
        
        if user.userId == SBUGlobals.currentUser?.userId {
            Log.info("You are banned.")
            self.delegates.forEach {
                $0.baseChannelViewModel(self, shouldDismissForChannel: channel)
            }
        } else {
            let context = MessageContext(source: .eventUserBanned, sendingStatus: .succeeded)
            self.delegates.forEach {
                $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context)
            }
        }
    }
    
    open func channel(_ channel: GroupChannel, userDidJoin user: User) {
        guard self.channel?.channelURL == channel.channelURL else { return }
        
        let context =  MessageContext(source: .eventUserJoined, sendingStatus: .succeeded)
        self.delegates.forEach {
            $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context)
        }
    }
    
    open func channel(_ channel: GroupChannel, userDidLeave user: User) {
        guard self.channel?.channelURL == channel.channelURL else { return }
        
        if user.userId == SBUGlobals.currentUser?.userId {
            self.delegates.forEach {
                $0.baseChannelViewModel(self, shouldDismissForChannel: channel)
            }
        } else {
            let context =  MessageContext(source: .eventUserLeft, sendingStatus: .succeeded)
            self.delegates.forEach {
                $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context)
            }
        }
    }
    
    open override func channelWasDeleted(_ channelURL: String, channelType: ChannelType) {
        guard self.channel?.channelURL == channelURL else { return }
        
        let context = MessageContext(source: .eventChannelDeleted, sendingStatus: .succeeded)
        self.delegates.forEach {
            $0.baseChannelViewModel(self, didChangeChannel: nil, withContext: context)
        }
    }
}

// MARK: - MessageCollectionDelegate
extension SBUMessageThreadViewModel: MessageCollectionDelegate {
    open func messageCollection(_ collection: MessageCollection,
                                context: MessageContext,
                                channel: GroupChannel,
                                addedMessages messages: [BaseMessage]) {
        // Chat 콜백 큐를 바꾼 앱에서는 collection 콜백이 백그라운드에서 온다. collection 콜백은 모두 main에서 도착 순서대로 처리한다
        // (수정 뒤 삭제처럼 이어 온 콜백의 목록 변경 순서가 뒤집히지 않게). main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            // -> pending, -> receive new message
            Log.info("messageCollection addedMessages : \(messages.count)")
        
            for addedMessage in messages {
                if addedMessage.sendingStatus == .succeeded
                    || addedMessage.messageId == self.parentMessageId { continue }
            
                self.pendingMessageManager.upsertPendingMessage(
                    channelURL: addedMessage.channelURL,
                    message: addedMessage,
                    forMessageThread: self.isThreadMessageMode
                )
            }
        
            self.delegates.forEach {
                $0.baseChannelViewModel(
                    self,
                    shouldUpdateScrollInMessageList: messages,
                    forContext: context,
                    keepsScroll: true
                )
            }
        
            self.sortAllMessageList(
                needReload: true,
                isEventMessageReceived: context.source == .eventMessageReceived
            )
        
            // Parent message
            self.updateParentMessage()
        }
    }
    
    open func messageCollection(_ collection: MessageCollection,
                                context: MessageContext,
                                channel: GroupChannel,
                                updatedMessages messages: [BaseMessage]) {
        // Chat 콜백 큐를 바꾼 앱에서는 collection 콜백이 백그라운드에서 온다. collection 콜백은 모두 main에서 도착 순서대로 처리한다
        // (수정 뒤 삭제처럼 이어 온 콜백의 목록 변경 순서가 뒤집히지 않게). main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            Log.info("messageCollection updatedMessages : \(messages.count)")
            // 업로드가 취소된 답글은 보내는 중 상태로 온다. 그대로 넣으면 「전송 중」으로 남으므로 대기 메시지에서 뺀다.
            if context.source == .localMessageCanceled {
                self.deleteResendableMessages(requestIds: messages.map(\.requestId), needReload: true)
                return
            }
        
            let parentMessages = messages.filter { $0.messageId == self.parentMessageId }
            if let parentMessage = parentMessages.first {
                self.delegates.forEach {
                    $0.messageThreadViewModel(self, didUpdateParentMessage: parentMessage)
                }
            }
        
            // Edge case - Updates Thread message when resend finished
            let threadMessages = messages.filter { $0.parentMessageId == self.parentMessageId }
            if threadMessages.isEmpty { return }
            self.upsertMessagesInList(messages: threadMessages, needReload: true)
        }
    }
    
    open func messageCollection(_ collection: MessageCollection,
                                context: MessageContext,
                                channel: GroupChannel,
                                deletedMessages messages: [BaseMessage]) {
        // Chat 콜백 큐를 바꾼 앱에서는 collection 콜백이 백그라운드에서 온다. collection 콜백은 모두 main에서 도착 순서대로 처리한다
        // (수정 뒤 삭제처럼 이어 온 콜백의 목록 변경 순서가 뒤집히지 않게). main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            Log.info("messageCollection deletedMessages : \(messages.count)")
        
            let parentMessages = messages.filter { $0.messageId == self.parentMessageId }
            if let parentMessage = parentMessages.first {
                self.delegates.forEach {
                    $0.messageThreadViewModel(self, didUpdateParentMessage: parentMessage)
                }
            }
        
            self.loadMessageChangeLogs()
        }
    }
    
    open func messageCollection(_ collection: MessageCollection,
                                context: MessageContext,
                                updatedChannel channel: GroupChannel) {
        Log.info("messageCollection changedChannel")
    }
    
    open func messageCollection(_ collection: MessageCollection,
                                context: MessageContext,
                                deletedChannel channelURL: String) {
        Log.info("messageCollection deletedChannel")
    }
}
