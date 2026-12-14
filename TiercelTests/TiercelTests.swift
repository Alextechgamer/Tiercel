//
//  TiercelTests.swift
//  TiercelTests
//
//  Created by Daniels on 2020/8/17.
//  Copyright © 2020 Daniels. All rights reserved.
//

import XCTest
@testable import Tiercel

class TiercelTests: XCTestCase {

    private final class TaskDelegateSpy: TaskDelegate, UnderlyingTaskDelegate {
        var statuses: [Status] = []
        var didRemove = false
        var didDetermineStatusCount = 0
        var didCompleteFromRunningCount = 0
        var finishedSessionTasks: [URLSessionTask] = []

        func task<TaskType>(_ task: Task<TaskType>, didChangeStatusTo newValue: Status) {
            statuses.append(newValue)
        }

        func taskDidStart<TaskType>(_ task: Task<TaskType>) {}

        func taskDidCancelOrRemove<TaskType>(_ task: Task<TaskType>) {
            didRemove = true
        }

        func task<TaskType>(_ task: Task<TaskType>, didSucceed fromRunning: Bool) {}
        func task<TaskType>(_ task: Task<TaskType>, didDetermineStatus fromRunning: Bool) {
            didDetermineStatusCount += 1
        }
        func taskDidUpdateCurrentURL<TaskType>(_ task: Task<TaskType>) {}
        func taskDidUpdateProgress<TaskType>(_ task: Task<TaskType>) {}
        func taskDidCompleteFromRunning<TaskType>(_ task: Task<TaskType>) {
            didCompleteFromRunningCount += 1
        }

        func taskDidFinishUnderlyingTask<TaskType>(_ task: Task<TaskType>, sessionTask: URLSessionTask) {
            finishedSessionTasks.append(sessionTask)
        }
    }

    private final class DiscardingStateProvider: SessionStateProvider {
        var lookupCount = 0
        var didCleanUpDiscardedTransfer = false

        func task<TaskType, R>(for url: URL, as type: R.Type) -> R? where R : Task<TaskType> {
            lookupCount += 1
            return nil
        }

        func task<TaskType, R>(for sessionTask: URLSessionTask, as type: R.Type) -> R? where R : Task<TaskType> {
            lookupCount += 1
            return nil
        }

        func shouldDiscardCallbacks(for sessionTask: URLSessionTask) -> Bool { true }

        func didFinishDiscardedTransfer(_ sessionTask: URLSessionTask) {
            didCleanUpDiscardedTransfer = true
        }

        func didBecomeInvalidation(withError error: Error?) {}
        func didFinishEvents(forBackgroundURLSession session: URLSession) {}
        func log(_ error: Error, message: String) {}
    }

    private final class MappedStateProvider: SessionStateProvider {
        let mappedTask: DownloadTask
        let mappedSessionTask: URLSessionTask
        var urlLookupCount = 0

        init(mappedTask: DownloadTask, mappedSessionTask: URLSessionTask) {
            self.mappedTask = mappedTask
            self.mappedSessionTask = mappedSessionTask
        }

        func task<TaskType, R>(for url: URL, as type: R.Type) -> R? where R : Task<TaskType> {
            urlLookupCount += 1
            return nil
        }

        func task<TaskType, R>(for sessionTask: URLSessionTask, as type: R.Type) -> R? where R : Task<TaskType> {
            guard sessionTask === mappedSessionTask else { return nil }
            return mappedTask as? R
        }

        func shouldDiscardCallbacks(for sessionTask: URLSessionTask) -> Bool { false }
        func didFinishDiscardedTransfer(_ sessionTask: URLSessionTask) {}
        func didBecomeInvalidation(withError error: Error?) {}
        func didFinishEvents(forBackgroundURLSession session: URLSession) {}
        func log(_ error: Error, message: String) {}
    }

    private final class NilRequestDownloadTask: URLSessionDownloadTask, @unchecked Sendable {
        private let testResponse = HTTPURLResponse(url: URL(string: "https://example.com/file")!,
                                                   statusCode: 200,
                                                   httpVersion: nil,
                                                   headerFields: nil)

        override var currentRequest: URLRequest? { nil }
        override var response: URLResponse? { testResponse }
    }

    private func makeTask() -> (DownloadTask, Cache, DispatchQueue) {
        let identifier = "TiercelTests.\(UUID().uuidString)"
        let root = (NSTemporaryDirectory() as NSString).appendingPathComponent(identifier)
        let cache = Cache(identifier, downloadPath: root)
        let queue = DispatchQueue(label: identifier)
        let task = DownloadTask(URL(string: "https://example.com/file")!,
                                cache: cache,
                                operationQueue: queue)
        return (task, cache, queue)
    }

    private func makeManager() -> SessionManager {
        let identifier = "TiercelTests.\(UUID().uuidString)"
        let root = (NSTemporaryDirectory() as NSString).appendingPathComponent(identifier)
        let queue = DispatchQueue(label: identifier)
        return SessionManager(identifier,
                              configuration: SessionConfiguration(),
                              cache: Cache(identifier, downloadPath: root),
                              operationQueue: queue)
    }

