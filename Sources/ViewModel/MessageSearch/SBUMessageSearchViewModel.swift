//
//  SBUMessageSearchViewModel.swift
//  SendbirdUIKit
//
//  Created by Hoon Sung on 2021/02/09.
//  Copyright © 2021 Sendbird, Inc. All rights reserved.
//

import Foundation
import SendbirdChatSDK

/// `SBUMessageSearchViewModelDelegate` protocol
/// This protocol defines the methods that a delegate of a `SBUMessageSearchViewModel` object should implement.
/// This protocol inherits from `SBUCommonViewModelDelegate`.
public protocol SBUMessageSearchViewModelDelegate: SBUCommonViewModelDelegate {
    /// Called when the search results has been changed.
    func searchViewModel(_ viewModel: SBUMessageSearchViewModel, didChangeSearchResults results: [BaseMessage], needsToReload: Bool)
    
}

/// `SBUMessageSearchViewModel` open class
///
/// This class is responsible for managing and handling the search functionality in the chat.
open class SBUMessageSearchViewModel: SBUBaseViewModel {
    // MARK: - Constants
    static let limit: UInt = 20
    
    // MARK: - Property (Public)
    /// The channel that the search will be performed on.
    public private(set) var channel: BaseChannel?
    /// The URL of the current channel. // 3.28.0
    public private(set) var channelURL: String?

    /// The list of search results.
    @SBUAtomic public private(set) var searchResultList: [BaseMessage] = []

    /// This param will be used on entering a channel from selecting an item from the search results.
    public var messageListParams: MessageListParams?
    
    /// The query object that is used to perform message search in the channel.
    public private(set) var messageSearchQuery: MessageSearchQuery?
    /// 새 검색마다 오른다. 콜백 큐에서 읽으므로 잠금으로 읽고 쓴다.
    @SBUAtomic private var searchGeneration = 0
    
    // MARK: - Property (Private)
    weak var delegate: SBUMessageSearchViewModelDelegate?

    var customMessageSearchQueryParams: MessageSearchQueryParams?
    
    var keyword: String?
    
    // MARK: SwiftUI (Internal)
    var delegates = WeakDelegateStorage<SBUMessageSearchViewModelDelegate>()
    
    // MARK: - Lifecycle
    /// Initializes a new `SBUMessageSearchViewModel` instance.
    ///
    /// - Parameters:
    ///   - channel: The `BaseChannel` object where the search will be performed.
    ///   - params: The `MessageSearchQueryParams` object that will be used for the search. Default is `nil`.
    ///   - delegate: The `SBUMessageSearchViewModelDelegate` object that will handle delegate methods. Default is `nil`.
    required public init(
        channel: BaseChannel,
        params: MessageSearchQueryParams? = nil,
        delegate: SBUMessageSearchViewModelDelegate? = nil
    ) {
        self.delegate = delegate
        self.delegates.addDelegate(delegate, type: .uikit)
        
        super.init()
        self.commonDelegate = delegate
        
        self.channelURL = channel.channelURL
        
        self.initializeAndLoad(channelURL: channel.channelURL, params: params)
    }
    
    /// Initializes a new `SBUMessageSearchViewModel` instance.
    ///
    /// - Parameters:
    ///   - channelURL: The URL of the channel.
    ///   - params: The `MessageSearchQueryParams` object that will be used for the search. Default is `nil`.
    ///   - delegate: The `SBUMessageSearchViewModelDelegate` object that will handle delegate methods. Default is `nil`.
    /// - Since: 3.28.0
    required public init(
        channelURL: String,
        params: MessageSearchQueryParams? = nil,
        delegate: SBUMessageSearchViewModelDelegate? = nil
    ) {
        self.delegate = delegate
        self.delegates.addDelegate(delegate, type: .uikit)
        
        super.init()
        self.commonDelegate = delegate

        self.channelURL = channelURL
        
        self.initializeAndLoad(channelURL: channelURL, params: params)
    }
    
    func initializeAndLoad(
        channelURL: String,
        params: MessageSearchQueryParams? = nil
    ) {
        self.channelURL = channelURL
        if let params { self.customMessageSearchQueryParams = params }
        
        self.loadChannel(channelURL: channelURL)
    }
    
    /// This function loads channel information.
    /// - Parameters:
    ///   - channelURL: channel url
    ///   - type: channel type
    /// - Since: 3.28.0
    public func loadChannel(channelURL: String) {
        self.delegates.forEach {
            $0.shouldUpdateLoadingState(true)
        }
        
        SendbirdUI.connectIfNeeded { [weak self] _, error in
            guard let self = self else { return }
            defer { self.delegates.forEach { $0.shouldUpdateLoadingState(false) } }
            
            if let error = error {
                self.delegates.forEach {
                    $0.didReceiveError(error, isBlocker: false)
                }
            } else {
                let completionHandler: ((BaseChannel?, SBError?) -> Void) = { [weak self] channel, error in
                    guard let self = self else { return }
                    
                    if let error = error {
                        self.delegates.forEach {
                            $0.didReceiveError(error, isBlocker: false)
                        }
                    } else if let channel = channel {
                        // 채널 조회 결과는 Chat 콜백 큐에서 온다. channel 대입은 main에서 한다.
                        Thread.executeOnMain { [weak self] in
                            self?.channel = channel
                        }
                    }
                }
                
                GroupChannel.getChannel(url: channelURL, completionHandler: completionHandler)
            }
        }
    }
    
