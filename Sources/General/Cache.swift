//
//  Cache.swift
//  Tiercel
//
//  Created by Daniels on 2018/3/16.
//  Copyright © 2018 Daniels. All rights reserved.
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in
//  all copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
//  THE SOFTWARE.
//

import Foundation

public class Cache {
    
    private let ioQueue: DispatchQueue

    private let ioQueueKey = DispatchSpecificKey<Void>()
    
    private var debouncer: Debouncer
    
    public let downloadPath: String
    
    public let downloadTmpPath: String
    
    public let downloadFilePath: String
    
    public let identifier: String
    
    private let fileManager = FileManager.default
    
    private let encoder = PropertyListEncoder()
    
    weak var logger: Logable?
    
    
    public static func defaultDiskCachePathClosure(_ cacheName: String) -> String {
        let dstPath = NSSearchPathForDirectoriesInDomains(.cachesDirectory, .userDomainMask, true).first!
        return (dstPath as NSString).appendingPathComponent(cacheName)
    }
    
    
    /// 初始化方法
    /// - Parameters:
    ///   - identifier: 不同的identifier代表不同的下载模块。如果没有自定义下载目录，Cache会提供默认的目录，这些目录跟identifier相关
    ///   - downloadPath: 存放用于DownloadTask持久化的数据，默认提供的downloadTmpPath、downloadFilePath也是在里面
    ///   - downloadTmpPath: 存放下载中的临时文件
    ///   - downloadFilePath: 存放下载完成后的文件
    public init(_ identifier: String,
                downloadPath: String? = nil,
                downloadTmpPath: String? = nil,
                downloadFilePath: String? = nil) {
        self.identifier = identifier
        
        let ioQueueName = "com.Tiercel.Cache.ioQueue.\(identifier)"
        ioQueue = DispatchQueue(label: ioQueueName, autoreleaseFrequency: .workItem)
        ioQueue.setSpecific(key: ioQueueKey, value: ())
        
        debouncer = Debouncer(timeInterval: .milliseconds(200))
        
        let cacheName = "com.Daniels.Tiercel.Cache.\(identifier)"
        
        let diskCachePath = Cache.defaultDiskCachePathClosure(cacheName)
        
        let path = downloadPath ?? (diskCachePath as NSString).appendingPathComponent("Downloads")
        
        self.downloadPath = path
        
        self.downloadTmpPath = downloadTmpPath ?? (path as NSString).appendingPathComponent("Tmp")
        
        self.downloadFilePath = downloadFilePath ?? (path as NSString).appendingPathComponent("File")

        encoder.outputFormat = .binary
        
        createDirectory()

        
    }
    
}

private extension Cache {
    /// Cache operations may call other cache operations. Execute inline when already
    /// on the I/O queue so every filesystem access stays serialized without deadlocking.
    func syncIO<T>(_ work: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: ioQueueKey) != nil {
            return try work()
        }
        return try ioQueue.sync(execute: work)
    }
}


// MARK: - file
extension Cache {
    func createDirectory() {
        syncIO {
            if !fileManager.fileExists(atPath: downloadPath) {
                do {
                    try fileManager.createDirectory(atPath: downloadPath, withIntermediateDirectories: true, attributes: nil)
                } catch  {
                    logger?.log(.error(TiercelError.cacheError(reason: .cannotCreateDirectory(path: downloadPath,
                                                                                              error: error)),
                                       message: "create directory failed"))
                }
            }

            if !fileManager.fileExists(atPath: downloadTmpPath) {
                do {
                    try fileManager.createDirectory(atPath: downloadTmpPath, withIntermediateDirectories: true, attributes: nil)
                } catch  {
                    logger?.log(.error(TiercelError.cacheError(reason: .cannotCreateDirectory(path: downloadTmpPath,
                                                                                              error: error)),
                                       message: "create directory failed"))
                }
            }

            if !fileManager.fileExists(atPath: downloadFilePath) {
                do {
                    try fileManager.createDirectory(atPath: downloadFilePath, withIntermediateDirectories: true, attributes: nil)
                } catch {
                    logger?.log(.error(TiercelError.cacheError(reason: .cannotCreateDirectory(path: downloadFilePath,
                                                                                              error: error)),
                                       message: "create directory failed"))
                }
            }
        }
    }
    
    
    public func filePath(fileName: String) -> String? {
        if fileName.isEmpty {
            return nil
        }
        let path = (downloadFilePath as NSString).appendingPathComponent(fileName)
        return path
    }
    
