//
//  SBUGroupChannelViewModel.swift
//  SendbirdUIKit
//
//  Created by Hoon Sung on 2021/02/15.
//  Copyright © 2021 Sendbird, Inc. All rights reserved.
//

import Foundation
import SendbirdChatSDK
import simd

public protocol SBUGroupChannelViewModelDataSource: SBUBaseChannelViewModelDataSource {
    /// Asks to data source to return the array of index path that represents starting point of channel.
    /// - Parameters:
    ///    - viewModel: `SBUGroupChannelViewModel` object.
    ///    - channel: `GroupChannel` object from `viewModel`
    /// - Returns: The array of `IndexPath` object representing starting point.
    func groupChannelViewModel(
        _ viewModel: SBUGroupChannelViewModel,
        startingPointIndexPathsForChannel channel: GroupChannel?
    ) -> [IndexPath]?
}

public protocol SBUGroupChannelViewModelDelegate: SBUBaseChannelViewModelDelegate {
    /// Called when the channel has received mentional member list. Please refer to `loadSuggestedMentions(with:)` in `SBUGroupChannelViewModel`.
    /// - Parameters:
    ///   - viewModel: `SBUGroupChannelViewModel` object.
    ///   - members: Mentional members
    func groupChannelViewModel(
        _ viewModel: SBUGroupChannelViewModel,
        didReceiveSuggestedMentions members: [SBUUser]?
    )
    
    func groupChannelViewModel(
        _ viewModel: SBUGroupChannelViewModel,
        didFinishUploadingFileAt index: Int,
        multipleFilesMessageRequestId requestId: String
    )
    
    /// Called when a message verified as a stream message is updated.
    /// - Parameters:
    ///   - viewModel: SBUGroupChannelViewModel` object.
    ///   - message: stream message
    ///   - channel: `GroupChannel` object from `viewModel`
    /// - Since: 3.20.0
    func groupChannelViewModel(
        _ viewModel: SBUGroupChannelViewModel,
        didReceiveStreamMessage message: BaseMessage,
        forChannel channel: GroupChannel
    )
    
    /// Called when the first unread message is updated.
    /// - Parameters:
    ///   - viewModel: `SBUGroupChannelViewModel` object.
    ///   - message: The new first unread message.
    /// - Since: 3.32.0
    func groupChannelViewModel(
        _ viewModel: SBUGroupChannelViewModel,
        didUpdateFirstUnreadMessage message: BaseMessage?
    )
    
    /// Checks whether to show or hide unreadMessageInfoView.
    /// - Since: 3.32.0
    func groupChannelViewModel(
        _ viewModel: SBUGroupChannelViewModel,
        updateUnreadMessageInfoViewVisibility firstUnreadMessage: BaseMessage?
    )
}

extension SBUGroupChannelViewModelDelegate {
    /// Default implementation
    public func groupChannelViewModel(
        _ viewModel: SBUGroupChannelViewModel,
        didUpdateFirstUnreadMessage message: BaseMessage?
    ) { }
    
    /// Default implementation
    public func groupChannelViewModel(
        _ viewModel: SBUGroupChannelViewModel,
        updateUnreadMessageInfoViewVisibility firstUnreadMessage: BaseMessage?
    ) { }
}

open class SBUGroupChannelViewModel: SBUBaseChannelViewModel {
    // MARK: - Logic properties (Public)
    public weak var delegate: SBUGroupChannelViewModelDelegate? {
        get { self.baseDelegate as? SBUGroupChannelViewModelDelegate }
        set { self.baseDelegate = newValue }
    }
    
    public weak var dataSource: SBUGroupChannelViewModelDataSource? {
        get { self.baseDataSource as? SBUGroupChannelViewModelDataSource }
        set { self.baseDataSource = newValue }
    }
    
    /// A list of messages that newly arrived while the scroll is not near bottom.
    /// Older messages come first in the list.
    /// - Since: 3.32.0
    public internal(set) var newMessagesList: [BaseMessage] = []
    
    // MARK: SwiftUI (Internal)
    var delegates: WeakDelegateStorage<SBUGroupChannelViewModelDelegate> {
        let computedDelegates = WeakDelegateStorage<SBUGroupChannelViewModelDelegate>()
        self.baseDelegates.allKeyValuePairs().forEach { key, value in
            if let delegate = value as? SBUGroupChannelViewModelDelegate {
                computedDelegates.addDelegate(delegate, type: key)
            }
        }
        return computedDelegates
    }

    // swiftlint:disable identifier_name
    /// A completion handler that is called after sending a multiple files message is completed.
    /// - Since: 3.10.0
    public var sendMultipleFilesMessageCompletionHandler: SendbirdChatSDK.MultipleFilesMessageHandler?
    // swiftlint:enable identifier_name

    // MARK: - Logic properties (private)
    var messageCollection: MessageCollection?
    var debouncer: SBUDebouncer?
    var suggestedMemberList: [SBUUser]?
    var query: MemberListQuery?

    /// (GroupChannel only) If this option is `true`, when a list is received through the local cache during initialization, it is displayed first.
    /// - Since: 3.3.5
    var displaysLocalCachedListFirst: Bool = false
    
    /// Variable to cache the latest stream message ( reset to nil after use)
    /// - Since: 3.26.0
    weak var lastestStreamingMessage: BaseMessage?
    
    /// Computed property to get the most latest succeeded message based on the parameter settings in the message collection.
    /// - Since: 3.26.0
    var latestSucceededMessage: BaseMessage? {
        self.messageListParams.reverse ? self.messageCollection?.succeededMessages.first : self.messageCollection?.succeededMessages.last
    }
    
    /// Data fields for templates to cache load states
    /// - Since: 3.29.0
    var templateLoadCache: [String: SBUMessageTemplate.TemplateCacheState] { // template-key : load-state
        // 캐시 초기화로 메모리에서 사라진 템플릿은 성공으로 보지 않는다. 셀이 다시 받게 된다.
        get { self.storedTemplateLoadCache.removingSuccessMissingFromMemory(type: .message) }
        set { self.storedTemplateLoadCache = newValue }
    }
    private var storedTemplateLoadCache: [String: SBUMessageTemplate.TemplateCacheState] = [:]
    
