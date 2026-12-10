//
//  SBUCacheManager.NotificationSetting.swift
//  QuickStart
//
//  Created by Tez Park on 2023/02/27.
//  Copyright © 2023 SendBird, Inc. All rights reserved.
//

import UIKit

extension SBUCacheManager {
    class NotificationSetting {
        static let memoryCache = MemoryCacheForNotificationSetting()
        static let diskCache = DiskCacheForNotificationSetting(cacheType: "notificationSetting")
        static let cachePath = diskCache.cachePathURL()
        static let cacheKey = "notificationSetting"
        
        // MARK: - TemplateList updated time
        static var lastUpdatedTime: Int64 {
            get { self.loadLastUpdatedTime() }
            set { self.saveLastUpdatedTime(newValue) }
        }
        
        // MARK: - TemplateList theme mode
        static var themeMode: String {
            get { self.loadThemeMode() }
            set { self.saveThemeMode(newValue) }
        }
        
        /// Runs `work` on this cache's disk queue (used to keep JSON parsing off the main thread).
        static func performOnDiskQueue(_ work: @escaping () -> Void) {
            self.diskCache.diskQueue.async(execute: work)
        }

        // MARK: - Notification settings
        static func save(settings: SBUNotificationChannelManager.GlobalNotificationSettings) {
            // Both writes go to the same serial `diskQueue`, so the themes land before the
            // theme mode that describes them.
            self.save(themes: settings.themes)
            self.themeMode = settings.themeMode
        }
        
        // MARK: - Theme list
        static func save(themes: [SBUNotificationChannelManager.GlobalNotificationSettings.Theme]) {
            self.memoryCache.set(themes: themes)
            self.diskCache.set(themes: themes)
        }
        
        static func loadAllThemes() -> [String: SBUNotificationChannelManager.GlobalNotificationSettings.Theme]? {
            if let themeList = memoryCache.getAllThemes() {
//                Log.info("Loaded themes from memory cache")
                return themeList
            } else if let themeList = diskCache.getAllThemes() {
//                Log.info("Loaded themes from disk cache")
                self.memoryCache.set(themes: Array(themeList.values))
                return themeList
            }
            
            Log.info("No have themes in cache")
            return nil
        }
        
        /// Non-blocking variant of `loadAllThemesArray()`: disk read + decode run on the disk queue.
        /// `completionHandler` is called on the main thread.
        static func loadAllThemesArray(completionHandler: @escaping ([SBUNotificationChannelManager.GlobalNotificationSettings.Theme]?) -> Void) {
            if let themeList = memoryCache.getAllThemes() {
                Thread.executeOnMain { completionHandler(Array(themeList.values)) }
                return
            }
            diskCache.getAllThemes { themeList in
                Thread.executeOnMain {
                    if let themeList = themeList {
                        self.memoryCache.set(themes: Array(themeList.values))
                        completionHandler(Array(themeList.values))
                    } else {
                        Log.info("No have themes in cache")
                        completionHandler(nil)
                    }
                }
            }
        }
        
        /// Non-blocking read of `lastUpdatedTime`. `completionHandler` is called on the main thread.
        static func loadLastUpdatedTime(completionHandler: @escaping (Int64) -> Void) {
            if let memoryCache = self.memoryCache.lastUpdatedTime {
                Thread.executeOnMain { completionHandler(memoryCache) }
                return
            }
            self.diskCache.loadLastUpdatedTime { value in
                Thread.executeOnMain { completionHandler(value) }
            }
        }
        
        /// Non-blocking read of `themeMode`. `completionHandler` is called on the main thread.
        static func loadThemeMode(completionHandler: @escaping (String) -> Void) {
            if let memoryCache = self.memoryCache.themeMode {
                Thread.executeOnMain { completionHandler(memoryCache) }
                return
            }
            let generation = self.memoryCache.generation
            self.diskCache.loadThemeMode { value in
                Thread.executeOnMain {
                    // Keep the restored value in memory so per-cell reads never enter `diskQueue.sync`.
                    // 읽는 사이 초기화나 저장이 있었으면 메모리에 넣지 않는다.
                    self.memoryCache.storeThemeModeIfUnchanged(value, since: generation)
                    completionHandler(value)
                }
            }
        }
        
