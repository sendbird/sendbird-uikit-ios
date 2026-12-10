//
//  Thread+SBUIKit.swift
//  SendbirdUIKit
//
//  Created by Damon Park on 2024/01/17.
//  Copyright © 2024 Sendbird, Inc. All rights reserved.
//

import Foundation
import SendbirdChatSDK

extension Thread {
    /// Schedules the handler asynchronously on the main queue, even when called on the main thread.
    static func executeOnMainAsync(_ handler: @escaping () -> Void) {
        DispatchQueue.main.async { handler() }
    }

    static func executeOnMain(_ handler: @escaping () -> Void) {
        if Thread.isMainThread {
            handler()
        } else {
            DispatchQueue.main.async { handler() }
        }
    }

    /// 화면과 목록 작업(`work`)을 main에서 하고, `work`가 true를 돌려주면 이어서 `notify`를 Chat 콜백 큐에서 보낸다.
    /// 오류 알림처럼 고객이 받는 지점을 develop과 같은 큐에서 보낼 때 쓴다. main에서 불리면 둘 다 바로 실행된다.
    static func executeOnMainThenNotifyOnCallbackQueue(_ work: @escaping () -> Bool, notify: @escaping () -> Void) {
        guard !Thread.isMainThread else {
            if work() { notify() }
            return
        }
        DispatchQueue.main.async {
            guard work() else { return }
            SendbirdChat.performCompletionHandlerDelegateQueue(notify)
        }
    }

    /// main에서 할 일이 없는 알림도 main을 한 번 거친 뒤 Chat 콜백 큐에서 보낸다.
    /// 같은 VM의 다른 응답(main 작업 뒤 콜백 큐 알림)과 같은 길을 타야 콜백 큐 알림이 도착 순서대로 나간다. main에서 불리면 바로 실행된다.
    static func notifyOnCallbackQueueAfterMain(_ notify: @escaping () -> Void) {
        executeOnMainThenNotifyOnCallbackQueue({ true }, notify: notify)
    }
}
