//
//  SBUOpenChannelListViewModel.swift
//  SendbirdUIKit
//
//  Created by Tez Park on 2022/08/21.
//  Copyright © 2022 Sendbird, Inc. All rights reserved.
//

import UIKit
import SendbirdChatSDK

public protocol SBUOpenChannelListViewModelDelegate: SBUBaseChannelListViewModelDelegate {
    /// Called when the channe list has been changed.
    /// - Parameters:
    ///    - viewModel: `SBUOpenChannelListViewModel` object.
    ///    - channels: The changed channels.
    ///    - needsToReload: If it's `true`, it needs to reload the view.
    func openChannelListViewModel(
        _ viewModel: SBUOpenChannelListViewModel,
        didChangeChannelList channels: [OpenChannel]?,
        needsToReload: Bool
    )
    
    /// Called when a specific channel has been updated.
    /// - Parameters:
    ///    - viewModel: `SBUOpenChannelListViewModel` object.
    ///    - channel: The updated channel.
    func openChannelListViewModel(
        _ viewModel: SBUOpenChannelListViewModel,
        didUpdateChannel channel: OpenChannel
    )
}

open class SBUOpenChannelListViewModel: SBUBaseChannelListViewModel {
    // MARK: - Constants
    static let channelLoadLimit: UInt = 20
    
    // MARK: - Property (Public)
    @SBUAtomic public private(set) var channelList: [OpenChannel] = []
    
    /// This is a query used to get a list of channels. Only getter is provided, please use initialization function to set query directly.
    /// - note: For query properties, see `OpenChannelListQuery` class.
    /// - Since: 1.0.11
    public private(set) var channelListQuery: OpenChannelListQuery?
    /// 페이지 요청을 시작할 때마다 오른다. 콜백 큐에서 목록과 로딩 종료를 알리기 직전에, 그 사이 새 요청이 시작됐는지 가른다.
    @SBUAtomic private var pageRequestCount = 0
    /// 목록이 바뀔 때마다(정렬, `reset()`) 오른다. 콜백 큐에서 목록을 알리기 직전에, 그 사이 목록이 다시 바뀌었는지 가른다.
    /// 바뀌었으면 옛 사본은 알리지 않는다. 뒤의 변경이 자기 사본을 알린다.
    @SBUAtomic private var listVersion = 0
    /// 목록 다시 그리기(`needsToReload: true`)를 요청한 변경이 아직 알리지 않았는지. 옛 알림을 건너뛸 때 뒤 알림이 이어받는다.
    /// main 에서 켜고 알릴 때(콜백 큐 또는 main) 끈다. `reloadLock`으로 지킨다.
    private let reloadLock = NSLock()
    private var undeliveredReload = false
    
    // MARK: - Property (private)
    private weak var delegate: SBUOpenChannelListViewModelDelegate? {
        get { self.baseDelegate as? SBUOpenChannelListViewModelDelegate }
        set { self.baseDelegate = newValue }
    }
    private var customizedChannelListQuery: OpenChannelListQuery?
    
    // MARK: SwiftUI (Internal)
    var delegates: WeakDelegateStorage<SBUOpenChannelListViewModelDelegate> {
        let computedDelegates = WeakDelegateStorage<SBUOpenChannelListViewModelDelegate>()
        self.baseDelegates.allKeyValuePairs().forEach { key, value in
            if let delegate = value as? SBUOpenChannelListViewModelDelegate {
                computedDelegates.addDelegate(delegate, type: key)
            }
        }
        return computedDelegates
    }
    
    // MARK: - Life Cycle
    
    /// This function initializes the ViewModel.
    /// - Parameters:
    ///   - delegate: This is used to receive events that occur in the view model
    ///   - channelListQuery: This is used to use customized channelListQuery.
    required public init(
        delegate: SBUOpenChannelListViewModelDelegate?,
        channelListQuery: OpenChannelListQuery?
    ) {
        super.init(delegate: delegate)
        self.commonDelegate = delegate
        
        self.baseDelegates.addDelegate(delegate, type: .uikit)
        
        self.customizedChannelListQuery = channelListQuery
        
        SendbirdChat.addChannelDelegate(
            self,
            identifier: "\(SBUConstant.openChannelDelegateIdentifier).\(self.description)"
        )
        
        self.initChannelList()
    }
    