    /// 通过持久化 plist 预置一个任务进 manager，避免测试发起真实网络请求
    private func makeManagerWithPersistedTask(status: Status) throws -> (SessionManager, DownloadTask) {
        let identifier = "TiercelTests.\(UUID().uuidString)"
        let root = (NSTemporaryDirectory() as NSString).appendingPathComponent(identifier)
        let cache = Cache(identifier, downloadPath: root)
        let url = URL(string: "https://example.com/persisted")!
        let persisted = DownloadTask(url, cache: cache, operationQueue: DispatchQueue(label: "\(identifier).seed"))
        persisted.mutableState.write { $0.status = status }
        let data = try PropertyListEncoder().encode([persisted])
        let path = (cache.downloadPath as NSString).appendingPathComponent("\(cache.identifier)_Tasks.plist")
        try data.write(to: URL(fileURLWithPath: path))

        let queue = DispatchQueue(label: identifier)
        let manager = SessionManager(identifier,
                                     configuration: SessionConfiguration(),
                                     cache: cache,
                                     operationQueue: queue)
        let restored = try XCTUnwrap(manager.fetchTask(url))
        return (manager, restored)
    }

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testCancelWaitingTaskCompletesLogicallyWithoutWillState() throws {
        let (task, _, queue) = makeTask()
        let delegate = TaskDelegateSpy()
        task.delegate = delegate
        var didCallHandler = false

        queue.sync {
            task.cancel(onMainQueue: false) { _ in didCallHandler = true }
        }

        XCTAssertEqual(task.status, .canceled)
        XCTAssertEqual(delegate.statuses, [.canceled])
        XCTAssertTrue(delegate.didRemove)
        XCTAssertTrue(didCallHandler)
    }

    func testTaskControlRejectsTaskNotOwnedByManager() throws {
        let (manager, managedTask) = try makeManagerWithPersistedTask(status: .waiting)
        let url = managedTask.url
        let foreignIdentifier = "TiercelTests.\(UUID().uuidString)"
        let foreignRoot = (NSTemporaryDirectory() as NSString).appendingPathComponent(foreignIdentifier)
        let foreignTask = DownloadTask(url,
                                       cache: Cache(foreignIdentifier, downloadPath: foreignRoot),
                                       operationQueue: DispatchQueue(label: foreignIdentifier))
        var handlerCallCount = 0

        manager.suspend(foreignTask, onMainQueue: false) { _ in handlerCallCount += 1 }
        manager.cancel(foreignTask, onMainQueue: false) { _ in handlerCallCount += 1 }
        manager.remove(foreignTask, onMainQueue: false) { _ in handlerCallCount += 1 }
        manager.operationQueue.sync {}

        XCTAssertEqual(handlerCallCount, 0)
        XCTAssertTrue(manager.fetchTask(url) === managedTask)
    }

    func testCancelingLastTaskCompletesManager() throws {
        let (manager, task) = try makeManagerWithPersistedTask(status: .waiting)
        var completionStatuses: [Status] = []
        manager.completion(onMainQueue: false) { completionStatuses.append($0.status) }

        manager.cancel(task, onMainQueue: false)
        manager.operationQueue.sync {}

        XCTAssertEqual(manager.status, .canceled)
        XCTAssertTrue(manager.tasks.isEmpty)
        XCTAssertEqual(completionStatuses, [.canceled])
    }

    func testRemovingLastTaskCompletesManager() throws {
        let (manager, task) = try makeManagerWithPersistedTask(status: .waiting)
        var completionStatuses: [Status] = []
        manager.completion(onMainQueue: false) { completionStatuses.append($0.status) }

        manager.remove(task, onMainQueue: false)
        manager.operationQueue.sync {}

        XCTAssertEqual(manager.status, .removed)
        XCTAssertTrue(manager.tasks.isEmpty)
        XCTAssertEqual(completionStatuses, [.removed])
    }

    func testTotalRemoveCompletesManagerOnlyOnce() throws {
        let (manager, _) = try makeManagerWithPersistedTask(status: .waiting)
        var completionStatuses: [Status] = []
        manager.completion(onMainQueue: false) { completionStatuses.append($0.status) }

        manager.totalRemove()
        manager.operationQueue.sync {}

        XCTAssertEqual(manager.status, .removed)
        XCTAssertTrue(manager.tasks.isEmpty)
        XCTAssertEqual(completionStatuses, [.removed])
    }

    func testPersistedWaitingTaskRestoresAsSuspended() throws {
        let (_, task) = try makeManagerWithPersistedTask(status: .waiting)

        XCTAssertEqual(task.status, .suspended)
    }