        /// Blocking variant currently used only by tests. The connect flow uses the asynchronous overload.
        static func loadAllThemesArray() -> [SBUNotificationChannelManager.GlobalNotificationSettings.Theme]? {
            if let themeList = self.loadAllThemes() {
                return Array(themeList.values)
            } else {
                return nil
            }
        }
        
        static func upsert(themes: [SBUNotificationChannelManager.GlobalNotificationSettings.Theme]) {
            self.save(themes: themes)
        }
        
        // MARK: - Single theme
        static func save(theme: SBUNotificationChannelManager.GlobalNotificationSettings.Theme) {
            self.save(themes: [theme])
        }
        
        static func getTheme(forKey key: String) -> SBUNotificationChannelManager.GlobalNotificationSettings.Theme? {
            if let memoryTheme = self.memoryCache.get(key: key) {
                return memoryTheme
            } else if let diskTheme = self.diskCache.get(key: key) {
                self.memoryCache.set(themes: [diskTheme])
                return diskTheme
            }
            return nil
        }
        
        static func removeTheme(forKey key: String) {
            self.memoryCache.remove(key: key)
            self.diskCache.remove(key: key)
        }
        
        // MARK: updated time
        static func loadLastUpdatedTime() -> Int64 {
            if let memoryCache = self.memoryCache.lastUpdatedTime {
                return memoryCache
            } else {
                return self.diskCache.loadLastUpdatedTime()
            }
        }
        
        static func saveLastUpdatedTime(_ value: Int64) {
            self.memoryCache.lastUpdatedTime = value
            self.diskCache.saveLastUpdatedTime(value)
        }
        
        // MARK: theme mode
        /// 테스트 전용: 디스크에서 읽은 값을 메모리에 넣기 직전에 불린다. 읽기와 저장, 초기화가 겹치는 순서를 고정한다. 앱에서는 늘 nil 이다.
        static var willStoreThemeModeReadFromDisk: (() -> Void)?
        
        static func loadThemeMode() -> String {
            if let memoryCache = self.memoryCache.themeMode {
                return memoryCache
            } else {
                // 알림 셀은 그릴 때마다 읽는다. 디스크에서 읽은 값을 메모리에 두어 다음 셀이 디스크 큐를 기다리지 않게 한다.
                // 읽는 사이 초기화나 저장이 있었으면 메모리에 넣지 않는다(지운 값이 되살아나지 않게).
                let generation = self.memoryCache.generation
                let value = self.diskCache.loadThemeMode()
                self.willStoreThemeModeReadFromDisk?()
                self.memoryCache.storeThemeModeIfUnchanged(value, since: generation)
                return value
            }
        }
        
        static func saveThemeMode(_ value: String) {
            self.memoryCache.themeMode = value
            self.diskCache.saveThemeMode(value)
        }
        
        // MARK: Reset
        static func resetCache() {
            self.diskCache.resetCache()
            self.memoryCache.resetCache()
        }
    }
}

extension SBUCacheManager {
    struct DiskCacheForNotificationSetting {
        // MARK: - Properties
        let fileManager = FileManager.default
        let cacheType: String
        let diskQueue = DispatchQueue(label: "\(SBUConstant.bundleIdentifier).queue.diskcache.theme")
        /// 초기화 전에 접수된 쓰기가 초기화 뒤 새 폴더에 쓰지 않게 막는다.
        let resetGate = SBUDiskCacheResetGate()
        
        let lastUpdatedTimeKey = "sbu_global_notification_settings_updated_at"
        let themeModeKey = "sbu_global_notification_settings_theme_mode"
        
