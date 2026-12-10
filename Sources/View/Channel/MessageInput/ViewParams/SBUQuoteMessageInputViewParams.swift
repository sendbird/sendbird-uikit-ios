//
//  SBUQuoteMessageInputViewParams.swift
//  SendbirdUIKit
//
//  Created by Jaesung Lee on 2021/07/21.
//  Copyright © 2021 Sendbird, Inc. All rights reserved.
//

import UIKit
import SendbirdChatSDK

/// `SBUQuoteMessageInputViewParams` is a class that defines the parameters for a quote message input view.
public class SBUQuoteMessageInputViewParams {
    /// The message that is going to be replied.
    /// - Since: 2.2.0
    public let message: BaseMessage
    
    /// The sender nickname of the message.
    /// - Since: 2.2.0
    public let quotedMessageNickname: String
    
    /// `SBUStringSet.MessageInput_Reply_To` value with `quotedMessageNickname`.
    /// - Since: 2.2.0
    public var replyToText: String {
        SBUStringSet.MessageInput_Reply_To(self.quotedMessageNickname)
    }
    /// if `true`, `message` is type of `FileMessage`.
    /// - Since: 2.2.0
    public var isFileType: Bool { message is FileMessage }
    
    /// Returns `true` if `message` type is `MultipleFilesMessage`.
    /// - Since: 3.10.0
    public var isMultipleFilesMessage: Bool { message is MultipleFilesMessage}
    
    /// The file type of `message`.
    /// - Since: 2.2.0
    public var fileType: String? { (message as? FileMessage)?.type }
    
    /// The file name preview of `message`.
    /// - Since: 2.2.0
    public var fileName: String? {
        guard let fileType = fileType else { return nil }
        switch SBUUtils.getFileType(by: fileType) {
        case .image:
            return fileType.hasPrefix("image/gif")
                ? SBUStringSet.MessageInput_Quote_Message_GIF
                : SBUStringSet.MessageInput_Quote_Message_Photo
        case .video:
            return SBUStringSet.MessageInput_Quote_Message_Video
        case .audio, .voice, .pdf, .etc:
            return (message as? FileMessage)?.name
        }
    }
    
    /// Gets messageFileType with message.
    ///
    /// Checking step:
    /// 1. message.type
    /// 2. message.metaArrays
    ///
    /// - Since: 3.4.0
    public var messageFileType: SBUMessageFileType? {
        guard let fileMessage = message as? FileMessage else {
            return nil
        }
        
        let type = SBUUtils.getFileType(by: fileMessage.type)
        if type == .audio,
           let metaArray = fileMessage.metaArrays?.filter({ $0.key == SBUConstant.internalMessageTypeKey }),
           let internalType = metaArray.first?.value.first {
            return SBUUtils.getFileType(by: internalType)
        }

        return type
    }
    
    /// The original file name of `message`.
    /// - Since: 2.2.0
    public var originalFileNAme: String? { (message as? FileMessage)?.name }
    
    /// Initializes a new instance of the class with the provided message.
    /// 
    /// - Parameter message: The `BaseMessage` instance that the new instance is based on.
    public init(message: BaseMessage) {
        self.message = message
        // 보낸 사람이 없는 메시지도 있다. 답장 말풍선(SBUQuotedBaseMessageViewParams)처럼 이름 없음으로 보여 준다.
        if let sender = message.sender {
            self.quotedMessageNickname = SBUUser(user: sender).refinedNickname()
        } else {
            self.quotedMessageNickname = SBUStringSet.User_No_Name
        }
    }
}