    func testRepeatedSuspendKeepsFirstHandlerAndReleasesSlotOnce() {
        let (task, _, queue) = makeTask()
        let delegate = TaskDelegateSpy()
        let sessionTask = URLSession.shared.downloadTask(with: task.url)
        task.delegate = delegate
        var firstHandlerCalled = false
        var secondHandlerCalled = false

        queue.sync {
            task.restoreRunningStatus(with: sessionTask)
            task.suspend(onMainQueue: false) { _ in firstHandlerCalled = true }
            task.suspend(onMainQueue: false) { _ in secondHandlerCalled = true }
            task.didComplete(task: sessionTask, error: URLError(.cancelled))
        }

        XCTAssertTrue(firstHandlerCalled)
        XCTAssertFalse(secondHandlerCalled)
        XCTAssertEqual(delegate.didCompleteFromRunningCount, 1)
        XCTAssertEqual(delegate.didDetermineStatusCount, 2)
    }

    func testLegacyWillRemoveStateDecodesAsRemoved() throws {
        let (task, cache, queue) = makeTask()
        let encodedData = try JSONEncoder().encode(task)
        let encodedString = try XCTUnwrap(String(data: encodedData, encoding: .utf8))
        let data = try XCTUnwrap(encodedString.replacingOccurrences(of: "\"waiting\"", with: "\"willRemove\"")
            .data(using: .utf8))
        let decoder = JSONDecoder()
        decoder.userInfo[.cache] = cache
        decoder.userInfo[.operationQueue] = queue

        let restoredTask = try decoder.decode(DownloadTask.self, from: data)

        XCTAssertEqual(restoredTask.status, .removed)
    }

    func testDecodingTaskWithoutRequiredContextThrows() throws {
        let (task, _, _) = makeTask()
        let data = try JSONEncoder().encode(task)

        XCTAssertThrowsError(try JSONDecoder().decode(DownloadTask.self, from: data))
    }

    func testUnknownPersistedTaskStatusThrows() throws {
        let (task, cache, queue) = makeTask()
        let encodedData = try JSONEncoder().encode(task)
        let encodedString = try XCTUnwrap(String(data: encodedData, encoding: .utf8))
        let data = try XCTUnwrap(encodedString.replacingOccurrences(of: "\"waiting\"",
                                                                    with: "\"futureStatus\"")
            .data(using: .utf8))
        let decoder = JSONDecoder()
        decoder.userInfo[.cache] = cache
        decoder.userInfo[.operationQueue] = queue

        XCTAssertThrowsError(try decoder.decode(DownloadTask.self, from: data))
    }

    func testOrphanRunningTaskRestoresAsSuspended() throws {
        let (task, _, queue) = makeTask()
        let delegate = TaskDelegateSpy()
        task.delegate = delegate
        task.mutableState.write { $0.status = .running }

        queue.sync {
            task.restoreSuspendedStatus()
        }

        XCTAssertEqual(task.status, .suspended)
        XCTAssertEqual(delegate.statuses, [.suspended])
    }

    func testLateSuccessHandlerIsReplayed() {
        let (task, _, _) = makeTask()
        task.mutableState.write { $0.status = .succeeded }
        let expectation = expectation(description: "late success handler")

        task.success(onMainQueue: false) { _ in expectation.fulfill() }

        wait(for: [expectation], timeout: 1)
    }

    func testLateFailureAndCompletionHandlersAreReplayed() {
        let (failureTask, _, _) = makeTask()
        failureTask.mutableState.write { $0.status = .failed }
        let failureExpectation = expectation(description: "late failure handler")
        failureTask.failure(onMainQueue: false) { _ in failureExpectation.fulfill() }

        let (completionTask, _, _) = makeTask()
        completionTask.mutableState.write { $0.status = .suspended }
        let completionExpectation = expectation(description: "late completion handler")
        completionTask.completion(onMainQueue: false) { _ in completionExpectation.fulfill() }

        wait(for: [failureExpectation, completionExpectation], timeout: 1)
    }

    func testInvalidPersistedResumeDataThrows() {
        let data = Data(#"{"data":"AA=="}"#.utf8)

        XCTAssertThrowsError(try JSONDecoder().decode(DownloadResumeData.self, from: data))
    }

    func testInvalidPersistedResumeDataDoesNotDiscardCachedTasks() throws {
        let (firstTask, cache, queue) = makeTask()
        let secondTask = DownloadTask(URL(string: "https://example.com/another-file")!,
                                      cache: cache,
                                      operationQueue: queue)
        let encoder = PropertyListEncoder()
        var propertyList = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: encoder.encode([firstTask, secondTask]),
                                                    options: .mutableContainersAndLeaves,
                                                    format: nil) as? [[String: Any]]
        )
        propertyList[0]["resumeData"] = ["data": Data([0])]
        let data = try PropertyListSerialization.data(fromPropertyList: propertyList,
                                                      format: .binary,
                                                      options: 0)
        let path = (cache.downloadPath as NSString).appendingPathComponent("\(cache.identifier)_Tasks.plist")
        try data.write(to: URL(fileURLWithPath: path))

        let restoredTasks = cache.retrieveAllTasks(with: queue)

