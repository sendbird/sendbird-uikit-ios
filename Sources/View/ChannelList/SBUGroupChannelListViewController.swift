//
//  SBUGroupChannelListViewController.swift
//  SendbirdUIKit
//
//  Created by Tez Park on 03/02/2020.
//  Copyright © 2020 Sendbird, Inc. All rights reserved.
//

import UIKit
import SendbirdChatSDK
#if SWIFTUI
import SwiftUI
#endif

#if SWIFTUI
// MARK: GroupChannelListViewEventDelegate
/// A delegate that propagates events from ``SBUGroupChannelListViewController`` to ``GroupChannelListView``.
protocol GroupChannelListViewEventDelegate: AnyObject {
    func groupChannelListView(didSelectRowAt indexPath: IndexPath)
    func groupChannelListView(didSelectLeaveFrom channel: GroupChannel)
    func groupChannelListView(didChangePushTriggerOption channel: GroupChannel)
}
#endif

@objcMembers
open class SBUGroupChannelListViewController: SBUBaseChannelListViewController, SBUGroupChannelListModuleHeaderDelegate, SBUGroupChannelListModuleListDelegate, SBUGroupChannelListModuleListDataSource, SBUCreateChannelTypeSelectorDelegate, SBUGroupChannelListViewModelDelegate {
    
    // MARK: - UI Properties (Public)
    public var headerComponent: SBUGroupChannelListModule.Header? {
        get { self.baseHeaderComponent as? SBUGroupChannelListModule.Header }
        set { self.baseHeaderComponent = newValue }
    }
    public var listComponent: SBUGroupChannelListModule.List? {
        get { self.baseListComponent as? SBUGroupChannelListModule.List }
        set { self.baseListComponent = newValue }
    }
    
    @SBUThemeWrapper(theme: SBUTheme.groupChannelListTheme)
    public var theme: SBUGroupChannelListTheme

    /// The default view type is ``SBUCreateChannelTypeSelector``.
    public lazy var createChannelTypeSelector: UIView? = nil

    // MARK: - UI properties (Private)
    private lazy var defaultCreateChannelTypeSelector: SBUCreateChannelTypeSelector = {
        let view = SBUModuleSet.GroupChannelList.Common.CreateChannelTypeSelector.init(delegate: self)
        view.isHidden = true
        return view
    }()
    
    // MARK: - Logic properties (Public)
    public var viewModel: SBUGroupChannelListViewModel? {
        get { self.baseViewModel as? SBUGroupChannelListViewModel }
        set { self.baseViewModel = newValue }
    }
    
    /// This object has a list of all channels.
    public var channelList: [GroupChannel] { self.viewModel?.channelList ?? [] }
    
    /// This is a property that allows you to show the channel type selector when creating a channel. (default: `true`)
    /// - Since: 3.0.0
    public var enableCreateChannelTypeSelector: Bool = true

    // MARK: - SwiftUI
    #if SWIFTUI
    var groupChannelViewBuilder: GroupChannelViewBuilder?
    var createChannelViewBuilder: CreateGroupChannelViewBuilder?
    
    weak var swiftUIDelegate: (SBUGroupChannelListViewModelDelegate & GroupChannelListViewEventDelegate)? {
        didSet {
            self.viewModel?.baseDelegates.addDelegate(self.swiftUIDelegate, type: .swiftui)
        }
    }
    #endif
    
    // MARK: - Lifecycle
    @available(*, unavailable, renamed: "SBUGroupChannelListViewController()")
    required public init?(coder: NSCoder) {
        super.init(coder: coder)
        fatalError()
    }
    