    public func fileURL(fileName: String) -> URL? {
        guard let path = filePath(fileName: fileName) else { return nil }
        return URL(fileURLWithPath: path)
    }
    
    public func fileExists(fileName: String) -> Bool {
        guard let path = filePath(fileName: fileName) else { return false }
        return syncIO { fileManager.fileExists(atPath: path) }
    }
    
    public func filePath(url: URLConvertible) -> String? {
        do {
            let validURL = try url.asURL()
            let fileName = validURL.tr.fileName
            return filePath(fileName: fileName)
        } catch {
            return nil
        }
    }
    
    public func fileURL(url: URLConvertible) -> URL? {
        guard let path = filePath(url: url) else { return nil }
        return URL(fileURLWithPath: path)
    }
    
    public func fileExists(url: URLConvertible) -> Bool {
        guard let path = filePath(url: url) else { return false }
        return syncIO { fileManager.fileExists(atPath: path) }
    }
    
    
    
    public func clearDiskCache(onMainQueue: Bool = true, handler: Handler<Cache>? = nil) {
        ioQueue.async {
            guard self.fileManager.fileExists(atPath: self.downloadPath) else { return }
            do {
                try self.fileManager.removeItem(atPath: self.downloadPath)
            } catch {
                self.logger?.log(.error(TiercelError.cacheError(reason: .cannotRemoveItem(path: self.downloadPath,
                                                                                          error: error)),
                                        message: "clear disk cache failed"))
            }
            self.createDirectory()
            if let handler = handler {
                Executer(onMainQueue: onMainQueue, handler: handler).execute(self)
            }
        }
    }
}


// MARK: - retrieve
extension Cache {
    /// 持久化任务列表的读取结果
    struct TaskInventory {
        let tasks: [DownloadTask]
        /// false 表示任务列表文件无法完整读取（文件损坏且没有可用快照，或有条目被跳过），
        /// 调用方不应据此把未匹配的系统传输当作孤儿取消
        let isComplete: Bool
    }
    
    var tasksPlistPath: String {
        (downloadPath as NSString).appendingPathComponent("\(identifier)_Tasks.plist")
    }
    
    /// 最近一次成功写入的任务列表快照，主文件无法读取时用于恢复
    var tasksBackupPlistPath: String {
        (downloadPath as NSString).appendingPathComponent("\(identifier)_Tasks.backup.plist")
    }
    
    func retrieveAllTasks(with operationQueue: DispatchQueue) -> [DownloadTask] {
        return retrieveTaskInventory(with: operationQueue).tasks
    }
    
    func retrieveTaskInventory(with operationQueue: DispatchQueue) -> TaskInventory {
        return syncIO {
            let path = tasksPlistPath
            guard fileManager.fileExists(atPath: path) else {
                return TaskInventory(tasks: [DownloadTask](), isComplete: true)
            }
            do {
                return try decodeTasks(atPath: path, operationQueue: operationQueue)
            } catch {
                logger?.log(.error(TiercelError.cacheError(reason: .cannotRetrieveAllTasks(path: path, error: error)),
                                   message: "retrieve all tasks failed"))
            }
            let backupPath = tasksBackupPlistPath
            if fileManager.fileExists(atPath: backupPath) {
                do {
                    return try decodeTasks(atPath: backupPath, operationQueue: operationQueue)
                } catch {
                    logger?.log(.error(TiercelError.cacheError(reason: .cannotRetrieveAllTasks(path: backupPath,
                                                                                              error: error)),
                                       message: "retrieve tasks backup failed"))
                }
            }
            return TaskInventory(tasks: [DownloadTask](), isComplete: false)
        }
    }
    