        XCTAssertEqual(restoredTasks.count, 2)
        XCTAssertNil(restoredTasks.first?.resumeDataTmpFileName)
    }

    func testDidFinishDownloadingUsesTaskMappingWhenCurrentRequestIsNil() throws {
        let (task, cache, queue) = makeTask()
        let sessionTask = NilRequestDownloadTask()
        let provider = MappedStateProvider(mappedTask: task, mappedSessionTask: sessionTask)
        let delegate = SessionDelegate()
        delegate.stateProvider = provider
        let location = URL(fileURLWithPath: (NSTemporaryDirectory() as NSString)
            .appendingPathComponent(UUID().uuidString))
        try Data("completed".utf8).write(to: location)
        queue.sync {
            task.restoreRunningStatus(with: sessionTask)
        }

        delegate.urlSession(URLSession.shared,
                            downloadTask: sessionTask,
                            didFinishDownloadingTo: location)

        XCTAssertTrue(cache.fileExists(fileName: task.fileName))
        XCTAssertEqual(provider.urlLookupCount, 0)
    }

    func testFinalProgressCallbackObservesSucceededStatus() {
        let (task, _, queue) = makeTask()
        var callbackStatus: Status?
        task.progress(onMainQueue: false) { callbackStatus = $0.status }
        task.mutableState.write { $0.status = .running }
        task.progress.totalUnitCount = 1

        queue.sync {
            task.succeeded(fromRunning: true)
        }

        XCTAssertEqual(callbackStatus, .succeeded)
    }

    func testRemoveFileCompletesBeforeFileExistsCheck() throws {
        let (_, cache, _) = makeTask()
        let path = try XCTUnwrap(cache.filePath(fileName: "completed-file"))
        try Data("completed".utf8).write(to: URL(fileURLWithPath: path))

        cache.removeFile(path)

        XCTAssertFalse(cache.fileExists(fileName: "completed-file"))
    }

    func testUnexpectedCancellationWithoutPendingActionFails() {
        let (task, _, queue) = makeTask()
        let sessionTask = URLSession.shared.downloadTask(with: task.url)

        queue.sync {
            task.restoreRunningStatus(with: sessionTask)
            task.didComplete(task: sessionTask, error: URLError(.cancelled))
        }

        XCTAssertEqual(task.status, .failed)
    }

    func testMismatchedCompletionOnlyCleansUpStaleTransferMapping() {
        let (task, _, queue) = makeTask()
        let delegate = TaskDelegateSpy()
        let activeTransfer = URLSession.shared.downloadTask(with: task.url)
        let staleTransfer = URLSession.shared.downloadTask(with: task.url)
        task.delegate = delegate

        queue.sync {
            task.restoreRunningStatus(with: activeTransfer)
            task.didComplete(task: staleTransfer, error: URLError(.cancelled))
        }

        XCTAssertTrue(task.activeSessionTask === activeTransfer)
        XCTAssertEqual(task.status, .running)
        XCTAssertTrue(delegate.finishedSessionTasks.contains { $0 === staleTransfer })
    }

    func testBackgroundCancellationSuspends() {
        let (task, _, queue) = makeTask()
        let sessionTask = URLSession.shared.downloadTask(with: task.url)
        let error = NSError(domain: NSURLErrorDomain,
                            code: NSURLErrorCancelled,
                            userInfo: [NSURLErrorBackgroundTaskCancelledReasonKey: 0])

        queue.sync {
            task.restoreRunningStatus(with: sessionTask)
            task.didComplete(task: sessionTask, error: error)
        }

        XCTAssertEqual(task.status, .suspended)
    }

    func testRecoveryCancellationPreservesResponseAndSuspendedStatus() throws {
        let (task, _, queue) = makeTask()
        let sessionTask = NilRequestDownloadTask()
        task.mutableState.write { $0.status = .suspended }

        queue.sync {
            task.didComplete(task: sessionTask, error: URLError(.cancelled))
        }

        XCTAssertEqual(task.status, .suspended)
        XCTAssertEqual(task.response?.statusCode, 200)
    }

    func testDiscardedSessionTaskCompletionOnlyCleansUpTransfer() throws {
        let provider = DiscardingStateProvider()
        let delegate = SessionDelegate()
        delegate.stateProvider = provider
        let sessionTask = URLSession.shared.downloadTask(with: URL(string: "https://example.com/file")!)

        delegate.urlSession(URLSession.shared,
                            task: sessionTask,
                            didCompleteWithError: URLError(.cancelled))

        XCTAssertEqual(provider.lookupCount, 0)
        XCTAssertTrue(provider.didCleanUpDiscardedTransfer)
    }

    func testReconcilePrefersRunningTransferBeforeProgress() {
        XCTAssertTrue(SessionManager.shouldPreferTransfer(state: .running,
                                                          bytesReceived: 1,
                                                          taskIdentifier: 1,
                                                          overState: .suspended,
                                                          bytesReceived: 100,
                                                          taskIdentifier: 2))
    }

    func testReconcilePrefersProgressThenNewestTransfer() {
        XCTAssertTrue(SessionManager.shouldPreferTransfer(state: .running,
                                                          bytesReceived: 100,
                                                          taskIdentifier: 1,
                                                          overState: .running,
                                                          bytesReceived: 50,
                                                          taskIdentifier: 2))
        XCTAssertTrue(SessionManager.shouldPreferTransfer(state: .running,
                                                          bytesReceived: 100,
                                                          taskIdentifier: 2,
                                                          overState: .running,
                                                          bytesReceived: 100,
                                                          taskIdentifier: 1))
    }

    func testIdempotentRestartOfSucceededTaskDoesNotReplayCompletion() {
        let (task, _, queue) = makeTask()
        let delegate = TaskDelegateSpy()
        task.delegate = delegate

        var successCount = 0
        var completionCount = 0
        var progressCount = 0
        task.success(onMainQueue: false) { _ in successCount += 1 }
        task.completion(onMainQueue: false) { _ in completionCount += 1 }
        task.progress(onMainQueue: false) { _ in progressCount += 1 }

        task.mutableState.write { $0.status = .succeeded }

        queue.sync {
            task.start(using: URLSession.shared, immediately: true)
        }

        XCTAssertEqual(successCount, 0)
        XCTAssertEqual(completionCount, 0)
        XCTAssertEqual(progressCount, 1)
        XCTAssertEqual(delegate.statuses, [.succeeded])
        XCTAssertEqual(task.status, .succeeded)
    }

    func testSucceededTasksStayUniqueAcrossRepeatedSuccess() {
        let (task, _, _) = makeTask()
        let manager = makeManager()
        task.mutableState.write { $0.status = .succeeded }

        // determineStatus 带 operationQueue 归属断言，必须入队调用
        manager.operationQueue.sync {
            manager.task(task, didSucceed: false)
            manager.task(task, didSucceed: false)
        }

        XCTAssertEqual(manager.succeededTasks.count, 1)
    }

    func testTmpFileNameExtractionSupportsLegacyV1ResumeData() throws {
        let v1Dictionary: [String: Any] = [
            "NSURLSessionResumeInfoVersion": 1,
            "NSURLSessionResumeInfoLocalPath": "/var/mobile/tmp/CFNetworkDownload_abc123.tmp"
        ]
        let v1Data = try PropertyListSerialization.data(fromPropertyList: v1Dictionary,
                                                        format: .xml,
                                                        options: 0)
        let v1ResumeData = try XCTUnwrap(DownloadResumeData(data: v1Data))
        XCTAssertEqual(v1ResumeData.tmpFileName, "CFNetworkDownload_abc123.tmp")

        let v2Dictionary: [String: Any] = [
            "NSURLSessionResumeInfoVersion": 2,
            "NSURLSessionResumeInfoTempFileName": "CFNiOSDownload_def456.tmp"
        ]
        let v2Data = try PropertyListSerialization.data(fromPropertyList: v2Dictionary,
                                                        format: .xml,
                                                        options: 0)
        let v2ResumeData = try XCTUnwrap(DownloadResumeData(data: v2Data))
        XCTAssertEqual(v2ResumeData.tmpFileName, "CFNiOSDownload_def456.tmp")
    }

    func testCorruptedEntryDoesNotDiscardOtherPersistedTasks() throws {
        let (firstTask, cache, queue) = makeTask()
        let secondTask = DownloadTask(URL(string: "https://example.com/another-file")!,
                                      cache: cache,
                                      operationQueue: queue)
        let encoder = PropertyListEncoder()
        var propertyList = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: encoder.encode([firstTask, secondTask]),
                                                    options: .mutableContainersAndLeaves,
                                                    format: nil) as? [[String: Any]]
        )
        // 父类 Task 的字段经 superEncoder 存放在顶层 "super" 子字典中
        var superFields = try XCTUnwrap(propertyList[0]["super"] as? [String: Any])
        superFields["status"] = "futureStatus"
        propertyList[0]["super"] = superFields
        let data = try PropertyListSerialization.data(fromPropertyList: propertyList,
                                                      format: .binary,
                                                      options: 0)
        let path = (cache.downloadPath as NSString).appendingPathComponent("\(cache.identifier)_Tasks.plist")
        try data.write(to: URL(fileURLWithPath: path))

        let restoredTasks = cache.retrieveAllTasks(with: queue)

        XCTAssertEqual(restoredTasks.count, 1)
        XCTAssertEqual(restoredTasks.first?.url.absoluteString, secondTask.url.absoluteString)
    }

    // MARK: - checksum

    private func makePatternData(count: Int) -> Data {
        return Data((0..<count).map { UInt8($0 % 251) })
    }

    func testInMemoryHashesMatchKnownVectors() {
        XCTAssertEqual("abc".tr.md5, "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual("abc".tr.sha1, "a9993e364706816aba3e25717850c26c9cd0d89d")
        XCTAssertEqual("abc".tr.sha256, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual("abc".tr.sha512,
                       "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f")
        XCTAssertEqual(Data().tr.md5, "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(Data().tr.sha256, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testFileChecksumStreamsChunksForEveryAlgorithm() throws {
        let url = URL(fileURLWithPath: (NSTemporaryDirectory() as NSString)
            .appendingPathComponent(UUID().uuidString))
        try makePatternData(count: 100_003).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        // 期望值由独立实现（Python hashlib）对同一字节序列计算得出
        let expected: [(FileChecksumHelper.VerificationType, String)] = [
            (.md5, "2e7df8ce2c03b3b052faa1e3bb809159"),
            (.sha1, "6f0200be609eb1859ce568a4ba3ebe5b043d4a63"),
            (.sha256, "635e9a7d2f64ce04a46b1503cbe287b8721795f215f4b8cf24b256908acaab1a"),
            (.sha512, "bf6d83951dc81acea9c115306ac2f7179e94fb48765bdd4e0d1fdf13d4623a688a7d4a0141ca62cfdd13002e1cc8949a20ea410885fe6ffd43844830c49abee9")
        ]

        for (type, hash) in expected {
            for chunkSize in [7, 4096, FileChecksumHelper.defaultChunkSize] {
                XCTAssertEqual(try FileChecksumHelper.checksum(ofFileAt: url, type: type, chunkSize: chunkSize), hash)
            }
        }

        let validation = expectation(description: "file validation")
        FileChecksumHelper.validateFile(url.path,
                                        code: "2E7DF8CE2C03B3B052FAA1E3BB809159",
                                        type: .md5) { result in
            if case .success(true) = result {
                validation.fulfill()
            }
        }
        wait(for: [validation], timeout: 5)
    }

    /// 校验 4 GiB 附近的大文件不会因 CC_LONG 溢出而崩溃。
    /// 需要约 12 GiB 的读取量，默认跳过；设置环境变量 TIERCEL_LARGE_FILE_TESTS=1 后运行。
    func testFileChecksumAroundFourGiB() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TIERCEL_LARGE_FILE_TESTS"] == "1",
                          "Set TIERCEL_LARGE_FILE_TESTS=1 to hash sparse files around 4 GiB")
        let fourGiB: UInt64 = 1 << 32
        // 全零文件的 SHA-256，期望值由 Python hashlib 独立计算
        let expected: [(UInt64, String)] = [
            (fourGiB - 1, "318eea1453f3a536e42d9637db593982c5c297220b2019bd4b7ad08e88d91e4b"),
            (fourGiB, "8479e43911dc45e89f934fe48d01297e16f51d17aa561d4d1c216b1ae0fcddca"),
            (fourGiB + 1, "fbb82f7b353676bb562eb82157fcf0ea42c36492ca13ee56dbf82c08b6802c5c")
        ]

        for (size, hash) in expected {
            let path = (NSTemporaryDirectory() as NSString).appendingPathComponent(UUID().uuidString)
            XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: nil))
            defer { try? FileManager.default.removeItem(atPath: path) }
            let handle = try XCTUnwrap(FileHandle(forWritingAtPath: path))
            handle.truncateFile(atOffset: size)
            handle.closeFile()

            XCTAssertEqual(try FileChecksumHelper.checksum(ofFileAt: URL(fileURLWithPath: path), type: .sha256), hash)
        }
    }

    // MARK: - file persistence

    func testFailedFileStoreReportsFailureAndKeepsExistingFile() throws {
        let (task, cache, queue) = makeTask()
        let sessionTask = NilRequestDownloadTask()
        var successCount = 0
        var failureCount = 0
        task.success(onMainQueue: false) { _ in successCount += 1 }
        task.failure(onMainQueue: false) { _ in failureCount += 1 }

        queue.sync {
            task.restoreRunningStatus(with: sessionTask)
        }
        // 传输开始后，目标位置被另一个文件占用
        let existingPath = try XCTUnwrap(cache.filePath(fileName: task.fileName))
        try Data("existing".utf8).write(to: URL(fileURLWithPath: existingPath))
        let location = URL(fileURLWithPath: (NSTemporaryDirectory() as NSString)
            .appendingPathComponent(UUID().uuidString))
        try Data("downloaded".utf8).write(to: location)
        defer { try? FileManager.default.removeItem(at: location) }

        queue.sync {
            task.didFinishDownloading(task: sessionTask, to: location)
            task.didComplete(task: sessionTask, error: nil)
        }

        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: existingPath)), Data("existing".utf8))
        XCTAssertEqual(task.status, .failed)
        XCTAssertNotNil(task.error)
        XCTAssertEqual(successCount, 0)
        XCTAssertEqual(failureCount, 1)
    }

    func testSuccessfulResponseWithoutStoredFileFails() {
        let (task, _, queue) = makeTask()
        let sessionTask = NilRequestDownloadTask()
        var successCount = 0

        task.success(onMainQueue: false) { _ in successCount += 1 }
        queue.sync {
            task.restoreRunningStatus(with: sessionTask)
            task.didComplete(task: sessionTask, error: nil)
        }

        XCTAssertEqual(task.status, .failed)
        XCTAssertEqual(successCount, 0)
    }

    // MARK: - reentrancy

    func testDownloadFromInlineMultiDownloadHandlerDoesNotDeadlock() throws {
        let manager = makeManager()
        let firstURL = URL(string: "https://example.com/first.bin")!
        let secondURL = URL(string: "https://example.com/second.bin")!
        // 预置已完成的文件，任务直接走本地文件路径，不会发起真实网络请求
        for url in [firstURL, secondURL] {
            let path = try XCTUnwrap(manager.cache.filePath(url: url))
            try Data("completed".utf8).write(to: URL(fileURLWithPath: path))
        }
        var multiDownloadHandlerCount = 0
        var downloadHandlerCount = 0
        var nestedTask: DownloadTask?

        let tasks = manager.multiDownload([firstURL], onMainQueue: false) { manager in
            multiDownloadHandlerCount += 1
            nestedTask = manager.download(secondURL, onMainQueue: false) { _ in
                downloadHandlerCount += 1
            }
        }
        manager.operationQueue.sync {}

        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(nestedTask?.url, secondURL)
        XCTAssertEqual(multiDownloadHandlerCount, 1)
        XCTAssertEqual(downloadHandlerCount, 1)
    }

    func testMoveTaskAndSortFromInlineHandlerDoNotDeadlock() throws {
        let manager = makeManager()
        let firstURL = URL(string: "https://example.com/a.bin")!
        let secondURL = URL(string: "https://example.com/b.bin")!
        for url in [firstURL, secondURL] {
            let path = try XCTUnwrap(manager.cache.filePath(url: url))
            try Data("completed".utf8).write(to: URL(fileURLWithPath: path))
        }
        var handlerCount = 0

        manager.multiDownload([firstURL, secondURL], onMainQueue: false) { manager in
            handlerCount += 1
            manager.moveTask(at: 0, to: 1)
            manager.tasksSort { $0.url.absoluteString < $1.url.absoluteString }
        }
        manager.operationQueue.sync {}

        XCTAssertEqual(handlerCount, 1)
        XCTAssertEqual(manager.tasks.map { $0.url }, [firstURL, secondURL])
    }

    // MARK: - resume data restore

    func testFailedBackupRestoreReportsRetryableErrorWithoutStartingTransfer() throws {
        let (task, cache, queue) = makeTask()
        let sessionTask = URLSession.shared.downloadTask(with: task.url)
        let fileManager = FileManager.default
        let tmpFileName = "TiercelTests-\(UUID().uuidString).tmp"
        let resumeDictionary: [String: Any] = [
            "NSURLSessionResumeInfoVersion": 2,
            "NSURLSessionResumeInfoTempFileName": tmpFileName
        ]
        let resumeData = try PropertyListSerialization.data(fromPropertyList: resumeDictionary,
                                                            format: .xml,
                                                            options: 0)
        let originPath = (NSTemporaryDirectory() as NSString).appendingPathComponent(tmpFileName)
        let backupPath = (cache.downloadTmpPath as NSString).appendingPathComponent(tmpFileName)
        try Data("partial".utf8).write(to: URL(fileURLWithPath: originPath))
        defer {
            try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cache.downloadTmpPath)
            try? fileManager.removeItem(atPath: originPath)
            try? fileManager.removeItem(atPath: backupPath)
        }
        var failureCount = 0
        var startHandlerCount = 0
        task.failure(onMainQueue: false) { _ in failureCount += 1 }

        // 传输中断，resumeData 指向的临时文件被备份
        let interruption = NSError(domain: NSURLErrorDomain,
                                   code: NSURLErrorNetworkConnectionLost,
                                   userInfo: [NSURLSessionDownloadTaskResumeData: resumeData])
        queue.sync {
            task.restoreRunningStatus(with: sessionTask)
            task.didComplete(task: sessionTask, error: interruption)
        }
        XCTAssertEqual(task.resumeDataTmpFileName, tmpFileName)
        XCTAssertTrue(fileManager.fileExists(atPath: backupPath))
        XCTAssertEqual(failureCount, 1)

        // 只留下备份，并让备份无法移回系统临时目录
        try fileManager.removeItem(atPath: originPath)
        try fileManager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: cache.downloadTmpPath)
        try XCTSkipIf(fileManager.isWritableFile(atPath: cache.downloadTmpPath),
                      "Directory permissions are not enforced for this user")

        queue.sync {
            task.mutableState.write {
                $0.controlExecuter = Executer<DownloadTask>(onMainQueue: false) { _ in startHandlerCount += 1 }
            }
            task.start(using: URLSession.shared, immediately: true)
        }

        XCTAssertEqual(task.status, .failed)
        XCTAssertTrue(task.error is TiercelError)
        XCTAssertNil(task.activeSessionTask)
        XCTAssertEqual(startHandlerCount, 1)
        XCTAssertEqual(failureCount, 2)
        XCTAssertEqual(task.resumeDataTmpFileName, tmpFileName)
        XCTAssertTrue(fileManager.fileExists(atPath: backupPath))

        // 恢复权限后，保留的数据可以再次用于续传
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cache.downloadTmpPath)
        XCTAssertTrue(try cache.retrieveTmpFile(tmpFileName))
        XCTAssertTrue(fileManager.fileExists(atPath: originPath))
    }

    func testRetrieveTmpFileWithoutAnyCopyReturnsFalse() throws {
        let (_, cache, _) = makeTask()

        XCTAssertFalse(try cache.retrieveTmpFile("TiercelTests-\(UUID().uuidString).tmp"))
        XCTAssertFalse(try cache.retrieveTmpFile(""))
    }

    // MARK: - task list persistence

    func testDamagedTaskListRecoversFromLastGoodSnapshot() throws {
        let (firstTask, cache, queue) = makeTask()
        let secondTask = DownloadTask(URL(string: "https://example.com/another-file")!,
                                      cache: cache,
                                      operationQueue: queue)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode([firstTask, secondTask]).write(to: URL(fileURLWithPath: cache.tasksBackupPlistPath))
        // 模拟写入被中断的主文件
        try Data("bplist00-interrupted".utf8).write(to: URL(fileURLWithPath: cache.tasksPlistPath))

        let inventory = cache.retrieveTaskInventory(with: queue)

        XCTAssertTrue(inventory.isComplete)
        XCTAssertEqual(inventory.tasks.map { $0.url.absoluteString },
                       [firstTask.url.absoluteString, secondTask.url.absoluteString])
    }

    func testUnreadableTaskListIsReportedAsIncomplete() throws {
        let (_, cache, queue) = makeTask()
        try Data("bplist00-interrupted".utf8).write(to: URL(fileURLWithPath: cache.tasksPlistPath))

        let inventory = cache.retrieveTaskInventory(with: queue)

        XCTAssertTrue(inventory.tasks.isEmpty)
        XCTAssertFalse(inventory.isComplete)
        XCTAssertTrue(cache.retrieveAllTasks(with: queue).isEmpty)
    }

    func testStoreTasksWritesReadableListAndSnapshot() throws {
        let (task, cache, queue) = makeTask()
        let backupPath = cache.tasksBackupPlistPath
        let stored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            FileManager.default.fileExists(atPath: backupPath)
        }, object: nil)

        cache.storeTasks([task])
        wait(for: [stored], timeout: 5)

        let inventory = cache.retrieveTaskInventory(with: queue)
        XCTAssertTrue(inventory.isComplete)
        XCTAssertEqual(inventory.tasks.map { $0.url.absoluteString }, [task.url.absoluteString])
        try FileManager.default.removeItem(atPath: cache.tasksPlistPath)
        try FileManager.default.moveItem(atPath: backupPath, toPath: cache.tasksPlistPath)
        XCTAssertEqual(cache.retrieveAllTasks(with: queue).map { $0.url.absoluteString },
                       [task.url.absoluteString])
    }

    func testManagerRestoresTasksFromSnapshotWhenTaskListIsDamaged() throws {
        let identifier = "TiercelTests.\(UUID().uuidString)"
        let root = (NSTemporaryDirectory() as NSString).appendingPathComponent(identifier)
        let cache = Cache(identifier, downloadPath: root)
        let url = URL(string: "https://example.com/persisted")!
        let persisted = DownloadTask(url, cache: cache, operationQueue: DispatchQueue(label: "\(identifier).seed"))
        persisted.mutableState.write { $0.status = .suspended }
        try PropertyListEncoder().encode([persisted]).write(to: URL(fileURLWithPath: cache.tasksBackupPlistPath))
        try Data("bplist00-interrupted".utf8).write(to: URL(fileURLWithPath: cache.tasksPlistPath))

        let manager = SessionManager(identifier,
                                     configuration: SessionConfiguration(),
                                     cache: cache,
                                     operationQueue: DispatchQueue(label: identifier))

        XCTAssertNotNil(manager.fetchTask(url))
    }

    // MARK: - rename

    func testRenameToOccupiedFileNameKeepsOldNameAndOtherFile() throws {
        let (firstTask, cache, queue) = makeTask()
        let secondTask = DownloadTask(URL(string: "https://example.com/another-file")!,
                                      cache: cache,
                                      operationQueue: queue)
        let firstPath = firstTask.filePath
        let secondPath = secondTask.filePath
        try Data("first".utf8).write(to: URL(fileURLWithPath: firstPath))
        try Data("second".utf8).write(to: URL(fileURLWithPath: secondPath))
        let originalFileName = firstTask.fileName

        XCTAssertThrowsError(try firstTask.update(newFileName: secondTask.fileName))

        XCTAssertEqual(firstTask.fileName, originalFileName)
        XCTAssertEqual(firstTask.filePath, firstPath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: firstPath)), Data("first".utf8))

        queue.sync {
            firstTask.remove(completely: true, onMainQueue: false)
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: firstPath))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: secondPath)), Data("second".utf8))
    }

    func testRenameMovesCompletedFileAndPublishesNewName() throws {
        let (task, cache, _) = makeTask()
        let oldPath = task.filePath
        try Data("completed".utf8).write(to: URL(fileURLWithPath: oldPath))

        try task.update(newFileName: "renamed.bin")

        XCTAssertEqual(task.fileName, "renamed.bin")
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldPath))
        XCTAssertTrue(cache.fileExists(fileName: "renamed.bin"))
    }

}