        // MARK: - Initializers
        init(cacheType: String) {
            self.cacheType = cacheType

            do {
                try self.createDirectoryIfNeeded()
            } catch {
                Log.error(error.localizedDescription)
            }
            
            // 이전 실행이 지우지 못한 옮긴 폴더와 임시 파일을 지운다.
            let cachePath = self.cachePathURL()
            let cacheType = self.cacheType
            let fileManager = self.fileManager
            self.diskQueue.async {
                fileManager.sbu_removeDetachedCacheDirectories(nextTo: cachePath, cacheType: cacheType)
            }
        }
        
        func createDirectoryIfNeeded() throws {
            let cachePath = self.cachePathURL().path
            
            if self.fileManager.fileExists(atPath: cachePath) {
                return
            }
            
            try self.fileManager.createDirectory(
                atPath: cachePath,
                withIntermediateDirectories: true,
                attributes: nil
            )
        }
        
        func cacheExists(key: String) -> Bool {
            return fileManager.fileExists(atPath: self.pathForKey(key))
        }

        /// Reads and decodes one cached file. Must be called on `diskQueue`.
        private func read(fullPath: URL) -> SBUNotificationChannelManager.GlobalNotificationSettings.Theme? {
            do {
                let data = try Data(contentsOf: fullPath)
                return try JSONDecoder().decode(SBUNotificationChannelManager.GlobalNotificationSettings.Theme.self, from: data)
            } catch {
                Log.info(error.localizedDescription)
            }
            return nil
        }
        
        /// Blocking read when `needToSync` is true; otherwise the caller must already be on `diskQueue`.
        func get(fullPath: URL, needToSync: Bool = true) -> SBUNotificationChannelManager.GlobalNotificationSettings.Theme? {
            if needToSync {
                return self.diskQueue.sync {
                    return self.read(fullPath: fullPath)
                }
            } else {
                return self.read(fullPath: fullPath)
            }
        }
        
        func get(key: String) -> SBUNotificationChannelManager.GlobalNotificationSettings.Theme? {
            let filePath = URL(fileURLWithPath: self.pathForKey(key))
            return self.diskQueue.sync {
                // Existence check inside the queue: writes are async, so a pending write is observed.
                guard self.cacheExists(key: key) else { return nil }
                return self.get(fullPath: filePath, needToSync: false)
            }
        }
        
        /// Reads and decodes every cached theme. Must be called on `diskQueue`.
        private func readAllThemes() -> [String: SBUNotificationChannelManager.GlobalNotificationSettings.Theme]? {
            var themeList: [String: SBUNotificationChannelManager.GlobalNotificationSettings.Theme]?
            
            do {
                let items = try fileManager.contentsOfDirectory(at: cachePathURL(), includingPropertiesForKeys: nil)
                if items.count > 0 {
                    themeList = [:]
                }
                for item in items {
                    if let theme = get(fullPath: item, needToSync: false) {
                        themeList?[theme.key] = theme
                    }
                }
            } catch {
                Log.info(error.localizedDescription)
            }
            
            return themeList
        }
        
        /// Blocking read. Prefer `getAllThemes(completionHandler:)` on the main thread.
        func getAllThemes() -> [String: SBUNotificationChannelManager.GlobalNotificationSettings.Theme]? {
            return self.diskQueue.sync {
                return self.readAllThemes()
            }
        }
        
        /// Non-blocking read. `completionHandler` is called on `diskQueue`.
        func getAllThemes(completionHandler: @escaping ([String: SBUNotificationChannelManager.GlobalNotificationSettings.Theme]?) -> Void) {
            self.diskQueue.async {
                completionHandler(self.readAllThemes())
            }
        }
        