    /// Performs keyword search in the channel
    ///
    /// if you set the ``customMessageSearchQueryParams`` value, this method only use ``customMessageSearchQueryParams``.
    ///
    /// - Parameter keyword: keyword to search for.
    open func search(keyword: String) {
        guard let channel = self.channel else {
            let error = SBError(domain: "Requires a channel object for message search", code: -1, userInfo: nil)
            self.delegates.forEach {
                $0.didReceiveError(error)
            }
            return
        }
        
        let params: MessageSearchQueryParams
        
        if let customMessageSearchQueryParams = customMessageSearchQueryParams {
            // Customized
            params = customMessageSearchQueryParams
        } else {
            // Defaults
            params = MessageSearchQueryParams { params in
                // Default search from ts.
                // Only search for messages after a user has joined.
                if let groupChannel = self.channel as? GroupChannel {
                    // FIXME: - Change to joinedTs when core SDK is ready
                    params.messageTimestampFrom = groupChannel.invitedAt
                }
                
                if params.limit <= 0 {
                    // Default limit
                    params.limit = SBUMessageSearchViewModel.limit
                }
                // Below are reserved params.
                params.order = .timestamp
            }
        }
        
        // Common settings
        params.channelURL = channel.channelURL
        params.keyword = keyword
        
        let query = SendbirdChat.createMessageSearchQuery(params: params)
        
        self.search(keyword: keyword, query: query)
    }
    
    /// Performs keyword search
    ///
    /// - Parameters:
    ///   - keyword: keyword to search for.
    ///   - query: ``messageSearchQuery`` object to search for
    public func search(keyword: String, query: MessageSearchQuery) {
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        
        guard !trimmedKeyword.isEmpty else {
            Log.info("Keyword shouldn't be empty.")
            return
        }
        guard trimmedKeyword != self.keyword else {
            Log.info("Same keyword.")
            return
        }
        
        Log.info("new search keyword : [\(trimmedKeyword)]")
        
        self.searchResultList.removeAll()
        
        self.keyword = trimmedKeyword
        self.messageSearchQuery = query
        // 새 검색마다 올린다. 콜백 큐에서 옛 검색의 오류를 알리기 직전에 가른다(query 속성은 main에서만 읽는다).
        self.searchGeneration += 1
        
        self.delegates.forEach {
            $0.shouldUpdateLoadingState(true)
        }
        self.loadMore()
    }
    
    /// 페이지 요청을 보낸다. 응답은 Chat 콜백 큐에서 온다.
    /// `MessageSearchQuery` 가 final 이라, 테스트가 응답을 보낼 큐와 순서를 정하도록 요청만 따로 둔다.
    func requestSearchPage(_ query: MessageSearchQuery, completionHandler: @escaping ([BaseMessage]?, SBError?) -> Void) {
        query.loadNextPage(completionHandler: completionHandler)
    }
    
    /// Loads the following list
    public func loadMore() {
        Log.info("query : \(String(describing: self.messageSearchQuery))")
        guard let messageSearchQuery = self.messageSearchQuery,
              messageSearchQuery.hasNext &&
                !messageSearchQuery.isLoading
        else {
            self.delegates.forEach {
                $0.shouldUpdateLoadingState(false)
            }
            return
        }
        
        Log.info("loading next page.")
        self.requestSearchPage(messageSearchQuery) { [weak self] messageList, error in
            // 페이지 응답은 Chat 콜백 큐에서 온다. main에서 지금 query의 응답인지 먼저 가르고 결과 목록을 바꾼다.
            // 그 사이 새 키워드로 검색했으면(query 교체) 로딩, 오류, 결과 모두 건드리지 않는다.
            // 로딩 종료, 오류, 결과 알림은 고객이 override 하는 지점이라 develop처럼 Chat 콜백 큐에서 이 순서로 보낸다.
            // 보내기 전과 로딩 종료 알림 뒤에 그 사이 새 검색이 없었는지 다시 본다.
            var checkedGeneration = 0
            var changedResults: [BaseMessage]?
            Thread.executeOnMainThenNotifyOnCallbackQueue({ [weak self] in
                guard let self = self, messageSearchQuery === self.messageSearchQuery else { return false }
                checkedGeneration = self.searchGeneration
                guard error == nil, let messageList = messageList else { return true }
                
                let filteredList = messageList.filter { message in
                    return SBUUtils.findIndex(of: message, in: self.searchResultList) == nil
                }
                
                self.searchResultList.append(contentsOf: filteredList)
                changedResults = self.searchResultList
                return true
            }, notify: { [weak self] in
                guard let self = self, checkedGeneration == self.searchGeneration else { return }
                self.delegates.forEach {
                    $0.shouldUpdateLoadingState(false)
                }
                
                if let error = error {
                    guard checkedGeneration == self.searchGeneration else { return }
                    self.delegates.forEach {
                        $0.didReceiveError(error, isBlocker: true)
                    }
                    return
                }
                // 로딩 종료 알림 안에서 새 키워드로 검색했으면 옛 결과를 알리지 않는다.
                guard let changedResults = changedResults, checkedGeneration == self.searchGeneration else { return }
                self.delegates.forEach {
                    $0.searchViewModel(
                        self,
                        didChangeSearchResults: changedResults,
                        needsToReload: true
                    )
                }
            })
        }
    }
}