    private func decodeTasks(atPath path: String, operationQueue: DispatchQueue) throws -> TaskInventory {
        let url = URL(fileURLWithPath: path)
        let data = try Data(contentsOf: url)
        let decoder = PropertyListDecoder()
        decoder.userInfo[.cache] = self
        decoder.userInfo[.operationQueue] = operationQueue
        // 逐条解码：单个损坏条目只被跳过，不拖垮整个任务列表
        let propertyList = try PropertyListSerialization.propertyList(from: data,
                                                                      options: [],
                                                                      format: nil)
        guard let items = propertyList as? [[String: Any]] else {
            throw TiercelError.cacheError(reason: .readDataFailed(path: path))
        }
        var isComplete = true
        let tasks = items.compactMap { item -> DownloadTask? in
            guard let itemData = try? PropertyListSerialization.data(fromPropertyList: item,
                                                                     format: .binary,
                                                                     options: 0),
                  let task = try? decoder.decode(DownloadTask.self, from: itemData) else {
                isComplete = false
                let urlDescription = (item["url"] as? [String: Any])?["relative"] ?? "unknown"
                logger?.log(.error(TiercelError.cacheError(reason: .cannotRetrieveAllTasks(path: path,
                                                                                          error: TiercelError.unknown)),
                                   message: "skip corrupted task entry, url: \(urlDescription)"))
                return nil
            }
            return task
        }
        return TaskInventory(tasks: tasks, isComplete: isComplete)
    }
    
    /// 把备份的临时文件恢复到系统临时目录，供 resumeData 续传使用
    ///
    /// - Returns: 系统临时目录中存在可用的临时文件时返回 true；备份和原文件都不存在时返回 false
    /// - Throws: 备份存在但无法移动到系统临时目录时抛出，此时备份保持原样，可稍后重试
    func retrieveTmpFile(_ tmpFileName: String) throws -> Bool {
        return try syncIO {
            guard !tmpFileName.isEmpty else { return false }
            let backupFilePath = (downloadTmpPath as NSString).appendingPathComponent(tmpFileName)
            let originFilePath = (NSTemporaryDirectory() as NSString).appendingPathComponent(tmpFileName)
            let backupFileExists = fileManager.fileExists(atPath: backupFilePath)
            let originFileExists = fileManager.fileExists(atPath: originFilePath)
            guard backupFileExists || originFileExists else { return false }
            
            if originFileExists {
                if backupFileExists {
                    do {
                        try fileManager.removeItem(atPath: backupFilePath)
                    } catch {
                        logger?.log(.error(TiercelError.cacheError(reason: .cannotRemoveItem(path: backupFilePath,
                                                                                             error: error)),
                                           message: "retrieve tmpFile failed"))
                    }
                }
                return true
            }
            
            do {
                try fileManager.moveItem(atPath: backupFilePath, toPath: originFilePath)
            } catch {
                let retrieveError = TiercelError.cacheError(reason: .cannotMoveItem(atPath: backupFilePath,
                                                                                    toPath: originFilePath,
                                                                                    error: error))
                logger?.log(.error(retrieveError, message: "retrieve tmpFile failed"))
                throw retrieveError
            }
            guard fileManager.fileExists(atPath: originFilePath) else {
                let retrieveError = TiercelError.cacheError(reason: .fileDoesnotExist(path: originFilePath))
                logger?.log(.error(retrieveError, message: "retrieve tmpFile failed"))
                throw retrieveError
            }
            return true
        }
    }
    
    
}


// MARK: - store
extension Cache {
    func storeTasks(_ tasks: [DownloadTask]) {
        debouncer.execute(on: ioQueue) {
            var path = self.tasksPlistPath
            do {
                let data = try self.encoder.encode(tasks)
                // 原子替换：写入被中断时，磁盘上仍是完整的旧列表
                try data.write(to: URL(fileURLWithPath: path), options: .atomic)
                // 同步保存最近一次成功写入的快照，主文件损坏时用于恢复
                path = self.tasksBackupPlistPath
                try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            } catch {
                self.logger?.log(.error(TiercelError.cacheError(reason: .cannotEncodeTasks(path: path,
                                                                                           error: error)),
                                        message: "store tasks failed"))
            }
            path = (self.downloadPath as NSString).appendingPathComponent("\(self.identifier)Tasks.plist")
            try? self.fileManager.removeItem(atPath: path)
        }
    }
    