        func set(themes: [SBUNotificationChannelManager.GlobalNotificationSettings.Theme]) {
            // Encoding runs on `diskQueue` too, so the caller thread does no JSON work.
            let generation = self.resetGate.currentGeneration
            diskQueue.async {
                for theme in themes {
                    do {
                        let data = try JSONEncoder().encode(theme)
                        self.write(key: theme.key, data: data as NSData, generation: generation)
                    } catch {
                        Log.error("Failed to save theme to disk cache: \(error)")
                    }
                }
            }
        }
        
        func set(key: String, data: NSData, completionHandler: SBUCacheCompletionHandler? = nil) {
            // async: the caller (connect flow on the main thread) must not wait for the file write.
            let generation = self.resetGate.currentGeneration
            diskQueue.async {
                self.write(key: key, data: data, generation: generation, completionHandler: completionHandler)
            }
        }
        
        /// Writes one file. Must be called on `diskQueue`. `completionHandler` is called on the main thread.
        /// `generation` 뒤로 초기화가 있었으면 쓰지 않고 `completionHandler`에 nil을 넘긴다.
        private func write(
            key: String,
            data: NSData,
            generation: Int,
            completionHandler: SBUCacheCompletionHandler? = nil
        ) {
            let filePath = URL(fileURLWithPath: self.pathForKey(key))
            let didWrite = self.resetGate.writeFile(
                data as Data,
                to: filePath,
                temporaryURL: self.temporaryFileURL(),
                ifStillAt: generation
            )
            Thread.executeOnMain {
                if didWrite {
                    completionHandler?(filePath, data)
                } else {
                    completionHandler?(nil, nil)
                }
            }
        }
        
        /// 새 임시 파일 경로. 캐시 폴더와 같은 볼륨(Caches)이고, 초기화로 옮겨지는 캐시 폴더 밖이다.
        /// 이름은 `<cacheType>.sbu-cache-writing-<UUID>`로, 남은 것은 초기화와 시작 때 디스크 큐에서 지운다.
        func temporaryFileURL() -> URL {
            let cachesDirectory = self.cachePathURL().deletingLastPathComponent()
            let name = "\(self.cacheType).\(SBUDiskCacheResetGate.temporaryPrefix)\(UUID().uuidString)"
            return cachesDirectory.appendingPathComponent(name)
        }
        
        func remove(key: String) {
            diskQueue.sync {
                do {
                    let path = self.pathForKey(key)
                    let fileManager = self.fileManager
                    try fileManager.removeItem(atPath: path)
                } catch {
                    Log.error("Could not remove file: \(error)")
                }
            }
        }
        
        func removePath() {
            // 공개 초기화 API와 연결 끊기가 main에서 부른다. 디스크 큐를 기다리지 않는다.
            // 반환 전에 캐시 폴더를 다른 이름으로 옮겨, 반환 직후 앱이 종료돼도 다음 실행이 옛 파일을 읽지 않게 한다.
            // 옮긴 폴더는 디스크 큐에서 지운다. 옮기지 못했으면 디스크 큐에서 폴더를 지운다(develop은 부른 스레드에서 기다려 지웠다).
            // 이 삭제는 초기화 뒤에 접수된 쓰기보다 먼저 돈다(직렬 큐).
            let path = self.cachePathURL()
            var detached = false
            self.resetGate.reset {
                detached = self.fileManager.sbu_detachCacheDirectory(at: path, cacheType: self.cacheType)
            }
            diskQueue.async {
                if !detached {
                    do {
                        try self.fileManager.removeItem(at: path)
                    } catch {
                        Log.error("Could not remove path: \(error)")
                    }
                }
                self.fileManager.sbu_removeDetachedCacheDirectories(nextTo: path, cacheType: self.cacheType)
            }
        }
        
        func cachePathURL() -> URL {
            guard let cacheDirectoryURL = try? FileManager.default.url(
                for: .cachesDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true) else { return URL(fileURLWithPath: "") }
            
            let cachePathURL = cacheDirectoryURL.appendingPathComponent("\(self.cacheType)/")
            return cachePathURL
        }
        