    // MARK: - LifeCycle
    required public init(
        channel: BaseChannel? = nil,
        channelURL: String? = nil,
        messageListParams: MessageListParams? = nil,
        startingPoint: Int64? = .max,
        delegate: SBUGroupChannelViewModelDelegate? = nil,
        dataSource: SBUGroupChannelViewModelDataSource? = nil,
        displaysLocalCachedListFirst: Bool = false
    ) {
        super.init()
        self.commonDelegate = delegate
    
        self.delegate = delegate
        self.dataSource = dataSource
        
        self.baseDelegates.addDelegate(self.delegate, type: .uikit)
        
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
        
        guard let channelURL = self.channelURL else { return }
        self.initializeAndLoad(
            channelURL: channelURL,
            messageListParams: messageListParams,
            startingPoint: startingPoint,
            displaysLocalCachedListFirst: displaysLocalCachedListFirst
        )
    }
    
    func initializeAndLoad(
        channelURL: String,
        messageListParams: MessageListParams? = nil,
        startingPoint: Int64? = nil,
        displaysLocalCachedListFirst: Bool? = nil
    ) {
        if let messageListParams { self.customizedMessageListParams = messageListParams }
        if let startingPoint { self.startingPoint = startingPoint }
        if let displaysLocalCachedListFirst { self.displaysLocalCachedListFirst = displaysLocalCachedListFirst }
        
        self.loadChannel(
            channelURL: channelURL,
            messageListParams: self.customizedMessageListParams
        )
    }
    
