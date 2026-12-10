//
//  SBUModerationsViewModel.swift
//  SendbirdUIKit
//
//  Created by Tez Park on 2021/09/19.
//  Copyright © 2021 Sendbird, Inc. All rights reserved.
//

import Foundation
import SendbirdChatSDK

public protocol SBUModerationsViewModelDelegate: SBUCommonViewModelDelegate {
    /// Called when the channel has been changed.
    func moderationsViewModel(
        _ viewModel: SBUModerationsViewModel,
        didChangeChannel channel: BaseChannel?,
        withContext context: MessageContext
    )
}

/// `SBUModerationsViewModel` is an open class that manages the channel data for the moderation view.
open class SBUModerationsViewModel {
    
    // MARK: - Property (Public)
    /// The `BaseChannel` object that represents the channel.
    public private(set) var channel: BaseChannel?
    
    /// The URL of the channel as a `String`.
    public private(set) var channelURL: String?
    
    /// The type of the channel, represented as a `ChannelType`.
    public private(set) var channelType: ChannelType = .group
    
    // MARK: - Property (Private)
    weak var delegate: SBUModerationsViewModelDelegate?
    
    // MARK: SwiftUI (Internal)
    var delegates = WeakDelegateStorage<SBUModerationsViewModelDelegate>()
    
    // MARK: - Lifecycle
    /// Initializes a new `SBUModerationsViewModel` instance.
    ///
    /// This initializer takes a `BaseChannel` and an optional `SBUModerationsViewModelDelegate`.
    ///
    /// - Parameters:
    ///   - channel: The `BaseChannel` to be managed by the view model.
    ///   - delegate: An optional `SBUModerationsViewModelDelegate` to handle events. Default is `nil`.
    required public init(channel: BaseChannel, delegate: SBUModerationsViewModelDelegate? = nil) {
        self.delegate = delegate
        self.delegates.addDelegate(delegate, type: .uikit)
        
        self.channelType = (channel is GroupChannel) ? .group : .open
        self.channel = channel
        self.channelURL = channel.channelURL
        
        guard let channelURL = self.channelURL else { return }
        self.initializeAndLoad(channelURL: channelURL)
    }
    
    func initializeAndLoad(channelURL: String) {
        self.channelURL = channelURL
        self.loadChannel(channelURL: channelURL)
    }
    
    /// Initializes a new `SBUModerationsViewModel` instance with a channel URL and type.
    ///
    /// - Parameters:
    ///   - channelURL: The URL of the channel to be managed by the view model.
    ///   - channelType: The type of the channel, represented as a `ChannelType`.
    ///   - delegate: An optional `SBUModerationsViewModelDelegate` to handle events. Default is `nil`.
    required public init(
        channelURL: String,
        channelType: ChannelType, 
        delegate: SBUModerationsViewModelDelegate? = nil
    ) {
        self.delegate = delegate
        self.delegates.addDelegate(delegate, type: .uikit)
        
        self.channelType = channelType
        self.channelURL = channelURL
        
        self.loadChannel(channelURL: channelURL)
    }
    
    // MARK: - Channel related
    
    /// This function is used to load channel.
    /// - Parameters:
    ///   - channelURL: channel url
    public func loadChannel(channelURL: String) {
        self.delegates.forEach { $0.shouldUpdateLoadingState(true) }
        
        SendbirdUI.connectIfNeeded { [weak self] _, error in
            guard let self = self else { return }
            
            // 이 VM이 Chat 콜백에서 보내는 알림은 모두 main을 한 번 거친 뒤 Chat 콜백 큐에서 보낸다(조회, 얼림 결과 모두).
            // 길이 같아야 콜백 큐를 main 밖으로 바꾼 앱에서도 develop처럼 결과가 온 순서대로 알린다. main에서 불리면 바로 실행된다.
            if let error = error {
                Thread.notifyOnCallbackQueueAfterMain { [self] in
                    self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
                    self.delegates.forEach { $0.didReceiveError(error, isBlocker: false) }
                }
                return
            }

            let completionHandler: (BaseChannel?, SBError?) -> Void = { [weak self] channel, error in
                guard let self = self else { return }
                self.handleChannelLoadResult(channel, error: error)
            }
            if self.channelType == .group {
                GroupChannel.getChannel(url: channelURL, completionHandler: completionHandler)
            } else if self.channelType == .open {
                OpenChannel.getChannel(url: channelURL, completionHandler: completionHandler)
            }
        }
    }
    
