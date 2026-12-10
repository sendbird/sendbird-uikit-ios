//
//  SBUCacheManager.swift
//  SendbirdUIKit
//
//  Created by Harry Kim on 2020/03/06.
//  Copyright © 2020 Sendbird, Inc. All rights reserved.
//

import UIKit
import AVFoundation
import SendbirdChatSDK

typealias SBUCacheCompletionHandler = (URL?, NSData?) -> Void
typealias SBUImageCacheCompletionHandler = (URL?, NSData?, UIImage?) -> Void

class SBUCacheManager {
    
    // MARK: - Common
    static func createHashName(urlString: String) -> String {
        return "\(urlString.persistantHash)"
    }
    
    static func fileExtension(urlString: String) -> String {
        let pathExtension = URL(fileURLWithPath: URLComponents(string: urlString)?.path ?? "").pathExtension
        return pathExtension
    }
}

/// 캐시 폴더 초기화와 디스크 쓰기를 가른다.
/// 초기화는 디스크 큐를 기다리지 않고 부른 스레드에서 캐시 폴더를 다른 이름으로 옮긴다. 그래서 반환 직후 앱이 종료돼도
/// 다음 실행은 옛 파일을 읽지 않는다. 실제 삭제는 디스크 큐에서 나중에 한다.
/// 초기화 전에 접수된 쓰기는 옮긴 뒤에 돌아도 새 폴더에 쓰지 않는다.
/// 데이터는 잠금 밖에서 임시 파일에 쓰고, 잠금 안에서는 세대 확인과 이름 바꾸기만 한다. 그래서 main의 초기화와
/// 저장 접수(세대 읽기)는 진행 중인 파일 쓰기를 기다리지 않는다.
final class SBUDiskCacheResetGate {
    private let lock = NSLock()
    private var generation = 0

    /// 테스트 전용: 임시 파일을 다 쓰고 최종 경로로 옮기기 직전에 불린다(잠금 밖). 앱에서는 늘 nil 이다.
    var willMoveWrittenFile: (() -> Void)?

    /// 쓰기를 접수할 때(또는 디스크 큐 블록을 시작할 때) 읽어 두고 `writeFile(_:to:temporaryURL:ifStillAt:)`에 넘긴다.
    var currentGeneration: Int {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.generation
    }

    /// `data`를 `temporaryURL`에 쓴 뒤(잠금 밖), `generation` 뒤로 초기화가 없었을 때만
    /// 잠금 안에서 `url`로 옮긴다. 옮겼으면 true. 옮기지 않은 임시 파일은 지운다.
    /// `temporaryURL`은 `url`과 같은 볼륨이어야 한다(이름 바꾸기로 옮긴다).
    func writeFile(_ data: Data, to url: URL, temporaryURL: URL, ifStillAt generation: Int) -> Bool {
        let fileManager = FileManager.default
        do {
            try data.write(to: temporaryURL)
        } catch {
            Log.error("Could not write cache file: \(error)")
            return false
        }
        self.willMoveWrittenFile?()

        var moved = false
        self.lock.lock()
        if self.generation == generation {
            do {
                try fileManager.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true,
                    attributes: nil
                )
                // rename 은 같은 이름의 파일을 한 번에 바꾼다.
                moved = rename(temporaryURL.path, url.path) == 0
            } catch {
                Log.error("Could not create cache directory: \(error)")
            }
        }
        self.lock.unlock()

        if !moved {
            try? fileManager.removeItem(at: temporaryURL)
        }
        return moved
    }

    /// 세대를 올리고 `detach`(캐시 폴더 옮기기)를 잠금 안에서 실행한다. 잠금 안에는 이름 바꾸기만 있어 오래 기다리지 않는다.
    func reset(_ detach: () -> Void) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.generation += 1
        detach()
    }

    /// 임시 파일 이름 앞부분. 앱이 쓰는 도중 종료돼 남은 임시 파일을 정리할 때 쓴다.
    static let temporaryPrefix = "sbu-cache-writing-"
}

extension FileManager {
    /// `path` 폴더를 같은 위치의 `<이름>.removed-<UUID>`로 옮긴다. 옮겼으면 true.
    /// 폴더가 없으면 옮길 것이 없으므로 true.
    func sbu_detachCacheDirectory(at path: URL, cacheType: String) -> Bool {
        guard self.fileExists(atPath: path.path) else { return true }
        let parent = path.deletingLastPathComponent()
        let removed = parent.appendingPathComponent("\(cacheType).removed-\(UUID().uuidString)")
        do {
            try self.moveItem(at: path, to: removed)
            return true
        } catch {
            Log.error("Could not detach cache path: \(error)")
            return false
        }
    }

    /// `sbu_detachCacheDirectory`가 옮겨 둔 폴더와, 쓰는 도중 앱이 종료돼 남은 임시 파일을 모두 지운다.
    /// 이전 실행에서 지우지 못한 것도 함께 지운다. 디스크 큐에서만 부른다(진행 중인 쓰기의 임시 파일과 겹치지 않게).
    func sbu_removeDetachedCacheDirectories(nextTo path: URL, cacheType: String) {
        let parent = path.deletingLastPathComponent()
        let prefixes = ["\(cacheType).removed-", "\(cacheType).\(SBUDiskCacheResetGate.temporaryPrefix)"]
        guard let items = try? self.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else { return }
        for item in items where prefixes.contains(where: { item.lastPathComponent.hasPrefix($0) }) {
            do {
                try self.removeItem(at: item)
            } catch {
                Log.error("Could not remove detached cache path: \(error)")
            }
        }
    }
}

// swiftlint:disable missing_docs
@available(*, deprecated, message: "We can't guarantee the problems that occur with direct access to DiskCache and handling data.")
public struct DiskCache {
    
    // MARK: - Properties
    private let imageDiskCache: SBUCacheManager.DiskCache
    
    // MARK: - Initializers
    public init() {
        self.imageDiskCache = SBUCacheManager.DiskCache(cacheType: "image")
    }
    
    public func hasImage(key: String) -> Bool {
        return self.imageDiskCache.cacheExists(key: key)
    }
    
    public func get(key: String) -> NSData? {
        return self.imageDiskCache.get(key: key)
    }
    
    public func set(key: String, data: NSData) {
        let imageCacheHandler: SBUImageCacheCompletionHandler = { _, _, _ in }
        self.imageDiskCache.set(key: key, data: data, completionHandler: imageCacheHandler)
    }
    
    public func rename(key: String, newKey: String) {
        self.imageDiskCache.rename(key: key, newKey: newKey)
    }
    
    public func remove(key: String) {
        self.imageDiskCache.remove(key: key)
    }
    
    public func removeAll() {
        self.imageDiskCache.removeAll()
    }
}
// swiftlint:enable missing_docs