    deinit {
        self.messageCollection?.dispose()
        
        SendbirdChat.removeChannelDelegate(
            forIdentifier: "\(SBUConstant.groupChannelDelegateIdentifier).\(self.description)"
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
        let showIndicator = SBUGlobals.loadingIndicator.groupChannel.cachedMessages
        self.delegate?.shouldUpdateLoadingState(showIndicator)
        
        SendbirdUI.connectIfNeeded { [weak self] _, error in
            if let error = error {
                guard let self = self else {
                    completionHandler?(nil, error)
                    return
                }
                // 겹친 로드의 다른 응답 처리 중이면 그 처리가 끝난 뒤에 알린다(develop의 응답 순서).
                self.handleChannelLoadResponseInOrder { [self] done in
                    self.delegates.forEach {
                        $0.didReceiveError(error, isBlocker: true)
                    }
                    completionHandler?(nil, error)
                    done()
                }
                return
            }
            
            Log.info("[Request] Load channel: \(String(channelURL))")
            GroupChannel.getChannel(url: channelURL) { [weak self] channel, error in
                guard let self = self else {
                    completionHandler?(nil, error)
                    return
                }
                
                // 같은 VM에 로드가 겹치면 앞 응답의 처리(channel 대입, 채널 변경 알림, completion, 첫 목록 시작)가
                // 다 끝난 뒤에 이 응답을 처리한다.
                self.handleChannelLoadResponseInOrder { [self] done in
                    guard self.canProceed(with: channel, error: error) else {
                        completionHandler?(nil, error)
                        done()
                        return
                    }
                    
                    // Chat 콜백 큐를 바꾼 앱에서는 이 응답이 백그라운드에서 온다. channel 대입, 새로 고침 시작,
                    // 첫 목록 시작(목록 비우기와 collection 생성)은 main에서 한다.
                    // 연결이 닫혀 있을 때의 채널 변경 알림과 공개 completion은 develop처럼 Chat 콜백 큐에서 보내고, 그 뒤에 첫 목록을 시작한다.
                    let startInitialLoad = { [weak self] in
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
                    }
                    // main에 넘기는 동안 self를 잡아 둔다. 그 사이 화면이 닫혀도 공개 completion은 develop처럼 불린다.
                    self.executeOnMainThenNotifyErrorOnCallbackQueue({
                        self.channel = channel
                        self.channelURL = channel?.channelURL
                        // 채널 전체(description)를 문자열로 만들지 않고 URL만 남긴다.
                        Log.info("[Succeed] Load channel request: \(self.channel?.channelURL ?? "")")
                        
                        // background refresh to check if user is banned or not.
                        self.refreshChannel()
                        
                        // for updating channel information when the connection state is closed at the time of initial load.
                        guard SendbirdChat.getConnectState() == .closed else {
                            startInitialLoad()
                            return false
                        }
                        return true
                    }, notifyError: {
                        let context = MessageContext(source: .eventChannelChanged, sendingStatus: .succeeded)
                        self.delegates.forEach {
                            $0.baseChannelViewModel(
                                self,
                                didChangeChannel: channel,
                                withContext: context
                            )
                        }
                        completionHandler?(channel, nil)
                        startInitialLoad()
                    })
                }
            }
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
                
                let context = MessageContext(source: .eventChannelChanged, sendingStatus: .succeeded)
                self.delegates.forEach {
                    $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context)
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
                if SendbirdChat.isLocalCachingEnabled &&
                    error.code == ChatError.networkError.rawValue &&
                    channel != nil {
                    return true
                } else {
                    self.delegates.forEach {
                        $0.didReceiveError(error, isBlocker: true)
                    }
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
    
    private func belongsToChannel(error: SBError) -> Bool {
        return error.code != ChatError.nonAuthorized.rawValue
    }
    
    // MARK: - Message
    /// Sends a multiple files message.
    /// - Parameters:
    ///    - fileInfoList: A list of `UploadableFileInfo` that contains information about the files to be included in the multiple files message.
    /// - Since: 3.10.0
    open func sendMultipleFilesMessage(fileInfoList: [UploadableFileInfo]) {
        if let channel = self.channel as? GroupChannel {
            let param = MultipleFilesMessageCreateParams(uploadableFileInfoList: fileInfoList)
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
    
    /// Updates a multiple files message cell of the given index of a multiple files message.
    /// - Parameters:
    ///    - requestId: the requestId of the multiple files message.
    ///    - index: the index of the cell of a multiple files message to update.
    /// - Since: 3.10.0
    open func updateMultipleFilesMessageCell(requestId: String, index: Int) {
        // 파일 업로드 진행 콜백은 Chat 콜백 큐에서 온다. 알림을 받은 화면이 보이는 셀을 찾아 다시 그리므로 main에서 알린다.
        // main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            self.delegates.forEach {
                $0.groupChannelViewModel(
                    self,
                    didFinishUploadingFileAt: index,
                    multipleFilesMessageRequestId: requestId
                )
            }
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
        self.reset()
        self.createCollectionIfNeeded(startingPoint: startingPoint ?? .max)
        self.clearMessageList()
        
        if self.hasNext() {
            // Hold on to most recent messages in cache for smooth scrolling.
            setupCache()
        }
        
        self.delegates.forEach {
            $0.shouldUpdateLoadingState(showIndicator)
        }
        
        // 결과가 올 때 이 컬렉션이 이미 바뀌었으면 이전 요청의 늦은 결과이므로 버린다.
        let collection = self.messageCollection
        collection?.startCollection(
            initPolicy: initPolicy,
            cacheResultHandler: { [weak self] cacheResult, error in
                // 오류 알림은 고객이 받는 지점(errorHandler)이라 develop처럼 Chat 콜백 큐에서 먼저 보낸다.
                // dispose한 이전 컬렉션의 대기 요청은 collectionDisposed로 끝난다. 이미 새 컬렉션으로 바뀐 뒤라 앱에 알리지 않는다.
                if let error = error, error.code != ChatError.collectionDisposed.rawValue {
                    self?.delegates.forEach {
                        $0.didReceiveError(error, isBlocker: false)
                    }
                }
                // Chat 콜백 큐를 바꾼 앱에서는 이 응답이 백그라운드에서 온다. 첫 목록 반영은 main에서 처리한다.
                // main에서 불리면 지금처럼 바로 실행된다.
                Thread.executeOnMain { [weak self] in
                    guard let self else { return }
                    guard self.messageCollection === collection else { return }
                
                    defer { self.displaysLocalCachedListFirst = false }
                
                    guard error == nil else { return }
                
                    // prevent empty view showing
                    if cacheResult == nil || cacheResult?.isEmpty == true { return }
                
                    self.isInitialLoading = true
                
                    self.upsertMessagesInList(
                        messages: cacheResult,
                        needReload: self.displaysLocalCachedListFirst,
                        shouldUpdateFirstUnreadMessage: true
                    )
                }
            },
            apiResultHandler: { [weak self] apiResult, error in
                // Chat 콜백 큐를 바꾼 앱에서는 이 응답이 백그라운드에서 온다. 첫 목록 반영은 main에서 처리한다.
                // 오류 알림은 develop처럼 대기 메시지와 로딩 상태 정리 뒤에 Chat 콜백 큐에서 보낸다. main에서 불리면 지금처럼 바로 실행된다.
                self?.executeOnMainThenNotifyErrorOnCallbackQueue({ [weak self] in
                    guard let self else { return false }
                    guard self.messageCollection === collection else { return false }

                    self.loadInitialPendingMessages()

                    if error != nil {
                        self.delegates.forEach {
                            $0.shouldUpdateLoadingState(false)
                        }
                
                        // ignore error if using local caching
                        if !SendbirdChat.isLocalCachingEnabled {
                            return true
                        }
                        self.isInitialLoading = false
                        self.upsertMessagesInList(messages: nil, needReload: true)
                        return false
                    }

                    if self.initPolicy == .cacheAndReplaceByApi {
                        self.clearMessageList()
                    }

                    self.isInitialLoading = false
                    self.upsertMessagesInList(
                        messages: apiResult,
                        needReload: true,
                        shouldUpdateFirstUnreadMessage: true
                    )
                    return false
                }, notifyError: { [weak self] in
                    guard let error = error else { return }
                    self?.delegates.forEach {
                        $0.didReceiveError(error, isBlocker: false)
                    }
                })
            })
    }
    
    func loadInitialPendingMessages() {
        let pendingMessages = self.messageCollection?.pendingMessages ?? []
        let failedMessages = self.messageCollection?.failedMessages ?? []
        let cachedTempMessages = pendingMessages + failedMessages
        for message in cachedTempMessages {
            if message.channelURL != self.channelURL { continue }
            if message.parentMessageId > 0 { continue }
            self.pendingMessageManager.upsertPendingMessage(
                channelURL: self.channel?.channelURL,
                message: message,
                forMessageThread: self.isThreadMessageMode
            )
            if let fileMessage = message as? FileMessage,
               let fileMessageParams = fileMessage.messageParams as? FileMessageCreateParams {
                self.pendingMessageManager.addFileInfo(requestId: fileMessage.requestId, params: fileMessageParams)
            }
        }
    }
    
    public override func loadPrevMessages() {
        guard let messageCollection = self.messageCollection else { return }
        guard self.prevLock.try() else {
            Log.info("Prev message already loading")
            return
        }
        
        Log.info("[Request] Prev message list")
        
        messageCollection.loadPrevious { [weak self] messages, error in
            // 오류 알림은 고객이 받는 지점(errorHandler)이라 develop처럼 Chat 콜백 큐에서 먼저 보낸다.
            // dispose한 이전 컬렉션의 대기 요청은 collectionDisposed로 끝난다. 이미 새 컬렉션으로 바뀐 뒤라 앱에 알리지 않는다.
            if let error = error, error.code != ChatError.collectionDisposed.rawValue {
                self?.delegates.forEach {
                    $0.didReceiveError(error, isBlocker: false)
                }
            }
            // Chat 콜백 큐를 바꾼 앱에서는 페이지 응답이 백그라운드에서 온다. 스크롤 조회와 목록 반영은 main에서 처리한다.
            // main에서 불리면 지금처럼 바로 실행된다.
            Thread.executeOnMain { [weak self] in
                guard let self else { return }
                defer {
                    self.prevLock.unlock()
                }

                guard self.messageCollection === messageCollection else { return }
                guard error == nil else { return }

                guard let messages = messages,
                      !messages.isEmpty else { return }
                Log.info("[Prev message response] \(messages.count) messages")

                self.delegates.forEach {
                    $0.baseChannelViewModel(
                        self,
                        shouldUpdateScrollInMessageList: messages,
                        forContext: nil,
                        keepsScroll: false
                    )
                }
                self.upsertMessagesInList(
                    messages: messages,
                    needReload: true,
                    shouldUpdateFirstUnreadMessage: true
                )
            }
        }
    }
    
    /// Loads next messages from `lastUpdatedTimestamp`.
    public override func loadNextMessages() {
        // 잠금을 쥔 뒤에 collection이 없어 돌아가면 잠금이 풀리지 않아 다음 페이지를 다시 불러오지 못한다.
        // loadPrevMessages처럼 collection을 먼저 확인한다.
        guard let messageCollection = self.messageCollection else { return }
        guard self.nextLock.try() else {
            Log.info("Next message already loading")
            return
        }

        self.isLoadingNext = true
        
        messageCollection.loadNext { [weak self] messages, error in
            // 오류 알림은 고객이 받는 지점(errorHandler)이라 develop처럼 Chat 콜백 큐에서 먼저 보낸다.
            // dispose한 이전 컬렉션의 대기 요청은 collectionDisposed로 끝난다. 이미 새 컬렉션으로 바뀐 뒤라 앱에 알리지 않는다.
            if let error = error, error.code != ChatError.collectionDisposed.rawValue {
                self?.delegates.forEach {
                    $0.didReceiveError(error, isBlocker: false)
                }
            }
            // Chat 콜백 큐를 바꾼 앱에서는 페이지 응답이 백그라운드에서 온다. 스크롤 조회와 목록 반영은 main에서 처리한다.
            // main에서 불리면 지금처럼 바로 실행된다.
            Thread.executeOnMain { [weak self] in
                guard let self else { return }
                defer {
                    self.nextLock.unlock()
                    self.isLoadingNext = false
                }

                guard self.messageCollection === messageCollection else { return }
                guard error == nil else { return }
                guard let messages = messages else { return }

                Log.info("[Next message Response] \(messages.count) messages")

                self.delegates.forEach {
                    $0.baseChannelViewModel(
                        self,
                        shouldUpdateScrollInMessageList: messages,
                        forContext: nil,
                        keepsScroll: true
                    )
                }
                self.upsertMessagesInList(
                    messages: messages,
                    needReload: true,
                    shouldUpdateFirstUnreadMessage: true
                )
            }
        }
    }

    // MARK: - Resend
    
    override public func deleteResendableMessage(_ message: BaseMessage, needReload: Bool) {
        if self.channel is GroupChannel {
            self.messageCollection?.removeFailed(messages: [message], completionHandler: nil)
        }
        super.deleteResendableMessage(message, needReload: needReload)
    }
    
    // MARK: - Message related
    public func markAsRead() {
        self.markAsRead(completionHandler: nil)
    }
    
    /// Calls markAsRead() only if the `isMarkAsUnreadEnabled` feature is disabled.
    /// - Since: 3.32.0
    public func markAsReadIfAppropriate() {
        let isMarkAsUnreadEnabled = SendbirdUI.config.groupChannel.channel.isMarkAsUnreadEnabled
        if isMarkAsUnreadEnabled == false {
            self.markAsRead(completionHandler: nil)
        }
    }
    
    /// Calls markAsRead() with a completionHandler, only if the `isMarkAsUnreadEnabled` feature is disabled.
    /// - Parameter completionHandler: A callback block that is run after markAsRead request is complete.
    /// - Since: 3.32.0
    func markAsReadIfAppropriate(completionHandler: SendbirdChatSDK.SBErrorHandler?) {
        let isMarkAsUnreadEnabled = SendbirdUI.config.groupChannel.channel.isMarkAsUnreadEnabled
        if isMarkAsUnreadEnabled == false {
            self.markAsRead(completionHandler: completionHandler)
        }
    }
    
    func markAsRead(completionHandler: SendbirdChatSDK.SBErrorHandler?) {
        if let channel = self.channel as? GroupChannel,
           self.isChatConnectionOpen {
            channel.markAsRead(completionHandler: completionHandler)
        }
    }
    
    /// Marks a message as unread.
    /// - Parameters:
    ///    - message: The message to mark as unread.
    ///    - completionHandler: A handler block to be executed after marking the message as unread.
    /// - Since: 3.32.0
    open func markMessageAsUnread(_ message: BaseMessage, completionHandler: SendbirdChatSDK.SBErrorHandler?) {
        let isMarkAsUnreadEnabled = SendbirdUI.config.groupChannel.channel.isMarkAsUnreadEnabled
        guard isMarkAsUnreadEnabled else {
            Log.warning("To call markAsUnread, please first enable `SendbirdUI.config.groupChannel.channel.isMarkAsUnreadEnabled` feature.")
            return
        }
        
        if let groupChannel = channel as? GroupChannel {
            groupChannel.markAsUnread(message: message) { [weak self] error in
                guard let self = self else { return }
                if let error = error {
                    Log.error("Failed to mark message as unread. \(error)")
                    // 오류 알림은 고객이 받는 지점(errorHandler)이라 develop처럼 Chat 콜백 큐에서 먼저 보낸다.
                    self.delegates.forEach {
                        $0.didReceiveError(error)
                    }
                }
                // Chat 콜백 큐를 바꾼 앱에서는 이 결과가 백그라운드에서 온다. 목록 반영만 main에서 한다.
                // main에서 불리면 지금처럼 바로 실행된다.
                Thread.executeOnMain { [weak self] in
                    guard let self else { return }
                    self.sortAllMessageList(needReload: true)
                }
                // 공개 completion은 부른 큐(Chat 콜백 큐)에서 그대로 부른다.
                completionHandler?(error)
            }
        }
    }
    
    /// Whether automatic mark-as-read is allowed when scrolling past the newline.
    /// Set to `false` when user explicitly calls markAsUnread to prevent auto-read behavior.
    /// - Since: 3.32.0
    var allowsAutoMarkAsReadOnScroll: Bool = true
    
    /// - Since: 3.32.0
    /// If `nil`, either all messages are read or first unread message is not yet loaded in `messageList`.
    var firstUnreadMessage: BaseMessage? {
        didSet {
            self.delegates.forEach {
                $0.groupChannelViewModel(self, didUpdateFirstUnreadMessage: firstUnreadMessage)
            }
        }
    }
    
    override public func updateFirstUnreadMessage() {
        Log.info("Update firstUnreadMessage")
        guard let groupChannel = self.channel as? GroupChannel else { return }
        guard let collection = self.messageCollection else { return }
                
        let myLastRead = groupChannel.myLastRead
        
        // Check if we have any loaded messages
        guard !self.messageList.isEmpty else {
            self.firstUnreadMessage = nil
            Log.info("No messages loaded yet. firstUnreadMessage = nil")
            return
        }
        
        if let oldestLoadedMessageTimestamp = self.messageList.last?.createdAt,
           let newestLoadedMessageTimestamp = self.messageList.first?.createdAt {
            let isFirstUnreadMessageInLoadedMessageList = oldestLoadedMessageTimestamp <= myLastRead && myLastRead <= newestLoadedMessageTimestamp
            
            // If there are unread messages but the first unread message is not in the currently loaded range
            if !isFirstUnreadMessageInLoadedMessageList {
                // Check if the first unread message might be before our loaded messages
                if myLastRead < oldestLoadedMessageTimestamp && collection.hasPrevious {
                    self.firstUnreadMessage = nil
                    Log.info("The first unread message is not yet loaded in `messageList` (before current range).")
                    return
                }
                // Check if the first unread message might be after our loaded messages  
                else if myLastRead > newestLoadedMessageTimestamp && collection.hasNext {
                    self.firstUnreadMessage = nil
                    Log.info("The first unread message is not yet loaded in `messageList` (after current range).")
                    return
                } else {
                    // If we don't have previous/next messages to load, proceed to find within current range
                }
            }
        }
        
        // Search for the first unread message in the currently loaded messages
        var tempFirstUnreadMessage: BaseMessage?
        for currentMessage in self.messageList {
            // A silent message is excluded as an unread message. (Also excluded from unreadMessageCount)
            if currentMessage.isSilent { continue }
            
            if currentMessage is UserMessage || currentMessage is FileMessage || currentMessage is MultipleFilesMessage || currentMessage is AdminMessage {
                if groupChannel.myLastRead < currentMessage.createdAt {
                    Log.info("Temporary firstUnreadMessage=\(currentMessage.message)")
                    tempFirstUnreadMessage = currentMessage
                }
            }
        }
        
        self.firstUnreadMessage = tempFirstUnreadMessage
        
        Log.info("Finished finding firstUnreadMessage. firstUnreadMessage=\(self.firstUnreadMessage?.message ?? "nil")")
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
    
    // MARK: - Typing Indicator Message
    private func updateTypingIndicatorMessage() {
        guard let channel = self.channel as? GroupChannel, let collection = self.messageCollection else { return }
        
        // One or more user is typing.
        if let typers = channel.getTypingUsers(),
            typers.isEmpty == false,
            let typingMessage = SBUTypingIndicatorMessage.make(["": ""]) {
            // if hasNext is true, don't show typing bubble.
            if collection.hasNext { return }
            
            let truncatedTypers = Array(typers.prefix(3))
            typingMessage.typingIndicatorInfo = SBUTypingIndicatorInfo(
                typers: truncatedTypers,
                numberOfTypers: typers.count
            )
            
            self.typingMessageManager.typingMessages[channel.channelURL] = typingMessage
        }
        // No user is typing.
        else {
            self.clearTypingMessage()
        }
        
        self.sortAllMessageList(needReload: false)  // tableview reload is handled in GroupChannelVC
    }
    
    func clearTypingMessage() {
        guard let channel = self.channel as? GroupChannel else { return }
        self.typingMessageManager.typingMessages.removeValue(forKey: channel.channelURL)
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
                        // 일반 그룹 채널의 추천은 debouncer(main)에서 바로 알린다.
                        let suggestedMembers = SBUUser.convertUsers(members)
                        Thread.executeOnMainThenNotifyOnCallbackQueue({ [weak self] in
                            guard let self = self else { return false }
                            self.suggestedMemberList = suggestedMembers
                            return true
                        }, notify: { [weak self] in
                            guard let self = self else { return }
                            self.delegates.forEach {
                                $0.groupChannelViewModel(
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
                            $0.groupChannelViewModel(self, didReceiveSuggestedMentions: nil)
                        }
                        return
                    }
                    
                    let sortedMembers = channel.members.sorted { $0.nickname.lowercased() < $1.nickname.lowercased() }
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
                        $0.groupChannelViewModel(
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
    private func createCollectionIfNeeded(startingPoint: Int64) {
        // GroupChannel only
        guard let channel = self.channel as? GroupChannel else { return }
        // 다시 불러올 때 이전 컬렉션이 살아 있으면 늦은 결과와 이벤트가 새 목록을 덮으므로 먼저 dispose한다.
        self.messageCollection?.dispose()
        self.messageCollection = SendbirdChat.createMessageCollection(
            channel: channel,
            startingPoint: startingPoint,
            params: self.messageListParams
        )
        self.messageCollection?.delegate = self
    }

    public override func hasNext() -> Bool {
        return self.messageCollection?.hasNext ?? (self.getStartingPoint() != nil)
    }
    
    public override func hasPrevious() -> Bool {
        return self.messageCollection?.hasPrevious ?? true
    }
    
    public override func getStartingPoint() -> Int64? {
        return self.messageCollection?.startingPoint
    }
    
    override func reset() {
        self.markAsReadIfAppropriate()
        super.reset()
    }
    
    var addedMessages = [BaseMessage]()
    var addedMessageContext: MessageContext?
}

extension SBUGroupChannelViewModel: MessageCollectionDelegate {
    open func messageCollection(_ collection: MessageCollection,
                                context: MessageContext,
                                channel: GroupChannel,
                                addedMessages messages: [BaseMessage]) {
        // Chat 콜백 큐를 바꾼 앱에서는 collection 콜백이 백그라운드에서 온다. collection 콜백은 모두 main에서 도착 순서대로 처리한다
        // (수정 뒤 삭제처럼 이어 온 콜백의 목록 변경 순서가 뒤집히지 않게). main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            // dispose한 이전 컬렉션이 보낸 콜백은 지금 목록과 맞지 않으므로 버린다.
            guard collection === self.messageCollection else { return }
            // -> pending, -> receive new message

            // message thread case exception
            var existInPendingMessage = false
            for addedMessage in messages {
                if addedMessage.sendingStatus == .succeeded { continue }
                let filteredMessages = self.pendingMessageManager
                    .getPendingMessages(
                        channelURL: self.channelURL,
                        forMessageThread: true
                    )
                    .filter { $0.requestId == addedMessage.requestId }
                    .filter { $0.isRequestIdValid }
                if !filteredMessages.isEmpty {
                    existInPendingMessage = true
                }
            }
            if existInPendingMessage { return }

            Log.info("messageCollection addedMessages : \(messages.count)")
        
            var isEventMessageReceived = false
        
            switch context.source {
            case .eventMessageReceived:
                isEventMessageReceived = true
                self.markAsReadIfAppropriate()
            default: break
            }
        
            self.delegates.forEach {
                $0.baseChannelViewModel(
                    self,
                    shouldUpdateScrollInMessageList: messages,
                    forContext: context,
                    keepsScroll: true
                )
            }

            self.upsertMessagesInList(
                messages: messages,
                needReload: true,
                isEventMessageReceived: isEventMessageReceived
            )
        }
    }
    
    open func messageCollection(
        _ collection: MessageCollection,
        context: MessageContext,
        channel: GroupChannel,
        updatedMessages messages: [BaseMessage]
    ) {
        // Chat 콜백 큐를 바꾼 앱에서는 collection 콜백이 백그라운드에서 온다. collection 콜백은 모두 main에서 도착 순서대로 처리한다
        // (수정 뒤 삭제처럼 이어 온 콜백의 목록 변경 순서가 뒤집히지 않게). main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            guard collection === self.messageCollection else { return }
            // 업로드가 취소된 메시지는 보내는 중 상태로 온다. 그대로 넣으면 「전송 중」으로 남으므로 대기 메시지에서 뺀다.
            if context.source == .localMessageCanceled {
                self.deleteResendableMessages(requestIds: messages.map(\.requestId), needReload: true)
                return
            }
            // pending -> failed, pending -> succeded, failed -> Pending

            let hasAnyBots = channel.hasBot || channel.hasAIBot
            let latestMessage = self.lastestStreamingMessage ?? self.latestSucceededMessage
        
            // NOTE: stream message for gen-ai bot.
            if hasAnyBots == true, let streamMessage = messages.hasStreamMessageOnly(with: latestMessage) {
                self.lastestStreamingMessage = streamMessage
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    self.delegates.forEach {
                        $0.groupChannelViewModel(
                            self,
                            didReceiveStreamMessage: streamMessage,
                            forChannel: channel
                        )
                    }
                    channel.markAsRead(completionHandler: nil)
                    self.delegates.forEach {
                        $0.baseChannelViewModel(
                            self,
                            shouldUpdateScrollInMessageList: [streamMessage],
                            forContext: context,
                            keepsScroll: false
                        )
                    }
                    // 1초 사이에 메시지가 지워졌거나(목록에 없음) 더 새 수정본(updatedAt != 0)이 반영됐거나
                    // 다시 불러와 컬렉션이 바뀌었으면, 이 옛 스트림 사본으로 목록을 되돌리지 않는다.
                    // delegate 호출은 앱이 보는 동작이라 이 조건과 무관하게 보낸다.
                    if collection === self.messageCollection,
                       let current = self.messageList.first(where: { $0.messageId == streamMessage.messageId }),
                       current.updatedAt == 0 {
                        self.upsertMessagesInList(
                            messages: [streamMessage],
                            needReload: false
                        )
                    }
                    self.lastestStreamingMessage = nil
                }
                return
            }
        
            // message thread case exception
            var existInPendingMessage = false
            for addedMessage in messages {
                if addedMessage.sendingStatus == .succeeded { continue }
                let filteredMessages = self.pendingMessageManager
                    .getPendingMessages(
                        channelURL: self.channelURL,
                        forMessageThread: true
                    )
                    .filter { $0.requestId == addedMessage.requestId }
                    .filter { $0.isRequestIdValid }
                if !filteredMessages.isEmpty {
                    existInPendingMessage = true
                }
            }
            if existInPendingMessage { return }
        
            Log.info("messageCollection updatedMessages : \(messages.count)")
            self.delegates.forEach {
                $0.baseChannelViewModel(
                    self,
                    shouldUpdateScrollInMessageList: messages,
                    forContext: context,
                    keepsScroll: false
                )
            }
            self.upsertMessagesInList(
                messages: messages,
                needUpdateNewMessage: false,
                needReload: true
            )
        }
    }
    
    open func messageCollection(
        _ collection: MessageCollection,
        context: MessageContext,
        channel: GroupChannel,
        deletedMessages messages: [BaseMessage]
    ) {
        // Chat 콜백 큐를 바꾼 앱에서는 collection 콜백이 백그라운드에서 온다. collection 콜백은 모두 main에서 도착 순서대로 처리한다
        // (수정 뒤 삭제처럼 이어 온 콜백의 목록 변경 순서가 뒤집히지 않게). main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            guard collection === self.messageCollection else { return }
            Log.info("messageCollection deletedMessages : \(messages.count)")
            self.delegates.forEach {
                $0.baseChannelViewModel(self, deletedMessages: messages)
            }
            self.deleteMessagesInList(messageIds: messages.compactMap({ $0.messageId }), needReload: true)
        }
    }
    
    open func messageCollection(
        _ collection: MessageCollection,
        context: MessageContext,
        updatedChannel channel: GroupChannel
    ) {
        // Chat 콜백 큐를 바꾼 앱에서는 collection 콜백이 백그라운드에서 온다. collection 콜백은 모두 main에서 도착 순서대로 처리한다
        // (수정 뒤 삭제처럼 이어 온 콜백의 목록 변경 순서가 뒤집히지 않게). main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            Log.info("messageCollection changedChannel")
        
            // Update typingMessageBubble.
            if context.source == .eventTypingStatusUpdated,
               SendbirdUI.config.groupChannel.channel.isTypingIndicatorEnabled,
               SendbirdUI.config.groupChannel.channel.typingIndicatorTypes.contains(.bubble) {
                updateTypingIndicatorMessage()
            }
        
            self.delegates.forEach {
                $0.baseChannelViewModel(self, didChangeChannel: channel, withContext: context)
            }
        }
    }
    
    public func messageCollection(
        _ collection: MessageCollection,
        channelContext: ChannelContext,
        updatedChannel: GroupChannel
    ) {
        // Chat 콜백 큐를 바꾼 앱에서는 collection 콜백이 백그라운드에서 온다. collection 콜백은 모두 main에서 도착 순서대로 처리한다
        // (수정 뒤 삭제처럼 이어 온 콜백의 목록 변경 순서가 뒤집히지 않게). main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            switch channelContext.source {
            case .eventUserDidMarkAsRead:
                Log.info("channelContext.source == .eventDidMarkAsRead")
                guard let readEventDetail = channelContext.eventDetail as? EventDetail.UserDidMarkAsRead else {
                    return
                }
            
                Log.info("reader=\(readEventDetail.userIds[0])")
                if let currentUserId = SBUGlobals.currentUser?.userId,
                   readEventDetail.userIds[0] == currentUserId {
                    Log.info(".eventDidMarkAsRead by CurrentUser")
                }
        
            case .eventUserDidMarkAsUnread:
                Log.info("channelContext.source == .eventDidMarkAsUnread")
                guard let unreadEventDetail = channelContext.eventDetail as? EventDetail.UserDidMarkAsUnread else {
                    return
                }
            
                Log.info("reader=\(unreadEventDetail.userIds[0])")
                guard let currentUserId = SBUGlobals.currentUser?.userId,
                      unreadEventDetail.userIds[0] == currentUserId else {
                    return
                }
            
                Log.info(".eventDidMarkAsUnread by CurrentUser")
                self.updateFirstUnreadMessage()
            case .eventChannelChanged:
                Log.info("channelContext.source == .eventChannelChanged")
            
                // Update unreadMessageInfoView's visibility based on
                // the updated channel data (myLastRead, lastMessage.createdAt).
                self.delegates.forEach {
                    $0.groupChannelViewModel(
                        self,
                        updateUnreadMessageInfoViewVisibility: self.firstUnreadMessage
                    )
                }
            
            default:
                break
            }
        }
    }
    
    open func messageCollection(
        _ collection: MessageCollection,
        context: MessageContext,
        deletedChannel channelURL: String
    ) {
        // Chat 콜백 큐를 바꾼 앱에서는 collection 콜백이 백그라운드에서 온다. collection 콜백은 모두 main에서 도착 순서대로 처리한다
        // (수정 뒤 삭제처럼 이어 온 콜백의 목록 변경 순서가 뒤집히지 않게). main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            Log.info("messageCollection deletedChannel")
            self.delegates.forEach {
                $0.baseChannelViewModel(self, didChangeChannel: nil, withContext: context)
            }
        }
    }
    
    open func didDetectHugeGap(_ collection: MessageCollection) {
        // Chat 콜백 큐를 바꾼 앱에서는 collection 콜백이 백그라운드에서 온다. collection 콜백은 모두 main에서 도착 순서대로 처리한다
        // (수정 뒤 삭제처럼 이어 온 콜백의 목록 변경 순서가 뒤집히지 않게). main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self else { return }
            guard collection === self.messageCollection else { return }
            Log.info("messageCollection didDetectHugeGap")
            // 이 컬렉션은 아래 loadInitialMessages가 새 컬렉션을 만들 때 dispose한다.
        
            var startingPoint: Int64?
            let indexPathsForStartingPoint = self.dataSource?.groupChannelViewModel(self, startingPointIndexPathsForChannel: self.channel as? GroupChannel)
            let visibleRowCount = indexPathsForStartingPoint?.count ?? 0
            // 보이는 행이 없으면(빈 배열) [0] 접근이 크래시하므로 nil 일 때처럼 0번을 쓴다.
            let visibleCenterIdx = indexPathsForStartingPoint?[safe: visibleRowCount / 2]?.row ?? 0
            if visibleCenterIdx < self.fullMessageList.count {
                startingPoint = self.fullMessageList[visibleCenterIdx].createdAt
            }
        
            self.loadInitialMessages(
                startingPoint: startingPoint,
                showIndicator: false,
                initialMessages: nil
            )
        }
    }
    
    // MARK: - Submit Form.
    /// This function is used to submit form data.
    /// - Parameters:
    ///   - message: `BaseMessage` object to submit form.
    ///   - answer: `SendbirdChatSDK.Form` object.
    /// - Since: 3.16.0
    @available(*, deprecated, message: "This method is deprecated in 3.27.0.")
    public func submitForm(message: BaseMessage, form: SendbirdChatSDK.Form) {
        Log.info("[Request] Submit Form")
        message.submitForm(form: form) { error in
            if let error = error {
                Log.error("[Request] Submit Form - error: \(error.localizedDescription)")
                self.delegates.forEach {
                    $0.didReceiveError(error)
                }
                return
            }
        }
    }
    
    // MARK: - Submit Message Form.
    /// This function is used to submit form data.
    /// - Parameters:
    ///   - message: `BaseMessage` object to submit form.
    /// - Since: 3.27.0
    @available(*, deprecated, message: "This method is deprecated in 3.34.1")
    public func submitMessageForm(message: BaseMessage) {
        Log.info("[Request] Submit Message Form")
        message.submitMessageForm { error in
            if let error = error {
                message.isFormSubmitting = false
                Log.error("[Request] Submit Message Form - error: \(error.localizedDescription)")
                self.delegates.forEach {
                    $0.didReceiveError(error)
                }
                return
            }
        }
    }
    
    // MARK: - Request feedback.
    
    /// This function is used to submit feedback data.
    /// - Parameters:
    ///   - message: `BaseMessage` object to submit feedback.
    ///   - answer: set feedback asnwer.
    ///   - completionHandler: Completion handler.
    /// - Since: 3.15.0
    @available(*, deprecated, message: "This method is deprecated in 3.34.1")
    public func submitFeedback(
        message: BaseMessage,
        answer: SBUFeedbackAnswer,
        completionHandler: ((Feedback?) -> Void)? = nil
    ) {
        guard let rating = answer.rating else { return }
        Log.info("[Request] Submit feedback")
        message.submitFeedback(rating: rating, comment: answer.comment) { feedback, error in
            if let error = error {
                Log.error("[Request] Submit feedback - error: \(error.localizedDescription)")
                self.delegates.forEach {
                    $0.didReceiveError(error)
                }
                return
            }
            
            completionHandler?(feedback)
        }
    }
    
    /// This function is used to update feedback data.
    /// - Parameters:
    ///   - message: `BaseMessage` object to update feedback.
    ///   - answer: set feedback asnwer.
    ///   - completionHandler: Completion handler.
    /// - Since: 3.15.0
    @available(*, deprecated, message: "This method is deprecated in 3.34.1")
    public func updateFeedback(
        message: BaseMessage,
        answer: SBUFeedbackAnswer,
        completionHandler: ((Feedback?) -> Void)? = nil
    ) {
        guard let rating = answer.rating else { return }
        Log.info("[Request] Update feedback")
        message.updateFeedback(rating: rating, comment: answer.comment) { feedback, error in
            if let error = error {
                Log.error("[Request] update feedback - error: \(error.localizedDescription)")
                self.delegates.forEach {
                    $0.didReceiveError(error)
                }
                return
            }
            completionHandler?(feedback)
        }
    }
    
    /// This function is used to delete feedback data.
    /// - Parameters:
    ///   - message: `BaseMessage` object to delete feedback.
    ///   - completionHandler: Completion handler.
    /// - Since: 3.15.0
    @available(*, deprecated, message: "This method is deprecated in 3.34.1")
    public func deleteFeedback(
        message: BaseMessage,
        completionHandler: (() -> Void)? = nil
    ) {
        Log.info("[Request] Delete feedback")
        message.deleteFeedback { error in
            if let error = error {
                Log.error("[Request] delete feedback - error: \(error.localizedDescription)")
                self.delegates.forEach {
                    $0.didReceiveError(error)
                }
                return
            }
            completionHandler?()
        }
    }
    
    func loadUncachedTemplate(
        keys: [String],
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard let uncachedKeys = self.templateLoadCache.uncachedKeys(from: keys) else {
            Log.info("[Request] All requested keys are already marked as failed or are loading: \(keys)")
            completionHandler(false)
            return
        }
        
        self.templateLoadCache.loadingKeys(from: uncachedKeys)
        
        SBUMessageTemplateManager.loadTemplateList(type: .message, keys: keys) { [weak self] success in
            guard let self = self else { return }
            Log.info("[Request] Load request completed - success: \(success)")
            
            self.templateLoadCache.didLoadKeys(form: uncachedKeys, success: success)

            completionHandler(success)
        }
    }
    
    func loadUncachedTemplateImages(
        data: [String: String],
        completionHandler: @escaping (Bool) -> Void
    ) {
        SBUMessageTemplateManager.loadTemplateImages(type: .message, cacheData: data) { success in
            Log.info("[Request] load missing templates images - success: \(success)")
            completionHandler(success)
        }
    }
}

// MARK: - ConnectionDelegate
extension SBUGroupChannelViewModel {
    open override func didSucceedReconnection() {
        super.didSucceedReconnection()
        
        // 재연결 알림은 Chat 콜백 큐에서 온다. collection, 캐시와 channel은 main이 바꾸므로 다음 쪽 요청과
        // 읽음 처리, 그 뒤 새로 고침은 main에서 시작한다. main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain { [weak self] in
            guard let self = self else { return }
            if self.hasNext() {
                self.messageCache?.loadNext()
            }
            
            self.markAsReadIfAppropriate { [weak self] _ in
                Thread.executeOnMain { [weak self] in
                    self?.refreshChannel()
                }
            }
        }
    }
}

// MARK: - GroupChannelDelegate
extension SBUGroupChannelViewModel: GroupChannelDelegate {
    // Received message
    open override func channel(_ channel: BaseChannel, didReceive message: BaseMessage) {
        // Chat 콜백 큐를 바꾼 앱에서는 이 콜백이 백그라운드에서 온다. 스크롤 위치 읽기와 새 메시지 안내는 main에서 한다.
        // main에서 불리면 지금처럼 바로 실행된다.
        Thread.executeOnMain {
            guard self.channel?.channelURL == channel.channelURL else { return }
            guard self.messageListParams.belongsTo(message) else { return }

            super.channel(channel, didReceive: message)
        
            let isScrollBottom = self.dataSource?.baseChannelViewModel(self, isScrollNearBottomInChannel: self.channel)
            if (self.hasNext() == true || isScrollBottom == false) &&
                (message is UserMessage || message is FileMessage || message is MultipleFilesMessage || message is AdminMessage) {
    //            let context = MessageContext(source: .eventMessageReceived, sendingStatus: .succeeded)
            
                if let channel = self.channel {
                    self.delegates.forEach {
                        $0.baseChannelViewModel(self, didReceiveNewMessage: message, forChannel: channel)
                    }
                }
            }
        }
    }
}
