//
//  ProductIdentifier+UIKit.swift
//  SendbirdUIKit
//
//  Created by Celine Moon on 2026/04/28.
//

import SendbirdAuthSDK

public extension ProductIdentifier {
    static let uikit = ProductIdentifier(rawValue: "uikit")
}

// 고객이 `SendbirdLogger.setLevel(_:for: .messageTemplate)` 에 쓰는 공개 값이다.
// 렌더러가 Auth 의존을 끊어서 UIKit 이 정의한다. 렌더러에는 `SendbirdUI.connectMessageTemplateLogLevel()` 이 레벨을 넘긴다.
public extension ProductIdentifier {
    static let messageTemplate = ProductIdentifier(rawValue: "messageTemplate")
}