        func pathForKey(_ key: String) -> String {
            let cachePathURL = cachePathURL()
            let fullPath = cachePathURL.appendingPathComponent(key)
            return fullPath.path
        }
        
        // MARK: updated time
        /// Must be called on `diskQueue`.
        private func readLastUpdatedTime() -> Int64 {
            // 옛 UserDefaults 값을 옮겨 쓸 때 이 블록 시작 뒤 초기화가 있었는지 가른다(읽기 전에 읽어 둔다).
            let generation = self.resetGate.currentGeneration
            let cachePathURL = cachePathURL()
            let filePath = cachePathURL.appendingPathComponent(lastUpdatedTimeKey)
            guard let retrievedString = try? String(contentsOf: filePath, encoding: .utf8),
                  let retrievedInt = Int64(retrievedString) else {
                let storedValue = Int64(UserDefaults.standard.integer(forKey: lastUpdatedTimeKey))
                if storedValue != 0 {
                    // for backward
                    UserDefaults.standard.removeObject(forKey: lastUpdatedTimeKey)
                    self.writeLastUpdatedTime(storedValue, generation: generation)
                    return storedValue
                }
                return 0
            }
            return retrievedInt
        }
        
        /// Blocking read. Prefer `loadLastUpdatedTime(completionHandler:)` on the main thread.
        func loadLastUpdatedTime() -> Int64 {
            return self.diskQueue.sync {
                return self.readLastUpdatedTime()
            }
        }
        
        /// Non-blocking read. `completionHandler` is called on `diskQueue`.
        func loadLastUpdatedTime(completionHandler: @escaping (Int64) -> Void) {
            self.diskQueue.async {
                completionHandler(self.readLastUpdatedTime())
            }
        }
        
        /// Writes inline. Must be called on `diskQueue`. `generation` 뒤로 초기화가 있었으면 쓰지 않는다.
        private func writeLastUpdatedTime(_ value: Int64, generation: Int) {
            let filePath = self.cachePathURL().appendingPathComponent(lastUpdatedTimeKey)
            _ = self.resetGate.writeFile(
                Data("\(value)".utf8),
                to: filePath,
                temporaryURL: self.temporaryFileURL(),
                ifStillAt: generation
            )
        }

        func saveLastUpdatedTime(_ value: Int64) {
            let generation = self.resetGate.currentGeneration
            self.diskQueue.async { self.writeLastUpdatedTime(value, generation: generation) }
        }
        
        // MARK: theme mode
        /// Must be called on `diskQueue`.
        private func readThemeMode() -> String {
            // 옛 UserDefaults 값을 옮겨 쓸 때 이 블록 시작 뒤 초기화가 있었는지 가른다(읽기 전에 읽어 둔다).
            let generation = self.resetGate.currentGeneration
            let cachePathURL = cachePathURL()
            let filePath = cachePathURL.appendingPathComponent(themeModeKey)
            guard let retrievedString = try? String(contentsOf: filePath, encoding: .utf8) else {
                if let storedValue = UserDefaults.standard.string(forKey: themeModeKey) {
                    // for backward
                    UserDefaults.standard.removeObject(forKey: themeModeKey)
                    self.writeThemeMode(storedValue, generation: generation)
                    return storedValue
                }
                return "default"
            }
            return retrievedString
        }
        
        /// Blocking read. Prefer `loadThemeMode(completionHandler:)` on the main thread.
        func loadThemeMode() -> String {
            return self.diskQueue.sync {
                return self.readThemeMode()
            }
        }
        
        /// Non-blocking read. `completionHandler` is called on `diskQueue`.
        func loadThemeMode(completionHandler: @escaping (String) -> Void) {
            self.diskQueue.async {
                completionHandler(self.readThemeMode())
            }
        }
        
