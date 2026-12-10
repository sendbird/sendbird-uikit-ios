//
//  SBUOpenChannelSettingsViewModel.swift
//  SendbirdUIKit
//
//  Created by Tez Park on 2021/09/22.
//  Copyright © 2021 Sendbird, Inc. All rights reserved.
//

import Foundation
import UIKit
import SendbirdChatSDK

public protocol SBUOpenChannelSettingsViewModelDelegate: SBUBaseChannelSettingsViewModelDelegate {
    /// Called when the current user delete the channel.
    func openChannelSettingsViewModel(
        _ viewModel: SBUOpenChannelSettingsViewModel,
        didDeleteChannel channel: OpenChannel
    )
}

open class SBUOpenChannelSettingsViewModel: SBUBaseChannelSettingsViewModel {
    // MARK: - Logic properties (Public)
    public weak var delegate: SBUOpenChannelSettingsViewModelDelegate? {
        get { self.baseDelegate as? SBUOpenChannelSettingsViewModelDelegate }
        set { self.baseDelegate = newValue }
    }
    
    // MARK: SwiftUI (Internal)
    var delegates: WeakDelegateStorage<SBUOpenChannelSettingsViewModelDelegate> {
        let computedDelegates = WeakDelegateStorage<SBUOpenChannelSettingsViewModelDelegate>()
        self.baseDelegates.allKeyValuePairs().forEach { key, value in
            if let delegate = value as? SBUOpenChannelSettingsViewModelDelegate {
                computedDelegates.addDelegate(delegate, type: key)
            }
        }
        return computedDelegates
    }
    
    // MARK: - LifeCycle
    required public init(
        channel: BaseChannel? = nil,
        channelURL: String? = nil,
        delegate: SBUOpenChannelSettingsViewModelDelegate? = nil
    ) {
        super.init()
        self.commonDelegate = delegate
        
        self.delegate = delegate
        self.baseDelegates.addDelegate(delegate, type: .uikit)
        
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
        self.initializeAndLoad(channelURL: channelURL)
    }
    
    func initializeAndLoad(channelURL: String) {
        self.channelURL = channelURL
        self.loadChannel(channelURL: channelURL)
    }
    
    deinit {
        SendbirdChat.removeChannelDelegate(
            forIdentifier: "\(SBUConstant.openChannelDelegateIdentifier).\(self.description)"
        )
    }
    
    // MARK: - Channel related
    public override func loadChannel(channelURL: String?) {
        guard let channelURL = channelURL else { return }
        self.loadChannel(channelURL: channelURL, type: .open)
    }
    
    public override func updateChannel(channelName: String? = nil, coverImage: UIImage? = nil) {
        let channelParams = OpenChannelUpdateParams()
        
        channelParams.name = channelName
        
        if let coverImage = coverImage {
            channelParams.coverImage = coverImage.jpegData(compressionQuality: 0.5)
        } else {
            channelParams.coverURL = self.channel?.coverURL
        }
        
        SBUGlobalCustomParams.openChannelParamsUpdateBuilder?(channelParams)

        self.updateChannel(params: channelParams)
    }
    
    /// Updates the channel with channelParams.
    ///
    /// You can update a channel by setting various properties of ChannelParams.
    /// - Parameters:
    ///   - params: `OpenChannelParams` class object
    public func updateChannel(params: OpenChannelUpdateParams) {
        guard let openChannel = self.channel as? OpenChannel else { return }
        
        Log.info("[Request] Channel update")
        self.delegates.forEach {
            $0.shouldUpdateLoadingState(true)
        }
        
        openChannel.update(params: params) { [weak self] channel, error in
            guard let self = self else { return }
            
            // 성공, 실패 모두 main을 먼저 거친 뒤 Chat 콜백 큐에서 알린다. 길이 같아야 앞선 수정 결과가 main을 기다리는 사이
            // 다음 결과가 와도 develop처럼 결과가 온 순서대로 알린다. main에서 불리면 바로 실행된다.
            if let error = error {
                Thread.notifyOnCallbackQueueAfterMain { [self] in
                    self.delegates.forEach {
                        $0.didReceiveError(error, isBlocker: false)
                    }
                    self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
                }
                return
            }
            guard let channel = channel else {
                Thread.notifyOnCallbackQueueAfterMain { [self] in
                    self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
                }
                return
            }
            // main이 화면을 그리며 channel을 읽으므로 대입은 main에서 하고, 채널 변경 알림과 로딩 해제는 develop처럼 콜백 큐에서 보낸다.
            Thread.executeOnMainThenNotifyOnCallbackQueue({ [self] in
                self.channel = channel
                return true
            }, notify: { [self] in
                let context = MessageContext(source: .eventChannelChanged, sendingStatus: .succeeded)
                self.delegates.forEach {
                    $0.baseChannelSettingsViewModel(
                        self,
                        didChangeChannel: channel,
                        withContext: context
                    )
                }
                self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
            })
        }
    }
    
    /// Deletes the channel.
    public func deleteChannel() {
        guard let openChannel = self.channel as? OpenChannel else { return }
        
        self.delegates.forEach {
            $0.shouldUpdateLoadingState(true)
        }
        
        openChannel.delete { [weak self] error in
            guard let self = self else { return }
            
            // 수정 결과처럼 main을 거친 뒤 Chat 콜백 큐에서 알린다(결과가 온 순서 유지). 응답 하나의 알림은 콜백 큐 블록
            // 하나로 develop 순서대로 보내 동시 실행 큐에서도 겹치지 않는다. main에서 불리면 바로 실행된다.
            if let error = error {
                Thread.notifyOnCallbackQueueAfterMain { [self] in
                    self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
                    self.delegates.forEach { $0.didReceiveError(error) }
                }
                return
            }
            
            // main(기본 콜백 큐)이면 develop처럼 로딩 해제, channel 비우기, 삭제 알림 순으로 바로 한다.
            guard !Thread.isMainThread else {
                self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
                self.channel = nil
                self.delegates.forEach { $0.openChannelSettingsViewModel(self, didDeleteChannel: openChannel) }
                return
            }
            
            // main 밖이면 channel 비우기는 main에서 하고, 로딩 해제와 삭제 알림은 콜백 큐 블록 하나로 보낸다(알림 안에서 channel은 nil).
            Thread.executeOnMainThenNotifyOnCallbackQueue({ [self] in
                self.channel = nil
                return true
            }, notify: { [self] in
                self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
                self.delegates.forEach { $0.openChannelSettingsViewModel(self, didDeleteChannel: openChannel) }
            })
        }
    }
}

// MARK: OpenChannelDelegate
extension SBUOpenChannelSettingsViewModel: OpenChannelDelegate {
    open func channel(_ channel: OpenChannel, userDidEnter user: User) {
        self.notifyEventIfCurrentChannel(channel.channelURL) { [weak self] in
            guard let self = self else { return }
            let context = MessageContext(source: .eventChannelChanged, sendingStatus: .succeeded)
            self.baseDelegates.forEach {
                $0.baseChannelSettingsViewModel(
                    self,
                    didChangeChannel: channel,
                    withContext: context
                )
            }
        }
    }
    
    open func channel(_ channel: OpenChannel, userDidExit user: User) {
        self.notifyEventIfCurrentChannel(channel.channelURL) { [weak self] in
            guard let self = self else { return }
            let context = MessageContext(source: .eventChannelChanged, sendingStatus: .succeeded)
            self.baseDelegates.forEach {
                $0.baseChannelSettingsViewModel(
                    self,
                    didChangeChannel: channel,
                    withContext: context
                )
            }
        }
    }
}