    /// 얼림, 얼림 해제 성공을 알린다. 넘길 channel은 channel 대입(채널 조회 결과)과 같은 main에서 읽는다.
    /// 채널 변경 알림, completion, 로딩 종료는 develop처럼 Chat 콜백 큐에서 이 순서로 보낸다. main에서 불리면 바로 실행된다.
    /// 넘기는 동안 self를 잡아 둔다. 그 사이 화면이 닫혀도 공개 completion은 develop처럼 불린다.
    private func notifyFreezeStateChanged(source: CollectionEventSource, completionHandler: ((Bool) -> Void)?) {
        var channel: BaseChannel?
        Thread.executeOnMainThenNotifyOnCallbackQueue({ [self] in
            channel = self.channel
            return true
        }, notify: { [self] in
            if let channel = channel {
                let context = MessageContext(source: source, sendingStatus: .succeeded)
                self.delegates.forEach { $0.moderationsViewModel(
                    self,
                    didChangeChannel: channel,
                    withContext: context
                ) }
            }
            completionHandler?(true)
            self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
        })
    }

    /// 얼림, 얼림 해제 실패를 알린다. 성공처럼 main을 먼저 거친 뒤 Chat 콜백 큐에서 오류, 로딩 종료 순으로 보낸다.
    /// 앞선 성공 알림이 main을 기다리는 사이 실패가 와도 develop처럼 결과가 온 순서대로 알린다. main에서 불리면 바로 실행된다.
    private func notifyFreezeStateFailed(_ error: SBError) {
        Thread.notifyOnCallbackQueueAfterMain { [self] in
            self.delegates.forEach { $0.didReceiveError(error) }
            self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
        }
    }

    private func handleChannelLoadResult(_ channel: BaseChannel?, error: SBError?) {
        guard let channel = channel, error == nil else {
            Thread.notifyOnCallbackQueueAfterMain { [self] in
                if let error = error {
                    self.delegates.forEach { $0.didReceiveError(error, isBlocker: false) }
                }
                self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
            }
            return
        }

        // 대입은 main에서 하고, 채널 변경과 로딩 종료는 develop처럼 콜백 큐에서 이 순서로 알린다.
        Thread.executeOnMainThenNotifyOnCallbackQueue({ [self] in
            self.channel = channel
            return true
        }, notify: { [self] in
            let context = MessageContext(source: .eventChannelChanged, sendingStatus: .succeeded)
            self.delegates.forEach { $0.moderationsViewModel(
                self,
                didChangeChannel: channel,
                withContext: context
            ) }
            self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
        })
    }
    
    // MARK: - Channel actions
    /// This function freezes the channel. (Group channel)
    /// - Parameter completionHandler: completion handler of freeze status change
    public func freezeChannel(_ completionHandler: ((Bool) -> Void)? = nil) {
        guard let groupChannel = self.channel as? GroupChannel else { return }
        
        self.delegates.forEach { $0.shouldUpdateLoadingState(true) }
        
        groupChannel.freeze { [weak self] error in
            guard let self = self else {
                completionHandler?(false)
                return
            }
            
            if let error = error {
                self.notifyFreezeStateFailed(error)
                return
            }
            
            self.notifyFreezeStateChanged(source: .eventChannelFrozen, completionHandler: completionHandler)
        }
    }
    
    /// This function unfreezes the channel. (Group channel)
    /// - Parameter completionHandler: completion handler of freeze status change
    public func unfreezeChannel(_ completionHandler: ((Bool) -> Void)? = nil) {
        guard let groupChannel = self.channel as? GroupChannel else { return }
        
        self.delegates.forEach { $0.shouldUpdateLoadingState(true) }
        
        groupChannel.unfreeze { [weak self] error in
            guard let self = self else {
                completionHandler?(false)
                return
            }
            
            if let error = error {
                self.notifyFreezeStateFailed(error)
                return
            }
            
            self.notifyFreezeStateChanged(source: .eventChannelUnfrozen, completionHandler: completionHandler)
        }
    }
}
