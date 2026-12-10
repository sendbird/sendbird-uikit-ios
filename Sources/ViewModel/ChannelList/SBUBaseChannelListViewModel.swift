//
//  SBUBaseChannelListViewModel.swift
//  SendbirdUIKit
//
//  Created by Tez Park on 2022/08/21.
//  Copyright © 2022 Sendbird, Inc. All rights reserved.
//

import UIKit
import SendbirdChatSDK

public protocol SBUBaseChannelListViewModelDelegate: SBUCommonViewModelDelegate {}

open class SBUBaseChannelListViewModel: SBUBaseViewModel {
    
    // MARK: - Property (private)
    weak var baseDelegate: SBUBaseChannelListViewModelDelegate?
    
    // MARK: SwiftUI (Internal)
    var baseDelegates = WeakDelegateStorage<SBUBaseChannelListViewModelDelegate>()
    
    var isLoading = false
    
    // MARK: - Life Cycle
    
    /// This function initializes the ViewModel.
    /// - Parameters:
    ///   - delegate: This is used to receive events that occur in the view model
    ///   - channelListQuery: This is used to use customized channelListQuery.
    public init(
        delegate: SBUBaseChannelListViewModelDelegate?
    ) {
        self.baseDelegate = delegate
        self.baseDelegates.addDelegate(delegate, type: .uikit)
        
        super.init()
        
        SendbirdChat.addConnectionDelegate(
            self,
            identifier: "\(SBUConstant.connectionDelegateIdentifier).\(self.description)"
        )
    }
    
    deinit {
        self.reset()
        SendbirdChat.removeConnectionDelegate(
            forIdentifier: "\(SBUConstant.connectionDelegateIdentifier).\(self.description)"
        )
    }
    
    // MARK: - List handling
    
    /// This function initialize the channel list. the channel list will reset.
    public func initChannelList() {
        Log.info("[Request] Next channel List")
        SendbirdUI.connectIfNeeded { [weak self] _, error in
            if let error = error {
                self?.baseDelegates.forEach {
                    $0.didReceiveError(error, isBlocker: true)
                }
                return
            }
            
            self?.baseDelegates.forEach {
                $0.connectionStateDidChange(true)
            }
            
            // 연결이 안 된 채 열면 이 completion은 Chat 콜백 큐에서 온다. 목록 비우기와 첫 페이지 시작(채널 목록, collection 교체)은 main에서 한다.
            Thread.executeOnMain { [weak self] in
                self?.loadNextChannelList(reset: true)
            }
        }
    }
    
    /// This function loads the channel list. If the reset value is `true`, the channel list will reset.
    /// - Parameter reset: To reset the channel list
    public func loadNextChannelList(reset: Bool) {
        Log.info("[Request] Next channel List")
    }
    
    /// This function resets channelList
    public func reset() {}
    
    // MARK: - SDK Relations
    
    // MARK: - Common
    
    /// This is used to check the loading status and control loading indicator.
    /// - Parameters:
    ///   - loadingState: Set to true when the list is loading.
    ///   - showIndicator: If true, the loading indicator is started, and if false, the indicator is stopped.
    private func setLoading(_ loadingState: Bool, _ showIndicator: Bool) {
        self.isLoading = loadingState
        
        self.baseDelegates.forEach { $0.shouldUpdateLoadingState(showIndicator) }
    }
}

// MARK: ConnectionDelegate
extension SBUBaseChannelListViewModel {
    open override func didSucceedReconnection() {
        Log.info("Did succeed reconnection")
        
        super.didSucceedReconnection()
        
        SendbirdUI.updateUserInfo { error in
            if let error = error {
                Log.error("[Failed] Update user info: \(error.localizedDescription)")
            }
        }
        
        self.baseDelegates.forEach {
            $0.connectionStateDidChange(true)
        }
    }
}