    /// 把下载完成的文件移动到目标位置
    ///
    /// 目标位置已存在文件时移动会失败，已有文件保持不变；失败会抛出给调用方，
    /// 调用方据此决定任务不能被视为成功。
    func storeFile(at srcURL: URL, to dstURL: URL) throws {
        do {
            try syncIO {
                try fileManager.moveItem(at: srcURL, to: dstURL)
            }
        } catch {
            let storeError = TiercelError.cacheError(reason: .cannotMoveItem(atPath: srcURL.absoluteString,
                                                                             toPath: dstURL.absoluteString,
                                                                             error: error))
            logger?.log(.error(storeError, message: "store file failed"))
            throw storeError
        }
    }
    
    func storeTmpFile(_ tmpFileName: String) {
        syncIO {
            guard !tmpFileName.isEmpty else { return }
            let tmpPath = (NSTemporaryDirectory() as NSString).appendingPathComponent(tmpFileName)
            let destination = (downloadTmpPath as NSString).appendingPathComponent(tmpFileName)
            if fileManager.fileExists(atPath: destination) {
                do {
                    try fileManager.removeItem(atPath: destination)
                } catch {
                    self.logger?.log(.error(TiercelError.cacheError(reason: .cannotRemoveItem(path: destination,
                                                                                              error: error)),
                                            message: "store tmpFile failed"))
                }
            }
            if fileManager.fileExists(atPath: tmpPath) {
                do {
                    try fileManager.copyItem(atPath: tmpPath, toPath: destination)
                } catch {
                    self.logger?.log(.error(TiercelError.cacheError(reason: .cannotCopyItem(atPath: tmpPath,
                                                                                            toPath: destination,
                                                                                            error: error)),
                                            message: "store tmpFile failed"))
                }
            }
        }
    }
    
    func updateFileName(_ oldFileName: String, to newFileName: String) {
        syncIO {
            guard let oldfilePath = filePath(fileName: oldFileName) else { return }
            guard fileManager.fileExists(atPath: oldfilePath) else { return }
            let newFilePath = self.filePath(fileName: newFileName)!
            do {
                try fileManager.moveItem(atPath: oldfilePath, toPath: newFilePath)
            } catch {
                self.logger?.log(.error(TiercelError.cacheError(reason: .cannotMoveItem(atPath: oldfilePath,
                                                                                        toPath: newFilePath,
                                                                                        error: error)),
                                        message: "update fileName failed"))
            }
        }
    }
}


// MARK: - remove
extension Cache {
    func remove(_ task: DownloadTask, completely: Bool) {
        syncIO {
            if let tmpFileName = task.resumeDataTmpFileName {
                removeTmpFileOnIOQueue(tmpFileName)
            }

            if completely {
                removeFileOnIOQueue(task.filePath)
            }
        }
    }
    
    func removeFile(_ filePath: String) {
        syncIO {
            removeFileOnIOQueue(filePath)
        }
    }

    private func removeFileOnIOQueue(_ filePath: String) {
        if fileManager.fileExists(atPath: filePath) {
            do {
                try fileManager.removeItem(atPath: filePath)
            } catch {
                logger?.log(.error(TiercelError.cacheError(reason: .cannotRemoveItem(path: filePath,
                                                                                      error: error)),
                                   message: "remove file failed"))
            }
        }
    }
    
    /// 删除保留在本地的缓存文件
    ///
    /// - Parameter task:
    func removeTmpFile(_ tmpFileName: String) {
        syncIO {
            removeTmpFileOnIOQueue(tmpFileName)
        }
    }

    private func removeTmpFileOnIOQueue(_ tmpFileName: String) {
        guard !tmpFileName.isEmpty else { return }
        let path1 = (downloadTmpPath as NSString).appendingPathComponent(tmpFileName)
        let path2 = (NSTemporaryDirectory() as NSString).appendingPathComponent(tmpFileName)
        [path1, path2].forEach { path in
            if fileManager.fileExists(atPath: path) {
                do {
                    try fileManager.removeItem(atPath: path)
                } catch {
                    logger?.log(.error(TiercelError.cacheError(reason: .cannotRemoveItem(path: path,
                                                                                          error: error)),
                                       message: "remove tmpFile failed"))
                }
            }
        }
    }
}

extension URL: TiercelCompatible { }
extension TiercelWrapper where Base == URL {
    public var fileName: String {
        var fileName = base.absoluteString.tr.md5
        if !base.pathExtension.isEmpty {
            fileName += ".\(base.pathExtension)"
        }
        return fileName
    }
}
