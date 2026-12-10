//
//  TemplateParser+UIKit.swift
//  SendbirdUIKit
//
//  Copyright © 2026 Sendbird, Inc. All rights reserved.
//

import Foundation
import SendbirdChatSDK
#if canImport(MessageTemplateRenderer)
import MessageTemplateRenderer
#endif

extension TemplateViewVariable {
    // 렌더러는 Chat 에 의존하지 않아, Chat 의 자식 뷰 변수(`SimpleTemplateData`)를 렌더러 타입으로 UIKit 이 바꾼다.
    static func viewVariables(
        from chatViewVariables: [String: [TemplateMessageData.SimpleTemplateData]]
    ) -> [String: [TemplateViewVariable]] {
        chatViewVariables.mapValues { $0.map { TemplateViewVariable(key: $0.key, variables: $0.variables) } }
    }
}

extension TemplateParser {
    /// Parses a Group Channel template with the view variables of `message.templateMessageData`.
    ///
    /// - Parameters:
    ///   - key: Use `message.templateMessageData.key`.
    ///   - messageId: Use `message.messageId`.
    ///   - dataVariables: Use `message.templateMessageData.variables`.
    ///   - viewVariables: Use `message.templateMessageData.viewVariables`.
    ///   - theme: An optional color scheme to apply to the template.
    /// - Returns: The parsed template view.
    /// - Throws: Throws an error if parsing fails.
    // 렌더러가 Chat 에 의존하지 않게 되면서 렌더러의 `parse` 는 `viewVariables` 를 렌더러 타입으로 받는다.
    // 예전 호출부(Chat 타입을 넘기던 코드)가 그대로 컴파일되도록 Chat 타입을 받는 진입점을 UIKit 에 남긴다.
    // `[:]` 처럼 두 함수에 모두 맞는 인자는 렌더러 함수로 가도록 이 함수를 덜 우선한다. 결과는 같다.
    @_disfavoredOverload
    public func parse(
        key: String,
        messageId: Int64,
        dataVariables: [String: Any],
        viewVariables: [String: [SendbirdChatSDK.TemplateMessageData.SimpleTemplateData]],
        theme: TemplateColorScheme? = nil
    ) throws -> TemplateSyntax.TemplateView {
        try self.parse(
            key: key,
            messageId: messageId,
            dataVariables: dataVariables,
            viewVariables: TemplateViewVariable.viewVariables(from: viewVariables),
            theme: theme
        )
    }
}
