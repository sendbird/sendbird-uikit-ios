//
//  SBUBaseChannelSettingsViewModel.swift
//  SendbirdUIKit
//
//  Created by Tez Park on 2021/09/22.
//  Copyright © 2021 Sendbird, Inc. All rights reserved.
//

import UIKit
import SendbirdChatSDK

public protocol SBUBaseChannelSettingsViewModelDelegate: SBUCommonViewModelDelegate {
    /// Called when the context of channel has been changed.
    func baseChannelSettingsViewModel(
        _ viewModel: SBUBaseChannelSettingsViewModel,
        didChangeChannel channel: BaseChannel?,
        withContext context: MessageContext
    )
    
    /// Called when the channel settings should dismiss
    /// - Parameters:
    ///   - viewModel: `SBUBaseChannelSettingsViewModel` object
    ///   - channel: channel object. If you want to move to the channel view, put the channel object or empty the channel object to go to the channel list.
    func baseChannelSettingsViewModel(
        _ viewModel: SBUBaseChannelSettingsViewModel,
        shouldDismissForChannelSettings channel: BaseChannel?
    )
}

open class SBUBaseChannelSettingsViewModel: SBUBaseViewModel {
    
    // MARK: - Logic properties (Public)
    public internal(set) var channel: BaseChannel?
    public internal(set) var channelURL: String?
    
    public var isOperator: Bool {
        if let groupChannel = self.channel as? GroupChannel {
            return groupChannel.myRole == .operator
        } else if let openChannel = self.channel as? OpenChannel {
            guard let userId = SBUGlobals.currentUser?.userId else { return false }
            return openChannel.isOperator(userId: userId)
        }
        return false
    }
    
    // MARK: - Logic properties (Private)
    weak var baseDelegate: SBUBaseChannelSettingsViewModelDelegate?
    var baseDelegates = WeakDelegateStorage<SBUBaseChannelSettingsViewModelDelegate>()
    
    override public init() {
        super.init()
    }
    
    deinit {
        self.baseDelegate = nil
    }
    
    // MARK: - Channel related
    
    /// This function loads channel information.
    /// - Parameter channelURL: channel url
    public func loadChannel(channelURL: String) { }
    