    @available(*, unavailable, renamed: "SBUGroupChannelListViewController()")
    public override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
        fatalError()
    }
    
    /// This function initialize the class without `channelListQuery`.
    public init() {
        super.init(nibName: nil, bundle: nil)
        
        self.createViewModel(channelListQuery: nil)
        self.headerComponent = SBUModuleSet.GroupChannelListModule.HeaderComponent.init()
        self.listComponent = SBUModuleSet.GroupChannelListModule.ListComponent.init()
    }
    
    /// You can initialize the class through this function.
    /// If you have `channelListQuery`, please set it. If not set, it is used as default value.
    ///
    /// See the example below for query generation.
    /// ```
    ///     let params = GroupChannelListQueryParams()
    ///     params.includeEmptyChannel = false
    ///     params.includeFrozenChannel = true
    ///     let query = GroupChannel.createMyGroupChannelListQuery(params: params)
    ///     ...
    /// ```
    /// - Parameter channelListQuery: Your own `GroupChannelListQuery` object
    /// - Since: 1.0.11
    required public init(channelListQuery: GroupChannelListQuery? = nil) {
        super.init(nibName: nil, bundle: nil)
        Log.info("")
        
        self.createViewModel(channelListQuery: channelListQuery)
        self.headerComponent = SBUModuleSet.GroupChannelListModule.HeaderComponent.init()
        self.listComponent = SBUModuleSet.GroupChannelListModule.ListComponent.init()
    }
    
    open override func viewDidLoad() {
        super.viewDidLoad()
        self.navigationController?.sbu_setInteractivePopGestureGuard()
        self.viewModel?.initChannelList()
    }
    
    open override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        self.updateStyles()
        
        #if INSPECTION
        NotificationCenter.default.post(name: Notification.Name.bringInspectionViewToFront, object: nil)
        #endif
    }
    
    open override var preferredStatusBarStyle: UIStatusBarStyle {
        self.theme.statusBarStyle
    }
    
    deinit {
        Log.info("")
        self.viewModel = nil
        self.headerComponent = nil
        self.listComponent = nil
    }
    
    // MARK: - ViewModel
    /// Creates the view model.
    /// - Parameter channelListQuery: Customer's own `GroupChannelListQuery` object
    /// - Since: 3.0.0
    open func createViewModel(channelListQuery: GroupChannelListQuery?) {
        self.viewModel = SBUViewModelSet.GroupChannelListViewModel.init(
            delegate: self,
            channelListQuery: channelListQuery
        )
    }
    
    // MARK: - Sendbird UIKit Life cycle
    open override func setupViews() {
        // Header component
        self.headerComponent?.configure(delegate: self, theme: self.theme)
        
        // List component
        self.listComponent?.configure(delegate: self, dataSource: self, theme: self.theme)
        
        // Channel type selector
        self.loadChannelTypeSelector()
        
        super.setupViews()
    }
    
    open override func setupLayouts() {
        super.setupLayouts()
        
        if let view = self.navigationController?.view,
           let createChannelTypeSelector = self.createChannelTypeSelector {
            createChannelTypeSelector.sbu_constraint(
                equalTo: view,
                leading: 0,
                trailing: 0,
                top: 0,
                bottom: 0
            )
        }
    }
    
    open override func setupStyles() {
        self.setupNavigationBar(
            backgroundColor: self.theme.navigationBarTintColor,
            gradientBackgroundTint: self.theme.navigationBarGradientTint,
            shadowColor: self.theme.navigationBarShadowColor
        )
        
        self.headerComponent?.setupStyles(theme: self.theme)
        self.listComponent?.setupStyles(theme: self.theme)
        
        if let createChannelTypeSelector = self.createChannelTypeSelector as? SBUCreateChannelTypeSelector {
            createChannelTypeSelector.setupStyles()
        }
        
        self.view.backgroundColor = theme.backgroundColor
    }
    
    open override func updateStyles() {
        super.updateStyles()
    }
    
    // MARK: - Common
    open func loadChannelTypeSelector() {
        if SBUAvailable.isSupportSuperGroupChannel() || SBUAvailable.isSupportBroadcastChannel() {
            if self.createChannelTypeSelector == nil {
                self.createChannelTypeSelector = self.defaultCreateChannelTypeSelector
            }
            
            if let createChannelTypeSelector = self.createChannelTypeSelector {
                self.navigationController?.view.addSubview(createChannelTypeSelector)
            }
        }
    }
    
    // MARK: - Actions (Show)
    /// This is a function that shows the channelViewController.
    ///
    /// If you want to use a custom channelViewController, override it and implement it.
    /// - Parameters:
    ///   - channelURL: channel url for use in channelViewController.
    ///   - messageListParams: If there is a messageListParams set directly for use in Channel, set it up here
    open override func showChannel(channelURL: String, messageListParams: MessageListParams? = nil) {
        GroupChannel.getChannel(url: channelURL) { [weak self] channel, error in
            guard error == nil, let channel = channel else { return }

            // Chat 콜백 큐를 바꾼 앱에서는 completion이 백그라운드에서 온다. 화면 생성과 push는 main에서 한다.
            // main에서 불리면 지금처럼 바로 실행된다.
            Thread.executeOnMain {
                guard let self else { return }

                if channel.isChatNotification {
                    let channelVC = SBUViewControllerSet.ChatNotificationChannelViewController.init(
                        channel: channel,
                        notificationListParams: messageListParams,
                        displaysLocalCachedListFirst: true
                    )
                    self.navigationController?.pushViewController(channelVC, animated: true)
                } else if channel.isFeedChannel() {
                    let channelVC = SBUViewControllerSet.FeedNotificationChannelViewController.init(
                        channelURL: channelURL,
                        notificationListParams: messageListParams,
                        displaysLocalCachedListFirst: true
                    )
                    self.navigationController?.pushViewController(channelVC, animated: true)
                } else {
                    #if SWIFTUI
                    if let groupChannelViewBuilder = self.groupChannelViewBuilder {
                        let view = groupChannelViewBuilder(channelURL, nil, messageListParams)
                        // `SBUSwiftUIHostingController` hides the navigation bar, so the key
                        // function view must render its header in-content — force the internal
                        // navigation controller path regardless of window state. (SBISSUE-21868)
                        let channelVC = SBUSwiftUIHostingController(
                            rootView: view.environment(\.sbuAlwaysWrapNavigation, true)
                        )
                        self.navigationController?.pushViewControllerNonFlickering(channelVC, animated: true)
                        return
                    }
                    #endif
                    let channelVC = SBUViewControllerSet.GroupChannelViewController.init(
                        channelURL: channelURL,
                        messageListParams: messageListParams,
                        displaysLocalCachedListFirst: true
                    )
                    self.navigationController?.pushViewController(channelVC, animated: true)
                }
            }
        }
    }
    
    /// This is a function that shows the channel type selector when a supergroup/broadcast channel can be set.
    /// If it cannot be set, this function shows the channel creation screen.
    /// - Since: 3.0.0
    open func showCreateChannelOrTypeSelector() {
        // TODO: SwiftUI - 다른 곳들 updateHiddenState 또는 updateEnableState 관련 로직 추가
        
        if (SBUAvailable.isSupportSuperGroupChannel() || SBUAvailable.isSupportBroadcastChannel())
            && self.createChannelTypeSelector != nil
            && self.enableCreateChannelTypeSelector {
            self.showCreateChannelTypeSelector()
        } else {
            self.showCreateChannel(type: .group)
        }
    }
    
    /// This is a function that shows the channel type selector when a supergroup/broadcast channel can be set.
    ///
    /// * If you want to use a custom `createChannelTypeSelector`, override it and implement it.
    /// - note: Type: GroupChannel / SuperGroupChannel / BroadcastChannel
    /// - Since: 1.2.0
    open func showCreateChannelTypeSelector() {
        if let typeSelector = self.createChannelTypeSelector as? SBUCreateChannelTypeSelectorProtocol {
            typeSelector.show()
        }
    }
    
    /// This is a function that shows the channel creation viewController with channel type.
    ///
    /// If you want to use a custom createChannelViewController, override it and implement it.
    /// - Parameter type: Using the Specified Type in CreateChannelViewController (default: `.group`)
    open func showCreateChannel(type: ChannelCreationType = .group) {
        #if SWIFTUI
        if let createChannelViewBuilder = self.createChannelViewBuilder {
            let customUsers = (self.swiftUIDelegate as? CreateGroupChannelViewProvider)?.customUsers
            let view = createChannelViewBuilder(customUsers, type)
            let createChannelVC = UIHostingController(rootView: view)
            self.navigationController?.pushViewControllerNonFlickering(createChannelVC, animated: true)
            return
        }
        #endif
        let createChannelVC = SBUViewControllerSet.CreateChannelViewController.init(type: type)
        self.navigationController?.pushViewController(createChannelVC, animated: true)
    }
    
    // MARK: - Error handling
    private func errorHandler(_ error: SBError) {
        self.errorHandler(error.localizedDescription, error.code)
    }
    
    open override func errorHandler(_ message: String?, _ code: NSInteger? = nil) {
        Log.error("Did receive error: \(message ?? "")")
    }

    // MARK: - SBUGroupChannelListModuleHeaderDelegate
    open func baseChannelListModule(
        _ headerComponent: SBUBaseChannelListModule.Header,
        didUpdateTitleView titleView: UIView?
    ) {
        self.navigationItem.titleView = titleView
    }
    
    open func baseChannelListModule(
        _ headerComponent: SBUBaseChannelListModule.Header,
        didUpdateLeftItem leftItem: UIBarButtonItem?
    ) {
        self.navigationItem.leftBarButtonItem = leftItem
    }
    
    open func baseChannelListModule(
        _ headerComponent: SBUBaseChannelListModule.Header,
        didUpdateRightItem rightItem: UIBarButtonItem?
    ) {
        self.navigationItem.rightBarButtonItem = rightItem
    }
    
    /// 3.28.0
    open func baseChannelListModule(
        _ headerComponent: SBUBaseChannelListModule.Header,
        didUpdateLeftItems leftItems: [UIBarButtonItem]?
    ) {
        self.navigationItem.leftBarButtonItems = leftItems
    }
    
    /// 3.28.0
    open func baseChannelListModule(
        _ headerComponent: SBUBaseChannelListModule.Header,
        didUpdateRightItems rightItems: [UIBarButtonItem]?
    ) {
        self.navigationItem.rightBarButtonItems = rightItems
    }
    
    open func baseChannelListModule(
        _ headerComponent: SBUBaseChannelListModule.Header,
        didTapLeftItem leftItem: UIBarButtonItem
    ) {
        self.onClickBack()
    }
    
    open func baseChannelListModule(
        _ headerComponent: SBUBaseChannelListModule.Header,
        didTapRightItem rightItem: UIBarButtonItem
    ) {
        self.showCreateChannelOrTypeSelector()
    }
    
    open func groupChannelListModule(
        _ headerComponent: SBUBaseChannelListModule.Header,
        didSelectCreateChannelType type: SBUCreateGroupChannelType
    ) {
        switch type {
        case .group:
            self.didSelectCreateGroupChannel()
        case .superGroup:
            self.didSelectCreateSuperGroupChannel()
        case .broadcast:
            self.didSelectCreateBroadcastChannel()
        }
    }

    open func groupChannelListModuleShouldEnableCreateChannelTypeSelector(
        _ headerComponent: SBUBaseChannelListModule.Header
    ) -> Bool {
        self.enableCreateChannelTypeSelector
    }

    // MARK: - SBUGroupChannelListModuleListDelegate
    open func baseChannelListModule(
        _ listComponent: SBUBaseChannelListModule.List,
        didSelectRowAt indexPath: IndexPath
    ) {
        // 행 번호는 화면 기준이므로 화면이 쓰는 사본에서 읽는다.
        guard let channel = listComponent.baseChannelList?[safe: indexPath.row] else { return }
        self.showChannel(channelURL: channel.channelURL)
        
        #if SWIFTUI
        self.swiftUIDelegate?.groupChannelListView(didSelectRowAt: indexPath)
        #endif
    }
    
    open func baseChannelListModule(
        _ listComponent: SBUBaseChannelListModule.List,
        didDetectPreloadingPosition indexPath: IndexPath
    ) {
        self.viewModel?.loadNextChannelList(reset: false)
    }
    
    open func baseChannelListModuleDidSelectRetry(_ listComponent: SBUBaseChannelListModule.List) {
        self.viewModel?.initChannelList()
    }
    
    public func baseChannelListModuleDidSelectRefresh(_ listComponent: SBUBaseChannelListModule.List) {
        self.viewModel?.loadNextChannelList(reset: true)
    }
    
    open func groupChannelListModule(
        _ listComponent: SBUGroupChannelListModule.List,
        didSelectLeave channel: GroupChannel
    ) {
        self.viewModel?.leaveChannel(channel)
        
        #if SWIFTUI
        self.swiftUIDelegate?.groupChannelListView(didSelectLeaveFrom: channel)
        #endif
    }
    
    open func groupChannelListModule(
        _ listComponent: SBUGroupChannelListModule.List,
        didChangePushTriggerOption option: GroupChannelPushTriggerOption,
        channel: GroupChannel
    ) {
        self.viewModel?.changePushTriggerOption(option: option, channel: channel)
        
        #if SWIFTUI
        self.swiftUIDelegate?.groupChannelListView(didChangePushTriggerOption: channel)
        #endif
    }
    
    // MARK: - SBUGroupChannelListModuleListDataSource
    open func baseChannelListModule(
        _ listComponent: SBUBaseChannelListModule.List,
        channelsInTableView tableView: UITableView
    ) -> [BaseChannel]? {
        return self.channelList
    }
    
    // MARK: - SBUCreateChannelTypeSelectorDelegate
    open func didSelectCloseSelector() {
        if let typeSelector = self.createChannelTypeSelector
            as? SBUCreateChannelTypeSelectorProtocol {
            typeSelector.dismiss()
        }
    }
    
    open func didSelectCreateGroupChannel() {
        if let typeSelector = self.createChannelTypeSelector
            as? SBUCreateChannelTypeSelectorProtocol {
            typeSelector.dismiss()
        }
        self.showCreateChannel(type: .group)
    }
    
    open func didSelectCreateSuperGroupChannel() {
        if let typeSelector = self.createChannelTypeSelector
            as? SBUCreateChannelTypeSelectorProtocol {
            typeSelector.dismiss()
        }
        self.showCreateChannel(type: .supergroup)
    }
    
    open func didSelectCreateBroadcastChannel() {
        if let typeSelector = self.createChannelTypeSelector
            as? SBUCreateChannelTypeSelectorProtocol {
            typeSelector.dismiss()
        }
        self.showCreateChannel(type: .broadcast)
    }
    
    // MARK: - SBUCommonViewModelDelegate
    open func connectionStateDidChange(_ isConnected: Bool) {
        // 연결 알림은 Chat 콜백 큐에서 온다. 채널 종류 선택 뷰는 main에서 붙인다.
        Thread.executeOnMain { [weak self] in
            if isConnected {
                self?.loadChannelTypeSelector()
            }
        }
    }
    
    open override func shouldUpdateLoadingState(_ isLoading: Bool) {
        self.showLoading(isLoading)
    }
    
    open override func didReceiveError(_ error: SBError?, isBlocker: Bool) {
        self.showLoading(false)
        self.errorHandler(error?.description ?? "")
        
        if isBlocker {
            // 오류는 Chat 콜백 큐에서 온다. 목록 비우기와 빈 화면 갱신은 main에서 한다. errorHandler는 받은 큐에서 그대로 부른다.
            Thread.executeOnMain { [weak self] in
                guard let self = self else { return }
                self.viewModel?.reset()
                
                self.listComponent?.updateEmptyView(type: .error)
                self.listComponent?.reloadTableView()
            }
        }
    }
    
    // MARK: - SBUGroupChannelListViewModelDelegate
    open func groupChannelListViewModel(_ viewModel: SBUGroupChannelListViewModel,
                                        didChangeChannelList channels: [GroupChannel]?,
                                        needsToReload: Bool) {
        if let channelList = channels {
            self.listComponent?.updateEmptyView(type: (channelList.count == 0) ? .noChannels : .none)
        }
        
        guard needsToReload else { return }
        
        self.listComponent?.reloadTableView()
    }
    
    open func groupChannelListViewModel(_ viewModel: SBUGroupChannelListViewModel,
                                        didUpdateChannel channel: GroupChannel) { }
    
    open func groupChannelListViewModel(_ viewModel: SBUGroupChannelListViewModel,
                                        didLeaveChannel channel: GroupChannel) { }
}
