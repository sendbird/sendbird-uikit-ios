//
//  TemplateLogLevel+UIKit.swift
//  SendbirdUIKit
//
//  Copyright © 2026 Sendbird, Inc. All rights reserved.
//

import Foundation
@_spi(SendbirdInternal) import SendbirdAuthSDK
#if canImport(MessageTemplateRenderer)
import MessageTemplateRenderer
#endif

extension TemplateLogLevel {
    // Auth 레벨에 case 가 늘어도 깨지지 않도록 switch 대신 순서로 비교한다.
    init(_ level: SendbirdLogger.Level) {
        if level <= .info {
            self = .info
        } else if level <= .warning {
            self = .warning
        } else if level <= .error {
            self = .error
        } else {
            self = .none
        }
    }
}

extension SendbirdUI {
    // AI Agent Core 가 쓰는 값. UIKit 은 Core 에 의존하지 않아 같은 rawValue 로 만든다.
    private static let aiAgentProduct = ProductIdentifier(rawValue: "aiagent")
    // 아무도 따로 정하지 않는 이름. 이 이름의 레벨이 곧 전체 레벨이다.
    private static let unsetProduct = ProductIdentifier(rawValue: "messageTemplate.unset")

    // 렌더러는 Auth 를 쓰지 않아 SendbirdLogger 를 직접 읽지 못한다. 렌더러가 로그를 남길 때마다 레벨을 읽어 넘긴다.
    // 렌더러 레벨은 앱에 하나라 나중에 연결한 SDK 가 이긴다. AI Agent Core 도 같은 규칙으로 읽으므로 초기화 순서와 상관없다.
    static func connectMessageTemplateLogLevel() {
        TemplateConfig.logLevelProvider = { TemplateLogLevel(messageTemplateLevel()) }
    }

    // `.messageTemplate` 과 AI Agent 레벨 중 전체 레벨과 다르게 따로 정한 것만 보고, 그중 더 많이 남기는 쪽을 쓴다.
    // 따로 정한 것이 없으면 전체 레벨을 쓴다. 전체를 켜고 한쪽만 끈 설정이, 설정하지 않은 다른 쪽의 전체 레벨에 덮이지 않게 한다.
    static func messageTemplateLevel() -> SendbirdLogger.Level {
        let defaultLevel = SendbirdLogger.level(for: unsetProduct)
        let levels = [SendbirdLogger.level(for: .messageTemplate), SendbirdLogger.level(for: aiAgentProduct)]
            .filter { $0 != defaultLevel }
        return levels.min() ?? defaultLevel
    }
}