    func initializeAndLoad(channelListQuery: OpenChannelListQuery?) {
        if let channelListQuery { self.customizedChannelListQuery = channelListQuery }
        self.initChannelList()
    }
    
    deinit {
        self.reset()
        
        SendbirdChat.removeChannelDelegate(
            forIdentifier: "\(SBUConstant.openChannelDelegateIdentifier).\(self.description)"
        )
    }
    
    // MARK: - List handling
    
    /// This function initialize the channel list. the channel list will reset.
    public override func initChannelList() {
        super.initChannelList()
    }
    
    /// This function loads the channel list. If the reset value is `true`, the channel list will reset.
    /// - Parameter reset: To reset the channel list
    public override func loadNextChannelList(reset: Bool) {
        super.loadNextChannelList(reset: reset)
        
        guard !self.isLoading else { return }
        // 다 받은 쿼리에서 다음 페이지를 부르면(목록 끝 스크롤) 요청도 로딩 알림도 보내지 않는다.
        // develop 은 켰다 바로 껐다. 그 사이 다른 화면이 켠 공용 로딩 표시를, 대기 중인 앞 응답의 로딩 종료가 끄지 않게 한다.
        if !reset, let query = self.channelListQuery, !self.hasNextChannelPage(query) { return }
        // 로딩 시작을 알리기 전에 로딩 표시의 주인을 이 호출로 바꾼다. 대기 중인 앞 응답이 이 로딩을 끄지 않게 한다.
        // 요청 없이 끝나면 아래에서 요청 번호를 되돌리고 로딩을 직접 끝낸다.
        let previousRequestCount = self.pageRequestCount
        self.pageRequestCount += 1
        self.setLoading(true, false)
        
        if reset {
            self.reset()
        }
        
        if self.channelListQuery == nil {
            if let query = self.customizedChannelListQuery?.copy() as? OpenChannelListQuery {
                self.channelListQuery = query
            } else {
                let params = OpenChannelListQueryParams()
                params.limit = SBUOpenChannelListViewModel.channelLoadLimit
                self.channelListQuery = OpenChannel.createOpenChannelListQuery(params: params)
            }
        }
        guard self.hasNextChannelPage(self.channelListQuery) else {
            // 요청을 보내지 않았으니 대기 중인 앞 응답이 자기 로딩 종료를 알리게 한다.
            // 로딩 종료 알림 안에서 새 요청을 시작할 수 있어 그 전에 되돌린다.
            self.pageRequestCount = previousRequestCount
            self.setLoading(false, false)
            return
        }
        
        let query = self.channelListQuery
        self.requestChannelPage(query, completionHandler: { [weak self] channels, error in
            // 페이지 응답은 Chat 콜백 큐에서 온다. 목록 반영과 로딩 상태는 main에서 바꾼다.
            // 목록 알림과 로딩 종료 알림은 고객이 override 하는 지점이라 develop처럼 Chat 콜백 큐에서 이 순서로 보낸다.
            // 오류 알림은 develop처럼 main에서 보낸다.
            // 로딩은 이 요청이 잡은 것이라 늘 푼다(로딩 중에는 새 요청이 시작되지 않는다).
            // 그 사이 목록을 초기화했으면(query 교체) 옛 응답으로 목록을 다시 채우지 않는다.
            var changedList: [OpenChannel]?
            var checkedRequestCount = 0
            var checkedListVersion = 0
            Thread.executeOnMainThenNotifyOnCallbackQueue({ [weak self] in
                guard let self = self else { return false }
                checkedRequestCount = self.pageRequestCount
                self.isLoading = false
                
                if let error = error {
                    guard query === self.channelListQuery else { return true }
                    // develop처럼 오류는 다음 main 차례에 알린다(기본 큐에서 응답 안에서 바로 알리지 않는다).
                    // 그 사이 로딩 종료 알림을 받은 화면이 새로 고침을 시작했으면 옛 오류로 새 요청을 지우지 않게 알리지 않는다.
                    let requestCount = checkedRequestCount
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self, query === self.channelListQuery, requestCount == self.pageRequestCount else { return }
                        self.delegates.forEach {
                            $0.didReceiveError(error, isBlocker: true)
                        }
                    }
                    return true
                }
                
                guard query === self.channelListQuery else { return true }
                Log.info("[Response] \(channels?.count ?? 0) channels")
                changedList = self.applyUpsert(channels)
                checkedListVersion = self.listVersion
                self.markReloadRequested(true)
                return true
            }, notify: { [weak self] in
                guard let self = self else { return }
                // 그 사이 목록이 다시 바뀌었으면(비우기, 새로 고침, 이벤트) 옛 목록은 알리지 않는다.
                if let changedList = changedList, checkedListVersion == self.listVersion {
                    self.notifyChannelListChanged(changedList, needReload: true)
                }
                // 그 사이(목록 알림 안 포함) 새 요청을 보냈으면 그 요청의 로딩 표시를 끄지 않는다.
                guard checkedRequestCount == self.pageRequestCount else { return }
                self.delegates.forEach { $0.shouldUpdateLoadingState(false) }
            })
        })
    }
    
    /// This function updates the channels.
    ///
    /// It is updated only if the channels already exist in the list, and if not, it is ignored.
    /// And, after updating the channels, a function to sort the channel list is called.
    /// - Parameters:
    ///   - channels: Channel array to update
    ///   - needReload: If set to `true`, the tableview will be call reloadData.
    public func updateChannels(_ channels: [OpenChannel]?, needReload: Bool) {
        guard let channels = channels else { return }
        
        // 채널 이벤트는 Chat 콜백 큐에서 온다. index 찾기와 지우기를 main의 목록 비우기(새로 고침)와 겹치지 않게 main에서 한다.
        // 목록 알림은 develop처럼 Chat 콜백 큐에서 보낸다. main에서 불리면 develop처럼 바로 바꾸고 알린다.
        self.changeChannelListOnMain(needReload: needReload) { viewModel in
            for channel in channels {
                guard let index = viewModel.channelList.firstIndex(of: channel) else { continue }
                viewModel.channelList.append(viewModel.channelList.remove(at: index))
            }
        }
    }
    
    /// `change`로 목록을 바꾸고 정렬하는 일은 main에서, 목록 알림은 Chat 콜백 큐에서 한다. main에서 불리면 둘 다 바로 실행된다.
    /// 알림이 콜백 큐에서 기다리는 사이 목록이 다시 바뀌었으면(비우기, 다른 변경) 옛 목록은 알리지 않는다.
    private func changeChannelListOnMain(needReload: Bool, _ change: @escaping (SBUOpenChannelListViewModel) -> Void) {
        var changedList: [OpenChannel] = []
        var checkedListVersion = 0
        Thread.executeOnMainThenNotifyOnCallbackQueue({ [weak self] in
            guard let self = self else { return false }
            change(self)
            changedList = self.sortChannelListWithoutNotifying()
            checkedListVersion = self.listVersion
            self.markReloadRequested(needReload)
            return true
        }, notify: { [weak self] in
            guard let self = self, checkedListVersion == self.listVersion else { return }
            self.notifyChannelListChanged(changedList, needReload: needReload)
        })
    }
    
    /// 다음 페이지가 남았는지. `OpenChannelListQuery.hasNext` 가 final 이라 테스트가 다 받은 쿼리를 흉내 내도록 따로 둔다.
    func hasNextChannelPage(_ query: OpenChannelListQuery?) -> Bool {
        query?.hasNext == true
    }
    
    /// 페이지 요청을 보낸다. 응답은 Chat 콜백 큐에서 온다.
    /// `OpenChannelListQuery` 가 final 이라, 테스트가 응답을 보낼 큐와 순서를 정하도록 요청만 따로 둔다.
    func requestChannelPage(_ query: OpenChannelListQuery?, completionHandler: @escaping ([OpenChannel]?, SBError?) -> Void) {
        query?.loadNextPage(completionHandler: completionHandler)
    }
    
    /// This function upserts the channels.
    ///
    /// If the channels are already in the list, it is updated, otherwise it is inserted.
    /// And, after upserting the channels, a function to sort the channel list is called.
    /// - Parameters:
    ///   - channels: Channel array to upsert
    ///   - needReload: If set to `true`, the tableview will be call reloadData.
    public func upsertChannels(_ channels: [OpenChannel]?, needReload: Bool) {
        // 채널 이벤트는 Chat 콜백 큐에서 온다. index 찾기와 지우기를 main의 목록 비우기(새로 고침)와 겹치지 않게 main에서 한다.
        // 목록 알림은 develop처럼 Chat 콜백 큐에서 보낸다. main에서 불리면 develop처럼 바로 바꾸고 알린다.
        // 알림이 콜백 큐에서 기다리는 사이 목록이 다시 바뀌었으면(비우기, 다른 변경) 옛 목록은 알리지 않는다.
        var changedList: [OpenChannel] = []
        var checkedListVersion = 0
        Thread.executeOnMainThenNotifyOnCallbackQueue({ [weak self] in
            guard let self = self else { return false }
            changedList = self.applyUpsert(channels)
            checkedListVersion = self.listVersion
            self.markReloadRequested(needReload)
            return true
        }, notify: { [weak self] in
            guard let self = self, checkedListVersion == self.listVersion else { return }
            self.notifyChannelListChanged(changedList, needReload: needReload)
        })
    }
    
    /// 채널을 넣거나 갱신하고 정렬한 목록을 돌려준다. 알리지 않는다. main에서만 부른다.
    private func applyUpsert(_ channels: [OpenChannel]?) -> [OpenChannel] {
        channels?.forEach { channel in
            guard let index = self.channelList.firstIndex(
                where: { $0.channelURL == channel.channelURL }
            ) else {
                self.channelList.append(channel)
                return
            }
            
            self.channelList.append(self.channelList.remove(at: index))
        }
        
        return self.sortChannelListWithoutNotifying()
    }
    
    /// This function deletes the channels using the channel urls.
    /// - Parameters:
    ///   - channelURLs: Channel url array to delete
    ///   - needReload: If set to `true`, the tableview will be call reloadData.
    public func deleteChannels(channelURLs: [String]?, needReload: Bool) {
        guard let channelURLs = channelURLs else { return }
        
        // 채널 삭제 이벤트는 Chat 콜백 큐에서 온다. index 찾기와 지우기를 main의 목록 비우기(새로 고침)와 겹치지 않게 main에서 한다.
        // 목록 알림은 develop처럼 Chat 콜백 큐에서 보낸다. main에서 불리면 develop처럼 바로 바꾸고 알린다.
        self.changeChannelListOnMain(needReload: needReload) { viewModel in
            var toBeDeleteIndexes: [Int] = []
            
            for channelURL in channelURLs {
                // 같은 URL 이 두 번 들어오면 같은 index 를 두 번 지우게 되므로 한 번만 담는다.
                if let index = viewModel.channelList.firstIndex(where: { $0.channelURL == channelURL }),
                   toBeDeleteIndexes.contains(index) == false {
                    toBeDeleteIndexes.append(index)
                }
            }
            
            // for remove from last
            let sortedIndexes = toBeDeleteIndexes.sorted().reversed()
            
            for toBeDeleteIdx in sortedIndexes {
                viewModel.channelList.remove(at: toBeDeleteIdx)
            }
        }
    }
    
    /// This function sorts the channel lists.
    /// - Parameter needReload: If set to `true`, the tableview will be call reloadData.
    public func sortChannelList(needReload: Bool) {
        let sortedChannelList = self.sortChannelListWithoutNotifying()
        self.notifyChannelListChanged(sortedChannelList, needReload: needReload)
    }
    
    /// 목록을 정렬하고 중복을 뺀 뒤 그 목록을 돌려준다. 알리지 않는다.
    private func sortChannelListWithoutNotifying() -> [OpenChannel] {
        let sortedChannelList = self.channelList
            .sorted(by: { (lhs: OpenChannel, rhs: OpenChannel) -> Bool in
                return lhs.createdAt > rhs.createdAt
            })
        
        self.channelList = sortedChannelList.sbu_unique()
        self.listVersion += 1
        return self.channelList
    }
    
    /// 목록 알림. 알릴 때의 목록이 아니라 바꾼 직후의 목록을 넘긴다(콜백 큐에서 보낼 때 main의 목록을 읽지 않는다).
    /// 건너뛴 옛 알림이 다시 그리기를 요청했으면 이 알림이 이어받는다.
    private func notifyChannelListChanged(_ channels: [OpenChannel], needReload: Bool) {
        self.reloadLock.lock()
        let reload = needReload || self.undeliveredReload
        self.undeliveredReload = false
        self.reloadLock.unlock()
        self.delegates.forEach {
            $0.openChannelListViewModel(
                self,
                didChangeChannelList: channels,
                needsToReload: reload
            )
        }
    }
    
    /// 목록을 바꾼 main 작업이 다시 그리기를 요청했음을 적는다. 알림이 건너뛰어져도 뒤 알림이 이어받는다.
    private func markReloadRequested(_ needReload: Bool) {
        guard needReload else { return }
        self.reloadLock.lock()
        self.undeliveredReload = true
        self.reloadLock.unlock()
    }
    
    /// This function resets channelList
    public override func reset() {
        super.reset()
        
        self.listVersion += 1
        self.channelList = []
        self.channelListQuery = nil
        
        // Celine TODO: do we need reset() at all?
        #if SWIFTUI
        // Celine TODO: need to call this method only for swiftUIDelegate.
        self.delegates.forEach {
            $0.openChannelListViewModel(
                self,
                didChangeChannelList: self.channelList,
                needsToReload: false
            )
        }
        #endif
    }
    
    // MARK: - Common
    
    /// This is used to check the loading status and control loading indicator.
    /// - Parameters:
    ///   - loadingState: Set to true when the list is loading.
    ///   - showIndicator: If true, the loading indicator is started, and if false, the indicator is stopped.
    private func setLoading(_ loadingState: Bool, _ showIndicator: Bool) {
        self.isLoading = loadingState
        
        self.delegates.forEach {
            $0.shouldUpdateLoadingState(isLoading)
        }
    }
}