    /// This function loads channel information.
    /// - Parameters:
    ///   - channelURL: channel url
    ///   - type: channel type
    public func loadChannel(channelURL: String, type: ChannelType) {
        self.baseDelegates.forEach { $0.shouldUpdateLoadingState(true) }
        
        // 이 VM이 Chat 콜백에서 보내는 알림은 모두 main을 한 번 거친 뒤 Chat 콜백 큐에서 보낸다(성공, 실패, 채널 이벤트 모두).
        // 길이 같아야 콜백 큐를 main 밖으로 바꾼 앱에서도 develop처럼 응답이 온 순서대로 알린다. main에서 불리면 바로 실행된다.
        // 응답 하나의 알림은 콜백 큐 블록 하나로 develop 순서대로 보낸다. 동시 실행 큐를 쓰는 앱에서도 겹치거나 뒤집히지 않는다.
        SendbirdUI.connectIfNeeded { [weak self] _, error in
            guard let self = self else { return }
            
            if let error = error {
                Thread.notifyOnCallbackQueueAfterMain { [self] in
                    self.baseDelegates.forEach { $0.didReceiveError(error, isBlocker: false) }
                    self.baseDelegates.forEach { $0.shouldUpdateLoadingState(false) }
                }
            } else {
                // develop처럼 채널 조회를 시작한 뒤 로딩을 푼다. 조회 결과는 따로 오는 응답이다.
                defer {
                    Thread.notifyOnCallbackQueueAfterMain { [self] in
                        self.baseDelegates.forEach { $0.shouldUpdateLoadingState(false) }
                    }
                }

                let completionHandler: ((BaseChannel?, SBError?) -> Void) = { [weak self] channel, error in
                    
                    guard let self = self else { return }
                    
                    if let error = error {
                        Thread.notifyOnCallbackQueueAfterMain { [self] in
                            self.baseDelegates.forEach { $0.didReceiveError(error, isBlocker: false) }
                        }
                    } else if let channel = channel {
                        // main이 화면을 그리며 channel을 읽으므로 대입은 main에서 하고, 채널 변경 알림은 develop처럼 콜백 큐에서 보낸다.
                        Thread.executeOnMainThenNotifyOnCallbackQueue({ [self] in
                            self.channel = channel
                            return true
                        }, notify: { [self] in
                            let context = MessageContext(source: .eventChannelChanged, sendingStatus: .succeeded)
                            self.baseDelegates.forEach { $0.baseChannelSettingsViewModel(
                                self,
                                didChangeChannel: channel,
                                withContext: context
                            ) }
                        })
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
    
    /// Used to update the channel name or cover image. `channelName` and` coverImage` are used for updating only the set values.
    /// - Parameters:
    ///   - channelName: Channel name to update
    ///   - coverImage: Cover image to update
    public func updateChannel(channelName: String? = nil, coverImage: UIImage? = nil) { }
}

// MARK: - BaseChannelDelegate
extension SBUBaseChannelSettingsViewModel: BaseChannelDelegate {
    /// 채널 이벤트가 이 화면 채널의 것인지 main에서 판정하고, 맞으면 Chat 콜백 큐에서 알린다.
    /// 이 VM의 응답(main 작업 뒤 콜백 큐 알림)과 같은 길이라 콜백 큐 알림이 도착 순서대로 나간다. main에서 불리면 바로 실행된다.
    func notifyEventIfCurrentChannel(_ channelURL: String, notify: @escaping () -> Void) {
        Thread.executeOnMainThenNotifyOnCallbackQueue({ [weak self] in
            self?.channelURL == channelURL
        }, notify: notify)
    }
    
    public func channelWasChanged(_ channel: BaseChannel) {
        self.notifyEventIfCurrentChannel(channel.channelURL) { [weak self] in
            guard let self = self else { return }
            let context = MessageContext(source: .eventChannelChanged, sendingStatus: .succeeded)
            self.baseDelegates.forEach { $0.baseChannelSettingsViewModel(
                self,
                didChangeChannel: channel,
                withContext: context
            ) }
        }
    }
    open func channelDidUpdateOperators(_ channel: BaseChannel) {
        // 운영자 여부는 channel 대입(채널 조회, 수정 결과)과 같은 main에서 읽는다.
        // 화면 닫기 알림은 develop처럼 Chat 콜백 큐에서 보낸다. main에서 불리면 둘 다 바로 실행된다.
        var dismissedChannel: BaseChannel?
        Thread.executeOnMainThenNotifyOnCallbackQueue({ [weak self] in
            guard let self = self, self.channelURL == channel.channelURL else { return false }
            if let channel = self.channel as? GroupChannel {
                guard channel.myRole != .operator else { return false }
                dismissedChannel = channel
                return true
            } else if let channel = self.channel as? OpenChannel {
                let userId = SBUGlobals.currentUser?.userId ?? ""
                guard !channel.isOperator(userId: userId) else { return false }
                dismissedChannel = channel
                return true
            }
            return false
        }, notify: { [weak self] in
            guard let self = self else { return }
            self.baseDelegates.forEach {
                $0.baseChannelSettingsViewModel(self, shouldDismissForChannelSettings: dismissedChannel)
            }
        })
    }
    
    public func channel(_ channel: BaseChannel, userWasBanned user: RestrictedUser) {
        guard let userId = SBUGlobals.currentUser?.userId,
              user.userId == userId else { return }
        
        self.notifyEventIfCurrentChannel(channel.channelURL) { [weak self] in
            guard let self = self else { return }
            self.baseDelegates.forEach { $0.baseChannelSettingsViewModel(self, shouldDismissForChannelSettings: nil) }
        }
    }
    
    public func channelWasDeleted(_ channelURL: String, channelType: ChannelType) {
        self.notifyEventIfCurrentChannel(channelURL) { [weak self] in
            guard let self = self else { return }
            self.baseDelegates.forEach { $0.baseChannelSettingsViewModel(self, shouldDismissForChannelSettings: nil) }
        }
    }
}