        /// Writes inline. Must be called on `diskQueue`. `generation` 뒤로 초기화가 있었으면 쓰지 않는다.
        private func writeThemeMode(_ value: String, generation: Int) {
            let filePath = self.cachePathURL().appendingPathComponent(themeModeKey)
            _ = self.resetGate.writeFile(
                Data(value.utf8),
                to: filePath,
                temporaryURL: self.temporaryFileURL(),
                ifStillAt: generation
            )
        }

        func saveThemeMode(_ value: String) {
            let generation = self.resetGate.currentGeneration
            self.diskQueue.async { self.writeThemeMode(value, generation: generation) }
        }
        
        // MARK: Reset
        func resetCache() {
            self.removePath()
        }
    }
    
    // MARK: - MemoryCache
    class MemoryCacheForNotificationSetting {
        // 알림 셀의 조회(main), 설정 응답 저장, 아무 스레드에서나 불리는 공개 초기화 API 가 겹친다.
        // 테마 사전과 값들의 읽기, 쓰기, 초기화를 이 잠금 하나로 묶는다.
        private let lock = NSLock()
        private var _lastUpdatedTime: Int64?
        private var _themeMode: String?
        private var _themeList: [String: SBUNotificationChannelManager.GlobalNotificationSettings.Theme]?
        /// 초기화할 때마다 오른다. 디스크 읽기가 끝났을 때 그 사이 초기화가 있었는지 가른다.
        private var _generation = 0
        
        var generation: Int { self.locked { self._generation } }
        
        /// 메모리에 값이 없고 `generation` 뒤로 초기화가 없었을 때만 디스크에서 읽은 테마 모드를 넣는다.
        func storeThemeModeIfUnchanged(_ value: String, since generation: Int) {
            self.locked {
                guard self._generation == generation, self._themeMode == nil else { return }
                self._themeMode = value
            }
        }
        
        var lastUpdatedTime: Int64? {
            get { self.locked { self._lastUpdatedTime } }
            set { self.locked { self._lastUpdatedTime = newValue } }
        }
        
        var themeMode: String? {
            get { self.locked { self._themeMode } }
            set { self.locked { self._themeMode = newValue } }
        }
        
        var themeList: [String: SBUNotificationChannelManager.GlobalNotificationSettings.Theme]? {
            get { self.locked { self._themeList } }
            set { self.locked { self._themeList = newValue } }
        }
        
        // MARK: - Memory Cache
        func set(themes: [SBUNotificationChannelManager.GlobalNotificationSettings.Theme]) {
            self.locked {
                for theme in themes {
                    self.setLocked(key: theme.key, theme: theme)
                }
            }
        }
        
        func set(key: String, theme: SBUNotificationChannelManager.GlobalNotificationSettings.Theme) {
            self.locked { self.setLocked(key: key, theme: theme) }
        }
        
        /// `lock` 을 잡은 채로만 부른다.
        private func setLocked(key: String, theme: SBUNotificationChannelManager.GlobalNotificationSettings.Theme) {
            if self._themeList == nil { self._themeList = [:] }
            self._themeList?[key] = theme
        }
        
        func get(key: String) -> SBUNotificationChannelManager.GlobalNotificationSettings.Theme? {
            self.locked { self._themeList?[key] }
        }
        
        func getAllThemes() -> [String: SBUNotificationChannelManager.GlobalNotificationSettings.Theme]? {
            self.locked { self._themeList }
        }
        
        func remove(key: String) {
            self.locked { _ = self._themeList?.removeValue(forKey: key) }
        }
        
        // MARK: Reset
        func resetCache() {
            self.locked {
                self._generation += 1
                self._lastUpdatedTime = nil
                self._themeMode = nil
                self._themeList = nil
            }
        }
        
        private func locked<T>(_ work: () -> T) -> T {
            self.lock.lock()
            defer { self.lock.unlock() }
            return work()
        }
    }
}