// MARK: - ChannelDelegate : Please do not use it.
extension SBUOpenChannelListViewModel: OpenChannelDelegate {
    open func channelWasChanged(_ channel: BaseChannel) {
        guard let openChannel = channel as? OpenChannel else { return }
        self.upsertChannels([openChannel], needReload: true)
    }
    
    open func channel(_ channel: BaseChannel, didUpdate message: BaseMessage) {
        guard let openChannel = channel as? OpenChannel else { return }
        self.upsertChannels([openChannel], needReload: true)
    }
    
    open func channelWasFrozen(_ channel: BaseChannel) {
        guard let openChannel = channel as? OpenChannel else { return }
        self.upsertChannels([openChannel], needReload: true)
    }
    
    open func channelWasUnfrozen(_ channel: BaseChannel) {
        guard let openChannel = channel as? OpenChannel else { return }
        self.upsertChannels([openChannel], needReload: true)
    }

    open func channel(_ sender: OpenChannel, userDidExit user: User) {
        self.upsertChannels([sender], needReload: true)
    }
    
    open func channel(_ sender: OpenChannel, userDidEnter user: User) {
        self.upsertChannels([sender], needReload: true)
    }
    
    open func channelWasDeleted(_ channelURL: String, channelType: ChannelType) {
        guard channelType == .open else { return }
        Log.info("Channel was deleted")
        self.deleteChannels(channelURLs: [channelURL], needReload: true)
    }
}
